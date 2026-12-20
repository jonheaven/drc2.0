# DRC2.0 — Specification

**Version 1.0.0-rc.1 · Status: Release candidate · Mainnet activation: block 6,500,000**

The key words MUST, MUST NOT, REQUIRED, SHALL, SHOULD, SHOULD NOT, RECOMMENDED, MAY
and OPTIONAL are to be read as in RFC 2119.

DRC2.0 adds Ethereum-compatible smart contracts to [DRC-20](https://github.com/jonheaven/drc-20)
on Dogecoin. Contracts are deployed and called by Doginals inscriptions and by
one-transaction `OP_RETURN` calls. DRC-20 tokens move into the contract layer by a deposit
and back out by a withdrawal. Indexers run the same deterministic EVM and reach the same
state. Dogecoin consensus is unchanged.

DRC2.0 is a port of Best in Slot's [BRC2.0](https://github.com/bestinslot-xyz/brc20-prog-module-proposal)
(BRC-20 programmable module) to Dogecoin. §12 lists every difference.

---

## 1. Terms

| Term | Meaning |
|---|---|
| **Engine** | The EVM state machine of §8. The reference is [`drc20-prog`](https://github.com/jonheaven/drc20-prog). |
| **Ledger** | The DRC-20 v1.1 ledger (balances, transferable balances, tokens). |
| **Module script** | `OP_RETURN OP_PUSHBYTES_9 "DRC20PROG"` = `6a09445243323050524f47`. |
| **Owner** | Who holds an output, keyed as the ledger keys it: the address for P2PKH and P2SH, else hex `hash160(script)`. |
| **Module inscription** | An inscription whose body is a valid operation of §4.1 or §5.2. |
| **First move** | The first transaction that spends the output an inscription was revealed into. |
| **Engine block** | One engine block per Dogecoin block at or above activation. |

Heights are Dogecoin block heights. Byte strings are hex unless noted. Amounts in JSON are
decimal strings.

## 2. Activation and parameters

| Parameter | Value |
|---|---|
| Activation height `A` (mainnet) | **6,500,000** |
| Genesis engine block | height `A − 1` (§8.1) |
| Chain id | `0x4452433230` (ASCII `DRC20`, 293,437,911,600); testnets `0x445243323074` (`DRC20t`) |
| EVM specification | Prague, from genesis |
| Transaction hash | RLP hash, from genesis |
| Gas limit per operation | 12,000 × body length in bytes (§8.3) |
| Calldata limit | 1 MiB after decompression |
| Reorg window an indexer MUST support | 120 blocks |
| Express carrier | `OP_RETURN` data starting `0xD4` (§6) |

An indexer MUST NOT apply any DRC2.0 rule below `A`. At and above `A`, every rule of this
document applies, and DRC-20 balances depend on it (§5): a DRC-20 indexer that ignores
DRC2.0 computes different balances from `A` on.

## 3. Accounts

### 3.1 Address derivation

The DRC2.0 account of a Dogecoin output script is

```
evm_address = keccak256(script)[12..32]
```

where `script` is the raw `scriptPubKey` bytes and `keccak256` is Ethereum's Keccak-256.
This is BRC2.0's rule unchanged. It is **not** derived from a public key: one key controls
a different DRC2.0 account for each script it can spend (P2PKH, P2SH-wrapped, …).

Vectors: [`vectors/accounts.json`](vectors/accounts.json).

### 3.2 Senders

An operation's **sender** is defined per operation (§4.2, §5, §6). A sender MUST be a P2PKH
or P2SH script. The ledger keys other scripts by `hash160`, from which the script cannot be
recovered, so their account cannot be computed. An operation whose sender is any other
script is refused (§4.2, §5.1, §6.3).

### 3.3 Keys

Users sign Dogecoin transactions with Dogecoin keys; no Ethereum key is involved in
inscription or Express operations. The EVM `msg.sender` of such an operation is the
sender's §3.1 address. The `transact` operation (§4.1) carries EIP-155 transactions signed
with an Ethereum key instead; its sender is that key's Ethereum address.

## 4. Programmable inscriptions

### 4.1 Body

A module inscription is a Doginals inscription read with the DRC-20 v1.1 envelope rules
(wonky-dogeord, input 0's scriptSig), with:

* content type starting `text/plain` or `application/json` (case-insensitive);
* a body that is one JSON object;
* `"p": "drc20-prog"` and one of these operations:

| `op` | Fields | Engine call |
|---|---|---|
| `deploy` or `d` | exactly one of `d`, `b` | deploy contract (`brc20_deploy`) |
| `call` or `c` | exactly one of `c`, `i`; exactly one of `d`, `b` | call contract (`brc20_call`) |
| `transact` or `t` | exactly one of `d`, `b` | signed EIP-155 transactions (`brc20_transact`) |

* `d`: calldata (or init code) as hex, `0x` prefix optional.
* `b`: base64 (padding optional) of one **encoding byte** followed by the data:
  `0x00` raw, `0x01` [nada](https://crates.io/crates/nada), `0x02` zstd (frame).
* `c`: contract address, `0x` + 40 hex characters, case-insensitive.
* `i`: inscription id of the contract's deploy inscription (`<txid>i0`).

Other fields are ignored. A field present with an empty string counts as absent. A body
that breaks any rule above is not a module inscription and has no DRC2.0 effect.

### 4.2 Execution on first move

A module inscription does nothing when revealed. It executes on its **first move**, and
only if that move puts it on an output whose script is the module script. Then:

* **sender** = the owner of the output it was revealed into (the inscriber, who signed the
  move);
* **inscription id** = its id (§4.3);
* **byte length** = the body length in bytes;
* **txid** = the moving transaction's txid (exposed by precompile `0xfa`).

If the first move lands anywhere else (another output, the fee), the inscription is spent
as an operation and never executes. An inscription revealed directly into the module
script, or into the fee, never executes.

Wallets put the module script on output 0 of the moving transaction with a value of at
least 1 koinu, so the inscription's first sat lands on it. Dogecoin Core relays a
nonzero-value `OP_RETURN` (it is exempt from the dust rule, §13). That value is burned.

### 4.3 Single and chained bodies

A body that fits in one reveal has id `<reveal txid>i0`.

A body larger than one scriptSig is a chain (Doginals multi-transaction inscription). Its
id is `<first txid>i0`, and it is revealed, for §4.2, by its **last** piece (the
transaction that completes the countdown), into that transaction's outputs. An indexer
MUST assemble a chain only if:

* the first piece is at or above `A`;
* the body bytes carried by the first piece contain the ASCII string `drc20-prog`;
* the assembled body is at most 2 MiB.

Wallets SHOULD write `"p":"drc20-prog"` as the first JSON member so the first piece always
carries it. Contract deploys are the expected use: [DogeSwap](contracts/DogeSwap.sol)
compiles to a 4,541-byte body.

## 5. DRC-20 bridge

### 5.1 Deposit

A DRC-20 transfer inscription (DRC-20 v1.1 `transfer`) whose first move lands on the
module script is a **deposit**, at or above `A`:

1. If the sender (the inscription's holder before the move) is not P2PKH or P2SH, or the
   token is in the cursed record, the transfer settles back to the sender as if sent to the
   fee, and nothing else happens.
2. Otherwise the ledger settles the transfer with the module script as receiver (the
   module's owner key holds every deposited token).
3. The engine mints `amt × 10^(18 − dec)` of the ticker to the sender's account
   (`brc20_deposit`), where `dec` is the token's decimals.
4. If the engine reports failure, the ledger moves the amount back from the module to the
   sender.

The engine ticker is the token's tick lowercased (UTF-8), so `WOWDOG`, `wowdog` and
`WowDog` are one token, as in the ledger.

### 5.2 Withdraw

A **withdraw inscription** is a body

```json
{"p":"drc20-module","op":"withdraw","tick":"<tick>","amt":"<amount>","module":"DRC20PROG"}
```

with the content-type rule of §4.1. It executes on its first move, wherever that lands:

* **sender** = the holder before the move;
* **receiver** = the owner of the output it moves to; if it moves to the fee or onto the
  module script, the sender.

Then, at or above `A`:

1. `tick` MUST name a live (not cursed) token; `amt` MUST be a valid nonzero amount for its
   decimals under the DRC-20 amount rules; the sender MUST be P2PKH or P2SH; the module's
   available ledger balance MUST be at least `amt`. Otherwise the withdraw fails.
2. The engine burns `amt × 10^(18 − dec)` from the sender's account (`brc20_withdraw`).
3. Only if the engine succeeds, the ledger moves `amt` from the module to the receiver.

A failed withdraw changes no balance. Its receipt records the reason.

### 5.3 Invariants

For every ticker, the module's ledger balance is at least the engine's total supply of
that ticker divided by `10^(18 − dec)`. Tokens sent to the module before `A` stay in the
module's ledger balance and are never minted in the engine.

## 6. Express

### 6.1 Format

An **Express call** is a transaction output whose script is exactly `OP_RETURN` followed by
one push (`OP_PUSHBYTES_n` or `OP_PUSHDATA1`) of data:

| Offset | Bytes | Field |
|---|---|---|
| 0 | 1 | `0xD4` |
| 1 | 1 | version `0x01` |
| 2 | 1 | op `0x01` (call) |
| 3 | 20 | contract address |
| 23 | 1 | encoding byte (`0x00` raw, `0x01` nada, `0x02` zstd) |
| 24 | ≤ 56 | calldata, encoded |

The data MUST be 24 to 80 bytes. Any other version, op, encoding byte or shape is not an
Express call. Only the first output that is an Express call counts. (Dogecoin Core relays
one `OP_RETURN` per transaction, of at most 80 data bytes.)

Vectors: [`vectors/express.json`](vectors/express.json).

### 6.2 Execution

At or above `A`, an Express call runs `brc20_call` with:

* **sender** = the script of the output input 0 spends;
* **contract** = the 20-byte address;
* **calldata** = the encoding byte and calldata, as the `b` form of §4.1;
* **inscription id** = `<txid>x0`;
* **byte length** = the transaction's serialized size;
* **txid** = the transaction's txid.

### 6.3 Order and refusal

Within a block, operations run in transaction order. Within a transaction, the inscription
events of that transaction (deposits, withdrawals, module inscriptions, in the order the
DRC-20 sat flow emits them) run first, then its Express call. If the sender is not P2PKH
or P2SH, the call is refused (it gets a receipt and does not run).

Express is a DRC2.0 extension. BRC2.0 has none: on Bitcoin every call is an inscription.

## 7. Precompiles

The engine's precompiles are BRC2.0's except:

### 7.1 `0x00000000000000000000000000000000000000fe`: Dogecoin message verify

```solidity
function verify(bytes pkscript, bytes message, bytes signature) returns (bool success);
```

Replaces BIP-322 verification (Dogecoin has no BIP-322 or Taproot). `signature` is the
65-byte compact recoverable signature Dogecoin Core's `signmessage` makes, raw or as its
base64 text. The digest is

```
sha256d( CompactSize(25) ‖ "Dogecoin Signed Message:\n" ‖ CompactSize(len(message)) ‖ message )
```

The header byte MUST be 27–34 (31–34: compressed key). The recovered key MUST match
`pkscript`: a P2PKH whose hash160 is the key's (in the form the header names) or a P2PK of
that exact key. On success it returns `true`; on any failure the call reverts. Messages
over 32 KiB revert. Vectors: [`vectors/message_digest.json`](vectors/message_digest.json).

### 7.2 `0x00000000000000000000000000000000000000fb`: CLTV locked pkscript

```solidity
function getLockedPkscript(bytes pkscript, uint256 unlock_height) returns (bytes locked_pkscript);
```

Same selector as BRC2.0's, different meaning: BRC2.0 builds a Taproot CSV script;
Dogecoin has no Taproot and CSV (BIP-68/112) never activated on mainnet (§13). DRC2.0
returns the P2SH script of

```
<unlock_height> OP_CHECKLOCKTIMEVERIFY OP_DROP OP_DUP OP_HASH160 <pkh> OP_EQUALVERIFY OP_CHECKSIG
```

where `<pkh>` is the hash160 of `pkscript`, which MUST be P2PKH, and `unlock_height` MUST
be 1 to 499,999,999 (a height, not a time). Contracts use it to check that an L1 output is
time-locked to a user (staking, vesting). Vectors: [`vectors/cltv_lock.json`](vectors/cltv_lock.json).

### 7.3 Unchanged

`0xfd` (transaction details), `0xfc` (last sat location) and `0xfa` (current txid) behave
as in BRC2.0 over Dogecoin transactions. `0xfd` and `0xfc` read the chain through the
indexer's node (`getrawtransaction`, so Core needs `-txindex=1`); their answers MUST NOT
depend on the mempool.

## 8. Execution

### 8.1 Genesis

At height `A`, before any operation of block `A`, the engine is initialised with a genesis
engine block at height `A − 1` whose hash is block `A`'s parent hash and whose timestamp
is block `A`'s header time. Its parent hash is zero, and the engine holds no block below
it (no empty blocks are mined from 0). Genesis deploys the controller at
`0xc54dd4581af2dbf18e4d90840226756e9d2b3cdb` (BRC2.0's address: it is the first contract
of the engine's indexer account).

### 8.2 Blocks

For every block at or above `A`, the indexer passes each operation to the engine in the
order of §6.3, with the block's hash and header time and a transaction index starting at
0 that grows by one per engine transaction (a `transact` may add several). It then
finalises one engine block at the same height, with that count. Blocks with no operation
still finalise.

### 8.3 Gas

Each operation's gas limit is 12,000 × its byte length (§4.2, §6.2): the larger the
inscription or transaction, the more the sender paid Dogecoin fees for it. There is no
gas price: execution costs nothing beyond the Dogecoin fee.

### 8.4 Determinism

Engine inputs are chain data only. Indexers MUST produce identical engine state roots,
receipts and logs. The ledger rows of §5 are part of the DRC-20 digest.

## 9. Reorgs

On a reorg to height `h`, the indexer MUST revert both the ledger and the engine to the
state after block `h`. An indexer MUST keep at least 120 blocks of engine history. The
reference implementation commits the engine right after the ledger and, before each
batch, reverts whichever is ahead to the other's height.

## 10. Receipts and API (informative)

The reference indexer (dogex) serves `/api/drc2/*`: status, tokens held by the module,
per-address balances and activity, receipts by id (`<id>` for inscriptions, `<txid>x0` for
Express), contracts, and a read-only Ethereum JSON-RPC endpoint (`eth_call`, `eth_getLogs`,
`eth_getCode`, …). See `docs/DRC2.md` in dogex.

## 11. Wallet guidance (informative)

* **Deposit**: inscribe a DRC-20 `transfer` to yourself, then send it to the module
  script. Both can be broadcast together (commit, reveal, send) and confirm in one block.
* **Call**: inscribe the `drc20-prog` body to yourself, then send it to the module script,
  or use Express for calldata up to 56 bytes (one transaction).
* **Withdraw**: inscribe the withdraw body to yourself, then send it to the receiver.
* Show the user their DRC2.0 account (§3.1) next to their Dogecoin address.
* Never ask for an Ethereum key for inscription or Express operations.

## 12. Differences from BRC2.0 (informative)

| | BRC2.0 | DRC2.0 |
|---|---|---|
| Chain | Bitcoin, ordinals | Dogecoin, Doginals (wonky envelope) |
| `p` | `brc20-prog`, `brc20-module` | `drc20-prog`, `drc20-module` |
| Module script | `OP_RETURN "BRC20PROG"` | `OP_RETURN "DRC20PROG"` |
| Chain id | `BRC20` | `DRC20` |
| Activation of Prague / RLP hash | later heights | genesis |
| Tickers | BRC-20 (4–5 bytes, 6-byte predeploy) | DRC-20 v1.1 (1–3, 5, 6 bytes ASCII; 4 bytes any UTF-8) |
| Senders | any script | P2PKH, P2SH (§3.2) |
| Big bodies | witness envelope | chained inscriptions (§4.3) |
| One-transaction calls | none | Express (§6) |
| `0xfe` | BIP-322 | Dogecoin signed message (§7.1) |
| `0xfb` | Taproot CSV lock | P2SH CLTV lock (§7.2) |
| `0xff` balance precompile | removed by proposal 002 | never present |
| Reorg window | 10 blocks | 120 blocks |

## 13. Dogecoin Core facts this relies on (informative)

Checked against Dogecoin Core `1.14.7` master (`13ab626ec`, 2026-12-14):

| Fact | Source |
|---|---|
| `OP_RETURN` outputs relay up to 83 script bytes (80 data) | `src/script/standard.h:30` (`MAX_OP_RETURN_RELAY`), `src/policy/policy.cpp:50` |
| One `OP_RETURN` output per standard transaction | `src/policy/policy.cpp:115` |
| `OP_RETURN` outputs are exempt from dust (nonzero value relays) | `src/primitives/transaction.h:169`, `src/policy/policy.cpp:104-111` |
| Hard dust limit 0.001 DOGE, soft 0.01 DOGE | `src/policy/policy.h:70`, `:81` |
| scriptSig at most 1,650 bytes, push-only (bounds a reveal) | `src/policy/policy.cpp:86-90` |
| Script element at most 520 bytes | `src/script/script.h:22` |
| Message magic `"Dogecoin Signed Message:\n"` | `src/validation.cpp:101` |
| CLTV (BIP-65) active from 3,464,751 | `src/chainparams.cpp:86`, `src/validation.cpp:1902` |
| CSV deployment window ended 2017-05-01 without activating | `src/chainparams.cpp:105-106` |
| No SegWit, so no witness envelopes | `src/chainparams.cpp:110` |
| 1 MB blocks, 60 s target | `src/consensus/consensus.h:17`, `src/chainparams.cpp:90` |
| Lock times below 500,000,000 are heights | `src/script/script.h:35` |

## 14. Security considerations

* **Ordering.** Miners order transactions within a block and can sandwich AMM trades.
  Contracts SHOULD take a minimum-output argument and a deadline height (DogeSwap does).
* **No mempool state.** Nothing executes before confirmation; UIs MUST show pending
  operations as pending.
* **Gas.** Gas scales with bytes the sender paid for; the engine caps calldata at 1 MiB.
  A chained body is capped at 2 MiB of raw bytes (§4.3).
* **Sender binding.** Inscription senders are bound by the signature that spends the
  inscription; Express senders by the signature that spends input 0. Neither trusts
  anything in the payload.
* **Burned value.** The module script and Express outputs are unspendable; wallets SHOULD
  put 1 koinu (module) or 0 (Express) on them.
* **Custody.** DRC2.0 holds DRC-20 tokens only. DOGE itself cannot enter the EVM without a
  custodian; see [DXD.md](DXD.md).
* **Engine bugs.** A divergence between indexers is a consensus fork of DRC2.0. Indexers
  SHOULD publish their DRC-20 digest per block so divergence is caught fast.

## 15. Companion protocols (informative)

* **[DXD](DXD.md)**: L1 DOGE ↔ DRC-20 pools; together with DogeSwap (DRC-20 ↔ DRC-20 on
  DRC2.0) they price every DRC-20 in DOGE.
* **[Stablecoins](STABLECOINS.md)**: what DRC2.0 can and cannot do for a dollar token.
