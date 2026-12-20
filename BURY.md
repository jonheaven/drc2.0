# Bury your DOGE: BorkinYard

**Lock your own DOGE to your own key. Every block, BORKIN is shared by all buried DOGE.**

BorkinYard is a DRC2.0 contract ([contracts/BorkinYard.sol](contracts/BorkinYard.sol), MIT). It
is the first thing on Dogecoin that rewards native L1 DOGE without anyone holding it: no
custodian, no bridge, no wrapped DOGE. The contract never touches the coins. It only reads the
Dogecoin transaction that carried the call and checks that the coins are really locked.

| | |
| --- | --- |
| Status | Accepted (ADR-020). Not deployed yet; must deploy before the start block. |
| Reward | 10,000 BORKIN per block, flat forever (Dogecoin issues 10,000 DOGE per block the same way) |
| Start | rewards begin after block 6,520,320 (a day boundary). Burials before it wait and start together. |
| Lock length | 1 day to about 1 year; unlock heights are multiples of 1,440 blocks |
| Smallest burial | 1 DOGE |
| Share | in proportion to DOGE buried, nothing else |
| Owner, admin, fee, premine, team allocation | none |
| BORKIN | an ERC-20 inside DRC2.0 (18 decimals), minted only by `dig`; trades on DogeSwap |

## The rule in one paragraph

Send one Dogecoin transaction that pays at least 1 DOGE to the time-lock of your own address
(a standard script: nobody, you included, can spend it before block *H*) and carries an Express
call to BorkinYard naming that output and *H*. From the next block (or from the start block),
until block *H*, every block's 10,000 BORKIN is split across all buried DOGE by amount. Call
`dig` any time to mint what you have earned. After block *H* you spend your coins as usual.

## Why a lock and not a balance

A balance snapshot can be gamed: move the same coins between addresses and count them twice. A
time-locked output cannot move until its height, so one DOGE is one DOGE for the whole lock. That
is also why the share is linear: splitting coins over many addresses gains nothing, and paying
more per small holder (a square root, say) would reward exactly that splitting.

## The transaction

| | Script | Value |
| --- | --- | --- |
| input 0 | a P2PKH coin of the burier (DRC2.0 sender, spec §6.2) | any |
| inputs 1+ | more of the burier's coins | any |
| output *v* | P2SH of `<H> OP_CHECKLOCKTIMEVERIFY OP_DROP OP_DUP OP_HASH160 <burier's pkh> OP_EQUALVERIFY OP_CHECKSIG` (precompile `0xfb`, spec §7.2) | ≥ 1 DOGE |
| one output | `OP_RETURN` Express: `d4 01 01 <BorkinYard> 00 01 <v> <H>`, `v` and `H` in LEB128 ([PACKED.md](PACKED.md); 30 bytes for today's heights) | 0 |
| optional | change to the burier | ≥ 0.01 DOGE, or left to the fee |

Wallets put the lock on output 0 and the Express call on output 1.

**Fee math (Gas Rule).** `fee = ceil(bytes × 0.01 Ð/kB) + 0.01 Ð × (spendable outputs < 0.01 Ð)`.
The lock is at least 1 DOGE and the `OP_RETURN` is unspendable, so neither adds a dust charge;
change below 0.01 DOGE is not made (it goes to the fee). One input, lock, Express and change is
about 265 bytes, so the fee is about 0.0027 DOGE at the floor rate; wallets use the live rate.
Smallest outputs a burial makes: the 1 DOGE lock and the 0-value `OP_RETURN`.

## What the contract checks

1. `H` is a multiple of 1,440, at least 1,440 blocks after the current block, at most
   366 × 1,440 after it, and after the start block.
2. The carrying transaction (precompile `0xfa` gives its txid, `0xfd` its inputs and outputs):
   input 0's script hashes to the caller (spec §3.1), so the lock is the caller's own.
3. Output *v* is exactly the lock script `0xfb` builds for input 0's script and `H`.
4. Output *v* holds at least 1 DOGE, and this `(txid, v)` has not been counted before.

Then it records the burial. Rewards up to the current block go to burials that already existed;
the new one earns from the next block.

## Rewards

The contract keeps one number, the reward per buried koinu so far. Each block adds
`10,000 BORKIN ÷ DOGE buried`. A burial earns `its DOGE × (that number now − that number when
it last dug)`, and stops at its unlock height. Burials leave the total at day boundaries (that
is why heights are multiples of 1,440), so catching up costs one step per day, not per block.
With nothing buried, that block's BORKIN is never minted.

If nobody touches the yard for months, `dig` may need more gas than one call has; anyone can
send `advance(n)` (Express `03 <n>`) to catch up `n` days at a time.

## Express calls

Packed calls ([PACKED.md](PACKED.md), layout [packed/BorkinYard.json](packed/BorkinYard.json)):
numbers are LEB128, amounts are decimal.

| Op | Bytes | Meaning |
| --- | --- | --- |
| `01 <vout:uint8> <unlockHeight:uint32>` | up to 8 (6 today) | bury output `vout` of this transaction until `unlockHeight` |
| `02` | 1 | dig: mint everything earned to the caller |
| `03 <maxBoundaries:uint16>` | up to 4 | catch the reward index up, at most that many days |
| `e0 <to:address> <value:amount>` | up to 40 | send BORKIN (shared token op) |
| `e1 <spender:address> <value:amount>` | up to 40 | approve a spender, e.g. DogeSwap (shared token op) |

Each address may have 64 unfinished burials at once (keeps `dig` cheap); `dig` forgets ended ones.

Vectors: [vectors/borkin_yard.json](vectors/borkin_yard.json) (packed calls and a full reward
walk-through computed independently of the contract) and `vectors/packed_borkinyard.json` (every
op, valid and invalid, generated from the layout).

## Unlocking

After block `H`, spend the lock with `nLockTime = H` (or higher), input sequence below
`0xffffffff`, and the script sig `<signature> <pubkey> <redeem script>`. The redeem script is
rebuilt from your address and `H` alone, so no backup beyond your key and `H` is needed; `H` is in
your burial (`burialsOf`) and in the `Buried` event. Wow's ÐLocker unlock handles height locks.

## Risks, said plainly

* **Locked means locked.** You cannot sell buried DOGE in a pump or a crash before `H`.
* **BORKIN is a meme with a job, not an investment.** It can be worth nothing.
* **Early and large buriers get large shares**, like early mining. The start block is published
  in advance so everyone can be there at the start.
* **A contract bug cannot lose DOGE**: the coins sit in your own time-lock. It could only break
  BORKIN accounting.
* **BORKIN stays inside DRC2.0.** It is not a DRC-20 deposit, so it cannot be withdrawn to L1 as a
  DRC-20; it trades and moves inside DRC2.0.
* Miners order transactions in a block; burying has nothing to front-run.
