# Changelog

## Unreleased

* BorkinYard (MIT), "Bury your DOGE" ([BURY.md](BURY.md), ADR-020, proposed): one Dogecoin
  transaction CLTV-locks DOGE to the owner's own key and calls the contract by Express; the
  contract checks the lock with precompiles `0xfa`/`0xfd`/`0xfb` and shares BORKIN per block
  across all buried DOGE. Vectors in `vectors/borkin_yard.json`. Reward and start block await
  sign-off. No protocol change.
* DogeSwap 2 (MIT) replaces DogeSwap 1. The 0.05% protocol fee to the deployer is gone: the
  whole 0.30% stays with liquidity providers, and nothing depends on who deploys it. Swaps
  take a deadline height; two-hop swaps (`0x02`), Express add liquidity (`0x04`) and Express
  create pool (`0x05`). The packed swap is now 42 bytes. `tools/compile.mjs` pins the build.
  The two DogeSwap 1 deployments (`0xe997…adb3`, `0x6da4…137d`) are not the venue.
  No protocol change.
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
