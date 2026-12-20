# DRC2.0 and DXD

DRC2.0 and [DXD](https://github.com/jonheaven/dxd-spec) split the trading problem along the line
Dogecoin draws.

| | DXD | DRC2.0 + DogeSwap |
|---|---|---|
| Pairs | DOGE ↔ token (Ðunes, ÐogeTreats, DRC-20) | DRC-20 ↔ DRC-20 |
| Where the reserves are | L1 outputs at a published vault address | DogeSwap's EVM balance |
| Who can move them | the vault key holder (trusted, watched) | nobody: only the contract's rules |
| Settlement | a later payout signed by the vault | in the same engine block, by every indexer |
| Curve | `x·y = k`, 30 or 100 bps tier, 5 bps protocol | `x·y = k`, 30 bps, all to liquidity providers |

## Why DOGE does not go into the EVM

DRC2.0 is an indexer protocol. Indexers can agree that a DRC-20 balance moved, because the
DRC-20 ledger is itself indexer state. They cannot move DOGE: DOGE is Dogecoin consensus
state, and Dogecoin has no covenant that lets a contract pay DOGE out. Any "wrapped DOGE"
on DRC2.0 needs a custodian who holds real DOGE and honours withdrawals. That is DXD's
trust model, said plainly, not a trustless bridge.

So the honest design is:

1. **DOGE ↔ DRC-20 on DXD.** The vault is public, the curve and fees are public, and a
   second indexer refuses any payout that does not match.
2. **DRC-20 ↔ DRC-20 on DogeSwap.** Trustless, atomic, composable with other contracts.
3. **Route through both.** DOGE → `WOWDOG` on DXD, deposit, `WOWDOG` → `XYZABC` on
   DogeSwap. The site quotes the route as one trade and shows both legs.

## Later: same-transaction DOGE payments

A contract can check that the transaction carrying its call also paid DOGE to an address
it names: precompile `0xfa` gives the current txid and `0xfd` its outputs. That allows
sales that are paid in DOGE and settled in DRC2.0 (an NFT, a token sale at a fixed price)
without a custodian, because the DOGE goes straight to the seller. It does not allow a
pool to pay DOGE out, so it does not replace DXD.

## Adapting DXD

DXD needs no change to price DRC-20s in DOGE. One addition is worth making once pools
exist: a DXD pool may name a DogeSwap pool id it routes through, so indexers can publish
DOGE prices for DRC2.0 tokens that have no DXD pool of their own.
