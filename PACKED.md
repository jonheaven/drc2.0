# DRC2.0 packed calls

Status: Launch Draft

A **packed call** is calldata built to fit one Express `OP_RETURN` (spec §6: at most 56 bytes of
calldata). It goes to the contract's `fallback`, which decodes it and runs the matching function.
The goal: every action a user takes on a DRC2.0 contract is **one Dogecoin transaction**, with no
inscription, at the gas-rule floor fee.

Packed calls change nothing in the protocol. To the engine they are ordinary calldata; only the
contract and the wallet need to agree on them. This document is that agreement, so that any wallet,
explorer or second implementation encodes and decodes them the same way.

## 1. Shape

```
op (1 byte) ‖ field ‖ field ‖ …
```

* `op` names the action. It is chosen per contract, `0x01` to `0xff` (`0x00` is reserved).
* Fields follow in the order the contract's layout lists them, with no padding and no lengths.
* The call MUST end exactly after its last field. Missing or extra bytes are an error.
* Packed calls are sent with Express encoding byte `0x00` (raw).

A decoder MUST reject (revert with `BadPacked`) any call that breaks a rule in this document. Every
value has exactly **one** valid encoding.

## 2. Field types

| Type | Encoding | Size |
| --- | --- | --- |
| `uint8`, `uint16`, `uint32`, `uint64` | unsigned LEB128, minimal, value below 2^N | 1 to ⌈N/7⌉ bytes |
| `bool` | one byte, `0x00` or `0x01` | 1 |
| `amount` | decimal number (§3), value below 2^128 | 1 to 19 |
| `floor` | decimal number (§3) with at most 6 significant digits | 1 to 4 |
| `address` | 20 bytes | 20 |
| `bytes32` | 32 bytes | 32 |

**LEB128** stores 7 bits per byte, low bits first; the top bit of each byte says another byte
follows. *Minimal* means the last byte is not `0x00` unless the value is 0 and that byte is the
only one. Examples: `0` → `00`, `127` → `7f`, `128` → `80 01`, `6,510,000` → `b0 ab 8d 03`.

## 3. Decimal numbers (`amount`, `floor`)

Token amounts are 18-decimal integers that people type as round numbers (`1,000 BORKIN` is
`1 × 10^21`). A decimal number stores a mantissa `m` and a power of ten `e`:

```
x = m × 32 + e        (e = 0 … 31)       value = m × 10^e
x is written as unsigned LEB128, below 2^133
```

Canonical form, so each value has one encoding:

* `m = 0` requires `e = 0`.
* Otherwise `m` is not a multiple of 10, unless `e = 31`.
* `value` is below 2^128.
* For `floor`, `m` is at most 999,999.

Examples: `1 × 10^18` → `x = 50` → `32` (1 byte). `0.99 × 10^18` = `99 × 10^16` → `x = 3,184` →
`f0 18`. An unround amount such as `987,654,321,987,654,321` takes 10 bytes.

**Floors.** A `floor` is a minimum the caller will accept (minimum out, minimum returned). Encoders
round a floor **down** to 6 significant digits, which loosens it by less than 0.001% and never
tightens it. That keeps every floor at 4 bytes or less. A floor is below 10^37 (six digits times
10^31), which is 10^19 whole tokens at 18 decimals.

## 4. Guards

An op marked `trade` moves value at a price someone else can move (a swap, adding or removing
liquidity). A trade op MUST carry:

* a `deadline` field (`uint32`, a Dogecoin block height), which MUST NOT be 0, and
* either `floor` fields, none of which may be 0, or a `slippage` field (`uint16`, basis points),
  which MUST be below 10,000.

Decoders revert with `Unguarded` otherwise. Express calls wait in the mempool where anyone can see
them, so a trade without a floor and an expiry could be sandwiched; the packed form never allows
one. The plain ABI functions are still there for callers who want something else.

## 5. Size

For every op, the **largest possible** encoding (each field at its maximum size) MUST be at most
56 bytes. The generator (`tools/packed/gen.mjs`) proves this from the layout and refuses to build
otherwise, so every valid argument of every op fits one Express call.

## 6. No clash with ABI calls

The EVM runs `fallback` only when the first 4 bytes of calldata match no function selector. A
packed call must never be mistaken for one, so **no op byte may equal the first byte of any of the
contract's function selectors** (public variables included). `tools/compile.mjs` checks this
against the compiled contract and fails the build on a clash.

**Marker.** Every packed-aware contract has `uint256 public constant PACKED_CALLS = 1` (the format
version). A wallet MUST read `PACKED_CALLS()` at an address before sending it packed calls: a
contract without it may read the bytes some other way.

Shared token ops: contracts that are ERC-20 tokens SHOULD use `0xe0` for `transfer(to: address,
value: amount)` and `0xe1` for `approve(spender: address, value: amount)`, so wallets can move any
packed-aware token the same way.

## 7. Layouts and generated code

Each contract's packed calls are described once, in `packed/<Contract>.json`. From it,
`node tools/packed/gen.mjs` writes:

* `contracts/generated/<Contract>Packed.sol`: the `fallback` dispatcher, one decoder per op and one
  hook per op that the contract implements;
* `vectors/packed_<contract>.json`: valid and invalid calls for every op;
* `packed/LAYOUTS.md`: the human-readable table;
* the wallet's copy of the layouts (`wow/packages/wowweb/src/lib/drc2PackedLayouts.ts`), when the
  `wow` repo sits beside this one.

`node tools/packed/gen.mjs --check` fails if any generated file is out of date. The shared decoder
is `contracts/PackedCalls.sol`; the reference encoder and decoder is `tools/packed/codec.mjs`.

## 8. Contracts

| Contract | Layout | Ops |
| --- | --- | --- |
| DogeSwap | [packed/DogeSwap.json](packed/DogeSwap.json) | swap, swap2, remove, add, create, transferShares |
| BorkinYard | [packed/BorkinYard.json](packed/BorkinYard.json) | bury, dig, advance, transfer, approve |
| DogFart | [packed/DogFart.json](packed/DogFart.json) | buy, sell, cancel, collect, transfer, approve |

Sizes and examples for each op: [packed/LAYOUTS.md](packed/LAYOUTS.md).

## 9. Proof

[bench/](bench/README.md) measures every op on a local regtest network: real transactions at the
gas-rule floor, relayed between two nodes and mined, against the same calls sent as inscriptions,
plus the boundary cases where the fee and size rules must hold.
