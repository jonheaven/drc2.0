# DRC2.0

**Smart contracts for DRC-20 tokens on Dogecoin.**

DRC2.0 runs Ethereum contracts next to the DRC-20 ledger. You deploy and call contracts with
Doginals inscriptions, or with a single `OP_RETURN` transaction. DRC-20 tokens move into
contracts with a deposit and come back to L1 with a withdrawal. Every indexer runs the
same EVM on the same chain data and reaches the same state. Dogecoin consensus does not
change.

It is a Dogecoin port of Best in Slot's [BRC2.0](https://github.com/bestinslot-xyz/brc20-prog-module-proposal),
with three additions Bitcoin does not have: one-transaction **Express** calls, a Dogecoin
signed-message precompile, and CLTV time locks.

| | |
| --- | --- |
| Status | **Release candidate 1.0.0-rc.1.** Mainnet activation: **block 6,500,000**. |
| Normative spec | [spec.md](spec.md) |
| Engine | [drc20-prog](https://github.com/jonheaven/drc20-prog) (Rust, revm, Prague) |
| Reference indexer | dogex (`/api/drc2/*`), open source at its public launch |
| Inscriptions | `{"p":"drc20-prog","op":"deploy\|call\|transact",…}`, `{"p":"drc20-module","op":"withdraw",…}` |
| Module script | `OP_RETURN "DRC20PROG"` (`6a09445243323050524f47`) |
| Express | `OP_RETURN D4 01 01 <contract> <enc> <calldata>` (≤ 80 bytes) |
| Chain id | `0x4452433230` (`DRC20`) |
| Accounts | `keccak256(scriptPubKey)[12..]`: every Dogecoin address has one |
| License | [CC0 1.0](LICENSE) (public domain); contracts MIT |

## How it works

1. **Deposit.** Inscribe a DRC-20 `transfer`, then send it to the module script. The
   ledger hands the tokens to the module; the EVM mints them, 18 decimals, to your account.
2. **Use.** Your tokens are ERC-20s. Swap them on [DogeSwap](contracts/DogeSwap.sol) (0.30%, all to liquidity
   providers, no owner), pool
   them, lock them, [airdrop](AIRDROP.md) them to a list in one call, build on them.
3. **Call.** Inscribe `{"p":"drc20-prog","op":"call","c":"0x…","b":"…"}` and send it to the
   module script, or put up to 56 bytes of calldata in one `OP_RETURN` (Express).
4. **Withdraw.** Inscribe `{"p":"drc20-module","op":"withdraw","tick":"…","amt":"…","module":"DRC20PROG"}`
   and send it to whoever should receive the tokens on L1.

Wallets sign with Dogecoin keys. Nobody needs MetaMask.

## Repository layout

| Path | Contents |
| --- | --- |
| [spec.md](spec.md) | Normative specification (RFC 2119) |
| [vectors/](vectors/) | Test vectors: accounts, module script, Express, message digest, CLTV locks, gas |
| [reference/drc2.mjs](reference/drc2.mjs) | Dependency-free reference helpers (Node); `node reference/vectors.mjs` checks every vector |
| [contracts/](contracts/) | DogeSwap AMM, Drc2Airdrop multisend and Htlc swap escrow: sources, compiled artifacts and deploy inscription bodies |
| [PACKED.md](PACKED.md) | Packed calls: one format that fits every contract action in one Express call; layouts in `packed/`, generator in `tools/packed/` |
| [BURY.md](BURY.md) | BorkinYard: bury your DOGE (a CLTV lock to your own key) and share BORKIN every block |
| [DFART.md](DFART.md) | DogFart ($DFART): a bonding curve priced in BORKIN where everyone in a block pays one price, graduating into a DogeSwap pool locked by code |
| [AIRDROP.md](AIRDROP.md) | Drc2Airdrop: pay a list of accounts in one call (optional contract) |
| [SWAPS.md](SWAPS.md) | Htlc: trustless cross-chain swaps (DOGE ⇄ USDC on Base, DRC2.0 tokens), draft |
| [tools/deploy-body.mjs](tools/deploy-body.mjs) | Builds a deploy inscription body from a compiled contract |
| [IMPLEMENTATION.md](IMPLEMENTATION.md) | How the reference indexer implements it |
| [DXD.md](DXD.md) | Pairing with DXD for DOGE ↔ token pools |
| [STABLECOINS.md](STABLECOINS.md) | What a dollar token on DRC2.0 needs (an issuer) |
| [CHANGELOG.md](CHANGELOG.md) | Revisions |

## Credit

BRC2.0, its engine and its controller contract are the work of
[Best in Slot](https://bestinslot.xyz) (Apache-2.0). DRC-20 on Dogecoin follows
wonky-dogeord's envelope rules (CC0). DRC2.0 adapts them; mistakes in the adaptation are
ours.
