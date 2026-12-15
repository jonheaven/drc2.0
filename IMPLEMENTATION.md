# Implementation notes

The reference implementation is two pieces:

* **[drc20-prog](https://github.com/jonheaven/drc20-prog)**, a fork of Best in Slot's
  `brc20-programmable-module` 0.17.2 with the Dogecoin changes of spec §7 and §12, and an
  `embed` module: a synchronous facade (`deploy`, `call`, `transact`, `deposit`,
  `withdraw`, `finalise_block`, `reorg`, `commit`) plus an in-process JSON-RPC dispatcher.
* **[dogex](https://github.com/jonheaven/dogex)** opens the engine inside its DRC-20 lane
  (`src/drc2/`). The lane already computes the DRC-20 sat flow, so deposits, withdrawals
  and module inscriptions are hooks on events it already emits.

## Ordering inside a block

dogex walks transactions in block order. For each transaction the sat flow emits
inscription events (reveals, then moves of tracked inscriptions). Before handling the
first event of transaction `n`, dogex runs the Express calls of transactions `< n`; after
the block, the rest. That gives spec §6.3's order.

## Engine and ledger commits

The lane writes a batch of blocks atomically. The engine commits right after that write.
At the start of every batch, dogex compares heights: if the engine is ahead (crash after
the engine's commit, or a reorg), it reorgs the engine down; if the ledger is ahead
(crash between the two commits), it rolls the ledger back. Both keep enough history
(engine 120 blocks, ledger 1,000) for any realistic gap.

## Sender lookups

Inscription senders are the owners the sat flow already tracks. Express senders need the
script of input 0's prevout: from the same block when the parent is there, else from
Dogecoin Core `getrawtransaction` (needs `-txindex=1`). A failed lookup fails the batch,
which retries; it never skips the call.

## Testing

* `node reference/vectors.mjs` checks the reference helpers against `vectors/`.
* drc20-prog unit tests cover the `0xfe` and `0xfb` precompiles and the facade.
* dogex unit tests cover operation parsing and Express decoding (`src/drc2/ops.rs`).

Not yet covered end to end: a regtest run with real inscriptions through deposit, swap
and withdraw. That is the next milestone before mainnet activation.
