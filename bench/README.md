# DRC2.0 packed-call benchmark

Proof, not estimates: every number this benchmark publishes comes from real transactions on a
local Dogecoin regtest network, built, relayed between two nodes, and mined.

## What it measures

* **Express, one transaction per action.** 1,000 random valid calls per op (`tools/packed/cases.mjs`,
  seeded, so anyone gets the same cases), each built at the gas-rule floor, sent to node A only,
  received by node B over P2P, mined by B. Recorded per transaction: calldata bytes, transaction
  bytes, fee, dust outputs, accepted, reached B, seconds to reach B, mined.
* **The same calls as inscriptions** (commit + reveal + the move that runs them), sampled per op,
  for a measured comparison.
* **Boundaries.** The rules hold exactly where the gas rule says: a fee at the floor relays and is
  mined; one koinu under is never mined; an 81-byte `OP_RETURN`, two `OP_RETURN`s and hard dust are
  refused; a soft-dust output is mined only when its 0.01 Ð is paid. Each case checks both pydoge's
  gate and Core itself.
* **Chained calls.** A first $DFART buy ([DFART.md](../DFART.md)): a BORKIN approve, then the buy
  spending the approve's unconfirmed change, checked as one gas plan, sent together, and both must
  reach node B and be mined.

The nodes run mainnet relay policy (`acceptnonstdtxn=0`; regtest would otherwise accept
non-standard transactions and hide the failures we test for).

**Not yet measured (phase 1):** contract execution. Contracts are not deployed on the regtest
chain, so the DRC2.0 engine does not run them; contract addresses are placeholders. Regtest also
cannot show mainnet mempool load or real miners' choices.

## Run it

Needs Node 22+, Python 3.11+, pydoge (`pip install -e ../../pydoge`) and `dogecoind` 1.14.9.

```powershell
node tools/packed/gen.mjs --check
New-Item -ItemType Directory -Force bench/out | Out-Null
node tools/packed/cases.mjs --n 1000 --seed 1 > bench/out/cases.json
$env:DOGECOIND = 'C:\path\to\dogecoind.exe'
python bench/regtest/express_bench.py --cases bench/out/cases.json
```

Quick run: add `--limit 50 --inscribe 5`. Results land in `bench/results/<date>/`:
`summary.md` (the tables), `raw.jsonl` (one line per transaction) and `env.json` (node and
library versions, seed). The script exits 1 if any boundary case fails or any Express call is not
mined.

The harness starts its own two nodes in a temp folder with random ports, refuses to run unless
both report `regtest`, and deletes the folder afterwards (`--keep` keeps it).

## Beat it

Found a smaller encoding, a cheaper layout, or a case where a rule doesn't hold? Open a PR with the
change and a rerun of this benchmark.
