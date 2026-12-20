"""Regtest benchmark for DRC2.0 packed Express calls (PACKED.md).

Starts two throwaway dogecoind nodes, A and B, with mainnet relay policy. Every case is sent
to A only; B must receive it from A, B mines it, and the script records what really
happened: bytes, fee, dust outputs, seconds to reach B, mined or not. It also runs the
boundary cases that prove the fee and size rules hold, and a sample of the inscription path
(commit + reveal + move) for the same calls, so the comparison is measured, not estimated.

    node tools/packed/cases.mjs --n 1000 --seed 1 > bench/out/cases.json
    python bench/regtest/express_bench.py --cases bench/out/cases.json

Needs dogecoind 1.14.9 (env DOGECOIND, or on PATH) and pydoge (pip install -e ../pydoge).
It refuses to run unless both nodes report chain "regtest", uses its own temp datadirs and
random ports, and never talks to any other node. Phase 0 measures relay and mining; contracts
are not deployed, so the engine is not run yet (contract addresses are placeholders).
"""

from __future__ import annotations

import argparse
import asyncio
import base64
import datetime as dt
import json
import os
import shutil
import socket
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from typing import Any, Callable

from pydoge import Client
from pydoge.coins import address_script
from pydoge.exceptions import GasCheckError, PolicyError
from pydoge.gas import (
    INCLUSION_FEE_PER_KB,
    MIN_TX_FEE_KOINU,
    assert_gas_plan,
    mineable_fee_koinu,
    size_fee_koinu,
    soft_dust_count,
)
from pydoge.inscriptions import Inscriber
from pydoge.txbuild import Transaction, TxInput, TxOutput, parse_tx

CHAIN = "dogecoin-regtest"
USER, PASSWORD = "bench", "bench-regtest"
COIN = 100_000_000
FUND = 10 * COIN  # each case spends one confirmed 10 DOGE coin: no unconfirmed chains
EXPRESS = bytes([0xD4, 0x01, 0x01])
MODULE_SCRIPT = bytes.fromhex("6a09445243323050524f47")  # vectors/module.json
CONTRACTS = {"DogeSwap": "11" * 20, "BorkinYard": "22" * 20, "DogFart": "33" * 20}  # placeholders, phase 0
# A first $DFART buy is two chained txs (DFART.md): approve DogFart on BorkinYard for 1,000 BORKIN,
# then buy 1,000 BORKIN of DFART (min 216,000, deadline 6,530,400). Calldata from tools/packed/codec.mjs.
SAMPLE_BORKIN_APPROVE = bytes.fromhex("e1" + "33" * 20 + "35")
SAMPLE_DFART_BUY = bytes.fromhex("01359536e0ca8e03")
SAMPLE_SWAP = bytes.fromhex("01010132f018b0ab8d03")  # vectors/express.json
BATCH = 250
ROOT = Path(__file__).resolve().parents[2]

Coin = tuple[str, int, int]  # txid, vout, koinu


# ------------------------------------------------------------------ nodes


def free_port() -> int:
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return int(s.getsockname()[1])


class Node:
    def __init__(self, name: str, binary: str, root: Path, *, listen: bool, connect: int | None = None) -> None:
        self.name = name
        self.binary = binary
        self.datadir = root / name
        self.rpc_port = free_port()
        self.p2p_port = free_port()
        self.listen = listen
        self.connect = connect
        self.proc: subprocess.Popen[bytes] | None = None
        self.url = f"http://127.0.0.1:{self.rpc_port}"

    def start(self) -> None:
        self.datadir.mkdir(parents=True)
        conf = [
            "regtest=1",
            "server=1",
            f"rpcuser={USER}",
            f"rpcpassword={PASSWORD}",
            f"rpcport={self.rpc_port}",
            "rpcbind=127.0.0.1",
            "rpcallowip=127.0.0.1",
            f"port={self.p2p_port}",
            f"listen={1 if self.listen else 0}",
            "dnsseed=0",
            "discover=0",
            "upnp=0",
            "txindex=1",
            # Regtest accepts non-standard transactions by default, which would hide exactly
            # the failures this benchmark tests. Mainnet policy, everything else default.
            "acceptnonstdtxn=0",
        ]
        if self.listen:
            conf.append("bind=127.0.0.1")
        if self.connect:
            conf.append(f"connect=127.0.0.1:{self.connect}")
        (self.datadir / "dogecoin.conf").write_text("\n".join(conf) + "\n", encoding="utf-8")
        log = open(self.datadir / "bench.log", "wb")
        self.proc = subprocess.Popen([self.binary, f"-datadir={self.datadir}", "-regtest"], stdout=log, stderr=subprocess.STDOUT)

    async def ready(self, client: Client) -> None:
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            if self.proc and self.proc.poll() is not None:
                raise SystemExit(f"node {self.name} exited; see {self.datadir / 'bench.log'}")
            try:
                info = await client._call("getblockchaininfo")
                if info.get("chain") != "regtest":
                    raise SystemExit(f"node {self.name} is on {info.get('chain')!r}, not regtest: refusing to run")
                return
            except SystemExit:
                raise
            except Exception:
                await asyncio.sleep(0.3)
        raise SystemExit(f"node {self.name} did not start")

    def stop(self) -> None:
        if self.proc and self.proc.poll() is None:
            self.proc.terminate()
            try:
                self.proc.wait(timeout=20)
            except subprocess.TimeoutExpired:
                self.proc.kill()


