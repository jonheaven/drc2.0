# Changelog

## Unreleased

* DogFart (MIT), "$DFART" ([DFART.md](DFART.md), dogespecs ADR-024): a meme coin sold on a
  constant-product curve priced in BORKIN. Each block's orders clear at one price
  `(x + B) / (y + D)`, a block moves the price at most 5% (the bigger side fills pro rata), orders
  before block 6,530,400 clear together, and at 14,400,000 BORKIN raised the contract seeds a
  DFART/BORKIN DogeSwap pool at the curve's last price and keeps the shares forever. 1B max supply,
  no fee, no owner, no premine. Reference model `reference/dogfart.mjs`, vectors
  `vectors/dog_fart.json`, packed layout `packed/DogFart.json`, an approve + buy chain in the
  regtest bench, brand art in `brand/dfart/` (with `logo-64.png`, the 942-byte on-chain logo from
  `tools/pixel-logo.mjs`), launch kit in `launch/DFART.md`. BorkinYard, DogeSwap and the logo id are
  constructor arguments, so the doginals.lol studio wizard can deploy it without a recompile. No
  protocol change.
* Packed calls ([PACKED.md](PACKED.md), dogespecs ADR-022): one format for every contract's
  Express calls. Minimal LEB128 numbers, decimal amounts (`m × 10^e`), floors rounded down to 6
  significant digits, one encoding per value, and every trade must carry a floor and a deadline.
  Layouts live in `packed/*.json`; `tools/packed/gen.mjs` generates the Solidity dispatchers,
  vectors (`vectors/packed_*.json`) and the wallet's copy, and proves every op fits 56 bytes at
  its largest. DogeSwap and BorkinYard now use it: a typical swap is 10 bytes instead of 42,
  `remove` carries a deadline, and BORKIN transfers, approvals and share transfers fit Express.
  Contracts expose `PACKED_CALLS() = 1`. No protocol change: to the engine it is ordinary calldata.
* BorkinYard (MIT), "Bury your DOGE" ([BURY.md](BURY.md), ADR-020): one Dogecoin
  transaction CLTV-locks DOGE to the owner's own key and calls the contract by Express; the
  contract checks the lock with precompiles `0xfa`/`0xfd`/`0xfb` and shares BORKIN per block
  across all buried DOGE. Vectors in `vectors/borkin_yard.json`. 10,000 BORKIN per block from block
  6,520,320. No protocol change.
* DogeSwap (MIT): no protocol fee, the whole 0.30% stays with liquidity providers, and
  nothing depends on who deploys it. Swaps take a deadline height; two-hop swaps (`0x02`),
  Express add liquidity (`0x04`) and Express create pool (`0x05`), in the packed-call format
  above. `tools/compile.mjs` pins the build. The two earlier test deploys (`0xe997…adb3`,
  `0x6da4…137d`) are not the venue. No protocol change.
* §8.1: the genesis engine block's parent hash is zero and no engine block exists below it.
  Clarification of the existing rule (the reference engine needed a fix to open a genesis
  above height 0).
* Htlc (MIT): hash time-locked escrow for cross-chain swaps, one bytecode for Base and DRC2.0
  ([SWAPS.md](SWAPS.md)). Draft; no protocol change.
* Mainnet activation moved from block 6,510,000 to **6,500,000**, published at block
  6,499,961, before either height was reached.
* Drc2Airdrop (MIT): optional stateless multisend contract, artifact and deploy body
  ([AIRDROP.md](AIRDROP.md)). No protocol change.

## 1.0.0-rc.1 (2026-12-15)

First public draft.

* Inscription operations `deploy` / `call` / `transact` and `withdraw` (BRC2.0 wire with
  `drc20-*` names and the `DRC20PROG` module script).
* Deposits from DRC-20 v1.1 transfer inscriptions; senders limited to P2PKH and P2SH.
* Chained inscription bodies for contract deploys larger than one scriptSig.
* Express: one-transaction calls in `OP_RETURN` (`0xD4`).
* Precompiles: Dogecoin signed message at `0xfe`, CLTV P2SH lock at `0xfb`.
* Prague and RLP transaction hashes from genesis; chain id `DRC20`; 120-block reorg window.
* Mainnet activation at block 6,500,000.
* DogeSwap AMM (MIT) and test vectors.