# ------------------------------------------------------------------ transactions


def op_return(data: bytes) -> bytes:
    push = bytes([len(data)]) if len(data) <= 75 else bytes([0x4C, len(data)])
    return b"\x6a" + push + data


def express_script(contract: str, calldata: bytes) -> bytes:
    return op_return(EXPRESS + bytes.fromhex(CONTRACTS[contract]) + b"\x00" + calldata)


FeeFn = Callable[[int, list[TxOutput]], int]


def floor_fee(size: int, outs: list[TxOutput]) -> int:
    """The gas rule: the smallest fee Core relays and mines (pydoge.gas)."""
    return mineable_fee_koinu(size, outs)


async def build(
    client: Client, coins: list[Coin], fixed: list[TxOutput], change: bytes, fee_fn: FeeFn
) -> tuple[str, int, list[TxOutput]]:
    """Signs a tx whose fee is exactly fee_fn(signed size). Returns (raw hex, fee, outputs)."""
    fee = 0
    spent = sum(c[2] for c in coins)
    for _ in range(12):
        outs = fixed + [TxOutput(spent - sum(o.value_koinu for o in fixed) - fee, change)]
        tx = Transaction([TxInput(c[0], c[1]) for c in coins], outs)
        signed = await client.sign_raw_transaction(tx.serialize().hex())
        raw = str(signed["hex"])
        want = fee_fn(len(raw) // 2, outs)
        if want == fee:
            return raw, fee, outs
        fee = want
    raise RuntimeError("fee did not settle (signature size kept changing)")


async def fund(a: Client, addr: str, script: bytes, need: int) -> list[Coin]:
    """Splits mature coinbase coins into `need` confirmed 10 DOGE coins."""
    await a._call("generatetoaddress", 120, addr)  # past coinbase maturity
    coins: list[Coin] = []
    while len(coins) < need:
        rows = sorted((r for r in await a.list_unspent(1) if int(r["amount_koinu"]) > 20 * FUND), key=lambda r: -int(r["amount_koinu"]))
        if not rows:
            await a._call("generatetoaddress", 100, addr)
            continue
        for row in rows:
            if len(coins) >= need:
                break
            value = int(row["amount_koinu"])
            k = min(500, need - len(coins), (value - COIN) // FUND)
            raw, _fee, _outs = await build(a, [(str(row["txid"]), int(row["vout"]), value)], [TxOutput(FUND, script)] * k, script, floor_fee)
            txid = await a.send_raw_transaction(raw)
            coins += [(txid, i, FUND) for i in range(k)]
        await a._call("generatetoaddress", 1, addr)
    return coins


async def wait_seen(b: Client, recs: list[dict[str, Any]], timeout: float) -> None:
    """Marks each accepted record reached_b once B's mempool has it."""
    pending = {r["txid"]: r for r in recs if r.get("accepted")}
    deadline = time.monotonic() + timeout
    while pending and time.monotonic() < deadline:
        pool = set(await b._call("getrawmempool"))
        now = time.monotonic()
        for txid in [t for t in pending if t in pool]:
            r = pending.pop(txid)
            r["reached_b"] = True
            r["seconds_to_b"] = round(now - r["sent_at"], 2)
        if pending:
            await asyncio.sleep(0.25)
    for r in pending.values():
        r["reached_b"] = False


async def mine_and_check(b: Client, addr: str, recs: list[dict[str, Any]], blocks: int = 1) -> None:
    await b._call("generatetoaddress", blocks, addr)
    for r in recs:
        if not r.get("accepted"):
            r["mined"] = False
            continue
        try:
            tx = await b._call("getrawtransaction", r["txid"], 1)
            r["mined"] = int(tx.get("confirmations", 0)) >= 1
        except Exception:
            r["mined"] = False


async def send(a: Client, raw: str, *, gate: bool, rec: dict[str, Any]) -> None:
    rec["sent_at"] = time.monotonic()
    try:
        # gate=True: pydoge's peer-policy check first (the normal path); False: Core decides alone.
        rec["txid"] = await a.send_raw_transaction(raw) if gate else await a._call("sendrawtransaction", raw)
        rec["accepted"] = True
    except Exception as e:  # noqa: BLE001 - the reason is the measurement
        rec["accepted"] = False
        rec["reject"] = str(e)[:200]


# ------------------------------------------------------------------ the three runs


async def run_express(a: Client, b: Client, addr: str, script: bytes, cases: list[dict[str, Any]], coins: list[Coin]) -> list[dict[str, Any]]:
    out: list[dict[str, Any]] = []
    for start in range(0, len(cases), BATCH):
        recs = []
        for case in cases[start : start + BATCH]:
            coin = coins.pop()
            calldata = bytes.fromhex(case["calldata"][2:])
            raw, fee, outs = await build(a, [coin], [TxOutput(0, express_script(case["contract"], calldata))], script, floor_fee)
            assert_gas_plan([raw], {(coin[0], coin[1]): coin[2]})
            rec = {
                "contract": case["contract"],
                "op": case["op"],
                "calldata_bytes": len(calldata),
                "tx_bytes": len(raw) // 2,
                "fee_koinu": fee,
                "dust_outputs": soft_dust_count(outs),
            }
            await send(a, raw, gate=True, rec=rec)
            recs.append(rec)
        await wait_seen(b, recs, 60)
        await mine_and_check(b, addr, recs)
        out += recs
        print(f"express: {len(out)}/{len(cases)}", file=sys.stderr)
    return out


async def run_boundaries(a: Client, b: Client, addr: str, script: bytes, coins: list[Coin]) -> list[dict[str, Any]]:
    swap = express_script("DogeSwap", SAMPLE_SWAP)

    def size_only(size: int, outs: list[TxOutput]) -> int:
        return max(MIN_TX_FEE_KOINU, size_fee_koinu(size, INCLUSION_FEE_PER_KB))

    soft = TxOutput(COIN // 200, script)  # 0.005 DOGE: soft dust, above hard dust
    hard = TxOutput(COIN // 1250, script)  # 0.0008 DOGE: below the 0.001 hard-dust limit
    cases: list[tuple[str, list[TxOutput], FeeFn, dict[str, bool]]] = [
        ("fee exactly at the gas-rule floor", [TxOutput(0, swap)], floor_fee, {"gate_ok": True, "accepted": True, "reached_b": True, "mined": True}),
        ("fee one koinu under the floor", [TxOutput(0, swap)], lambda s, o: floor_fee(s, o) - 1, {"gate_ok": False, "mined": False}),
        ("81 bytes of OP_RETURN data", [TxOutput(0, op_return(b"\x00" * 81))], floor_fee, {"gate_ok": False, "accepted": False}),
        ("two OP_RETURN outputs", [TxOutput(0, swap), TxOutput(0, swap)], floor_fee, {"gate_ok": False, "accepted": False}),
        ("output below hard dust (0.0008 DOGE)", [TxOutput(0, swap), hard], floor_fee, {"gate_ok": False, "accepted": False}),
        ("soft-dust output, dust fee not paid", [TxOutput(0, swap), soft], size_only, {"gate_ok": False, "mined": False}),
        ("soft-dust output, dust fee paid", [TxOutput(0, swap), soft], floor_fee, {"gate_ok": True, "accepted": True, "reached_b": True, "mined": True}),
    ]
    recs = []
    for label, fixed, fee_fn, expect in cases:
        coin = coins.pop()
        raw, fee, outs = await build(a, [coin], fixed, script, fee_fn)
        rec: dict[str, Any] = {"case": label, "tx_bytes": len(raw) // 2, "fee_koinu": fee, "floor_koinu": floor_fee(len(raw) // 2, outs), "expect": expect}
        try:
            assert_gas_plan([raw], {(coin[0], coin[1]): coin[2]})
            rec["gate_ok"] = True
        except (GasCheckError, PolicyError) as e:
            rec["gate_ok"] = False
            rec["gate_reason"] = str(e)[:200]
        await send(a, raw, gate=False, rec=rec)
        recs.append(rec)
    recs += await run_chained_buy(a, script, coins)
    await wait_seen(b, recs, 30)
    await mine_and_check(b, addr, recs, blocks=2)
    for r in recs:
        r["pass"] = all(r.get(k) == v for k, v in r["expect"].items())
    return recs


async def run_chained_buy(a: Client, script: bytes, coins: list[Coin]) -> list[dict[str, Any]]:
    """A first $DFART buy: BORKIN approve, then the buy spending the approve's change while it is
    still unconfirmed. Both are checked as one plan by the gas rule, sent together, and must relay
    to B and be mined in the same block."""
    coin = coins.pop()
    approve = express_script("BorkinYard", SAMPLE_BORKIN_APPROVE)
    buy = express_script("DogFart", SAMPLE_DFART_BUY)
    expect = {"gate_ok": True, "accepted": True, "reached_b": True, "mined": True}
    raw1, fee1, outs1 = await build(a, [coin], [TxOutput(0, approve)], script, floor_fee)
    r1: dict[str, Any] = {"case": "$DFART first buy, tx 1 of 2: BORKIN approve", "tx_bytes": len(raw1) // 2, "fee_koinu": fee1, "floor_koinu": floor_fee(len(raw1) // 2, outs1), "expect": expect}
    await send(a, raw1, gate=True, rec=r1)
    if not r1.get("accepted"):
        r1["gate_ok"] = False
        return [r1]
    change = (str(r1["txid"]), len(outs1) - 1, outs1[-1].value_koinu)
    raw2, fee2, outs2 = await build(a, [change], [TxOutput(0, buy)], script, floor_fee)
    r2: dict[str, Any] = {"case": "$DFART first buy, tx 2 of 2: buy, spending tx 1's unconfirmed change", "tx_bytes": len(raw2) // 2, "fee_koinu": fee2, "floor_koinu": floor_fee(len(raw2) // 2, outs2), "expect": expect}
    try:
        assert_gas_plan([raw1, raw2], {(coin[0], coin[1]): coin[2]})
        r1["gate_ok"] = r2["gate_ok"] = True
    except (GasCheckError, PolicyError) as e:
        r1["gate_ok"] = r2["gate_ok"] = False
        r2["gate_reason"] = str(e)[:200]
    await send(a, raw2, gate=True, rec=r2)
    return [r1, r2]


async def tx_cost(client: Client, txid: str) -> tuple[int, int]:
    """(bytes, fee) of a transaction, from the node's index."""
    tx = await client._call("getrawtransaction", txid, 1)
    spent = 0
    for vin in tx["vin"]:
        prev = await client._call("getrawtransaction", vin["txid"], 1)
        spent += round(float(prev["vout"][vin["vout"]]["value"]) * COIN)
    paid = sum(round(float(v["value"]) * COIN) for v in tx["vout"])
    return int(tx["size"]), spent - paid


async def run_inscriptions(a: Client, b: Client, addr: str, script: bytes, cases: list[dict[str, Any]], coins: list[Coin]) -> list[dict[str, Any]]:
    """The same calls as DRC2.0 call inscriptions: commit, reveal, then the move that runs them."""
    wif = await a._call("dumpprivkey", addr)
    inscriber = Inscriber(a, wif, chain=CHAIN, fee_per_kb=INCLUSION_FEE_PER_KB)
    # The inscriber picks its own coins from the wallet: lock the ones the moves will spend.
    reserved = [coins.pop() for _ in cases]
    await a._call("lockunspent", False, [{"txid": t, "vout": v} for t, v, _ in reserved])
    out = []
    for case in cases:
        calldata = bytes.fromhex(case["calldata"][2:])
        body = json.dumps(
            {"p": "drc20-prog", "op": "call", "c": "0x" + CONTRACTS[case["contract"]], "b": base64.b64encode(b"\x00" + calldata).decode()},
            separators=(",", ":"),
        )
        reveal = await inscriber.mint(addr, "text/plain;charset=utf-8", body.encode().hex())
        reveal_tx = parse_tx(bytes.fromhex(await a.get_tx_hex(reveal)))
        commit = reveal_tx.ins[0].prev_txid
        postage = reveal_tx.outs[0].value_koinu
        coin = reserved.pop()
        raw, _fee, _outs = await build(a, [(reveal, 0, postage), coin], [TxOutput(1, MODULE_SCRIPT)], script, floor_fee)
        assert_gas_plan([raw], {(reveal, 0): postage, (coin[0], coin[1]): coin[2]})
        move = await a.send_raw_transaction(raw)
        recs = [{"txid": t, "accepted": True, "sent_at": time.monotonic()} for t in (commit, reveal, move)]
        await wait_seen(b, recs, 60)
        await mine_and_check(b, addr, recs)
        costs = [await tx_cost(b, t) for t in (commit, reveal, move)]
        out.append(
            {
                "contract": case["contract"],
                "op": case["op"],
                "calldata_bytes": len(calldata),
                "txs": 3,
                "tx_bytes": sum(c[0] for c in costs),
                "fee_koinu": sum(c[1] for c in costs),
                "reached_b": all(r["reached_b"] for r in recs),
                "mined": all(r["mined"] for r in recs),
            }
        )
    return out


# ------------------------------------------------------------------ report


def med(xs: list[float]) -> float:
    return statistics.median(xs) if xs else 0


def doge(koinu: float) -> str:
    return f"{koinu / COIN:.5f}"


def summarize(express: list[dict[str, Any]], bounds: list[dict[str, Any]], inscr: list[dict[str, Any]], env: dict[str, Any]) -> str:
    L = [f"# DRC2.0 packed Express calls on regtest, {env['date']}", ""]
    L += [f"dogecoind `{env['node']}`, pydoge {env['pydoge']}, cases seed {env['seed']}, {env['n']} per op.", ""]
    L += ["Every transaction was built at the gas-rule floor, sent to node A only, received by node B over P2P", "and mined by B. Mainnet relay policy (`acceptnonstdtxn=0`).", ""]
    L += ["## Express, one transaction per action", "", "| Contract | Op | n | Calldata bytes (min / median / max) | Tx bytes (median) | Fee Ð (median) | Relayed | Mined | Seconds to B (median) |", "| --- | --- | --- | --- | --- | --- | --- | --- | --- |"]
    groups: dict[tuple[str, str], list[dict[str, Any]]] = {}
    for r in express:
        groups.setdefault((r["contract"], r["op"]), []).append(r)
    for (c, op), rs in groups.items():
        cb = sorted(r["calldata_bytes"] for r in rs)
        relayed = sum(1 for r in rs if r.get("reached_b"))
        mined = sum(1 for r in rs if r.get("mined"))
        L.append(
            f"| {c} | {op} | {len(rs)} | {cb[0]} / {med(cb):g} / {cb[-1]} | {med([r['tx_bytes'] for r in rs]):g} | {doge(med([r['fee_koinu'] for r in rs]))} | {relayed}/{len(rs)} | {mined}/{len(rs)} | {med([r['seconds_to_b'] for r in rs if 'seconds_to_b' in r]):g} |"
        )
    if inscr:
        L += ["", "## Same calls as inscriptions (commit + reveal + move)", "", "| Contract | Op | n | Txs | Tx bytes (median) | Fee Ð (median) | Express fee Ð (median) | Express is cheaper by |", "| --- | --- | --- | --- | --- | --- | --- | --- |"]
        ig: dict[tuple[str, str], list[dict[str, Any]]] = {}
        for r in inscr:
            ig.setdefault((r["contract"], r["op"]), []).append(r)
        for key, rs in ig.items():
            ef = med([r["fee_koinu"] for r in groups.get(key, [])])
            inf = med([r["fee_koinu"] for r in rs])
            L.append(f"| {key[0]} | {key[1]} | {len(rs)} | 3 | {med([r['tx_bytes'] for r in rs]):g} | {doge(inf)} | {doge(ef)} | {inf / ef:.1f}x |" if ef else f"| {key[0]} | {key[1]} | {len(rs)} | 3 | | {doge(inf)} | | |")
    L += ["", "## Boundaries (the rules hold exactly where the gas rule says)", "", "| Case | Fee koinu | Floor koinu | pydoge gate | Core (node A) | Reached B | Mined | Result |", "| --- | --- | --- | --- | --- | --- | --- | --- |"]
    for r in bounds:
        L.append(
            f"| {r['case']} | {r['fee_koinu']} | {r['floor_koinu']} | {'ok' if r['gate_ok'] else 'refused'} | {'accepted' if r['accepted'] else 'refused'} | {r.get('reached_b', False)} | {r['mined']} | {'PASS' if r['pass'] else 'FAIL'} |"
        )
    L += ["", "Raw measurements: `raw.jsonl` (one line per transaction). Rerun with the command in `bench/README.md`.", ""]
    return "\n".join(L)


async def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--cases", required=True, help="output of tools/packed/cases.mjs")
    p.add_argument("--limit", type=int, default=0, help="at most this many cases per op (0 = all)")
    p.add_argument("--inscribe", type=int, default=20, help="inscription-path samples per op (0 = skip)")
    p.add_argument("--out", default="", help="results folder (default bench/results/<date>)")
    p.add_argument("--keep", action="store_true", help="keep the node datadirs")
    args = p.parse_args()

    binary = os.environ.get("DOGECOIND") or shutil.which("dogecoind")
    if not binary:
        raise SystemExit("dogecoind not found: set DOGECOIND to the 1.14.9 binary")
    doc = json.loads(Path(args.cases).read_text(encoding="utf-8"))
    cases = doc["cases"]
    if args.limit:
        kept: list[dict[str, Any]] = []
        count: dict[tuple[str, str], int] = {}
        for c in cases:
            k = (c["contract"], c["op"])
            if count.get(k, 0) < args.limit:
                count[k] = count.get(k, 0) + 1
                kept.append(c)
        cases = kept
    samples: list[dict[str, Any]] = []
    if args.inscribe:
        per: dict[tuple[str, str], int] = {}
        for c in cases:
            k = (c["contract"], c["op"])
            if per.get(k, 0) < args.inscribe:
                per[k] = per.get(k, 0) + 1
                samples.append(c)

    tmp = Path(tempfile.mkdtemp(prefix="drc2-bench-"))
    b_node = Node("b", binary, tmp, listen=True)
    a_node = Node("a", binary, tmp, listen=False, connect=b_node.p2p_port)
    try:
        b_node.start()
        a_node.start()
        async with Client(a_node.url, USER, PASSWORD) as a, Client(b_node.url, USER, PASSWORD) as b:
            await b_node.ready(b)
            await a_node.ready(a)
            for _ in range(120):
                if int(await b._call("getconnectioncount")) >= 1:
                    break
                await asyncio.sleep(0.5)
            else:
                raise SystemExit("node A never connected to node B")
            addr = await a.getnewaddress("bench")
            script = address_script(addr, CHAIN)
            coins = await fund(a, addr, script, len(cases) + len(samples) + 16)
            bounds = await run_boundaries(a, b, addr, script, coins)
            express = await run_express(a, b, addr, script, cases, coins)
            inscr = await run_inscriptions(a, b, addr, script, samples, coins) if samples else []
            net = await a._call("getnetworkinfo")
            try:
                from importlib.metadata import version

                pyd = version("pydoge")
            except Exception:  # noqa: BLE001
                pyd = "unknown"
            env = {"date": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d %H:%M UTC"), "node": net.get("subversion"), "pydoge": pyd, "seed": doc["seed"], "n": doc["n"]}
    finally:
        a_node.stop()
        b_node.stop()
        if not args.keep:
            shutil.rmtree(tmp, ignore_errors=True)

    out = Path(args.out) if args.out else ROOT / "bench" / "results" / dt.datetime.now().strftime("%Y-%m-%d-%H%M")
    out.mkdir(parents=True, exist_ok=True)
    with open(out / "raw.jsonl", "w", encoding="utf-8") as f:
        for kind, rows in (("boundary", bounds), ("express", express), ("inscription", inscr)):
            for r in rows:
                r.pop("sent_at", None)
                f.write(json.dumps({"kind": kind, **r}) + "\n")
    (out / "summary.md").write_text(summarize(express, bounds, inscr, env), encoding="utf-8")
    (out / "env.json").write_text(json.dumps(env, indent=2) + "\n", encoding="utf-8")
    failed = [r["case"] for r in bounds if not r["pass"]] + [f"{r['contract']}.{r['op']}" for r in express if not r.get("mined")]
    print(f"results: {out}")
    if failed:
        print("FAILED:\n  " + "\n  ".join(sorted(set(failed))), file=sys.stderr)
        return 1
    print("all boundary cases passed; every Express call relayed and mined")
    return 0


if __name__ == "__main__":
    sys.exit(asyncio.run(main()))
