# Dog Fart ($DFART): a bonding curve nobody can snipe or sandwich

**A meme coin on DRC2.0, priced in BORKIN. Everyone in a block pays the same price. No team, no
fee, and the liquidity is locked by code.**

DogFart is a DRC2.0 contract ([contracts/DogFart.sol](contracts/DogFart.sol), MIT). It is the
DFART token and the curve it is sold on, in one contract. It is the first launch on Dogecoin
where the money is held by nobody: BORKIN lives inside DRC2.0, so the curve's reserve is code,
not a vault key.

| | |
| --- | --- |
| Status | Accepted (dogespecs ADR-024). Not deployed yet; must deploy before the opening block. |
| Paid in | BORKIN ([BURY.md](BURY.md)): bury DOGE to earn it, or buy it on DogeSwap |
| Opening | block **6,530,400** (BorkinYard's start + 7 days). Orders sent before it all clear together in it. |
| Supply | at most **1,000,000,000 DFART** (18 decimals): up to 800M sold on the curve, 200M into the pool at graduation |
| Curve | `x · y = X0 · Y0`, from `X0 = 4,800,000` BORKIN (virtual) and `Y0 = 3,200,000,000 / 3` DFART (virtual) |
| Price | 0.0045 BORKIN per DFART at the start, 0.072 at graduation (16×) |
| Per block | the price moves at most **5%**; every order in the block gets the same price |
| Graduation | at **14,400,000 BORKIN** raised (one day of the yard): all of it plus 200M new DFART go into a DFART/BORKIN DogeSwap pool at the curve's last price, and the pool shares stay in DogFart forever |
| Fee | **none** on the curve. After graduation DogeSwap's 0.30% stays in the locked pool. |
| Owner, admin, pause, upgrade, premine, team allocation, airdrop | none |
| DFART | an ERC-20 inside DRC2.0, like BORKIN. It is not a DRC-20 deposit, so it cannot be withdrawn to L1. |

## The rule in one paragraph

DFART is sold on a constant-product curve priced in BORKIN. Each block's orders form one batch.
When the block has passed, the batch clears at one price, `p = (x + B) / (y + D)` BORKIN per DFART,
where `B` is the BORKIN of every buy in it and `D` the DFART of every sell. If that would move the
spot price `x / y` by more than 5%, the bigger side fills by the fraction that lands exactly on 5%,
and everyone on that side gets the same fraction and the rest back. When 14,400,000 BORKIN is in,
the contract puts all of it and 200M new DFART into a DogeSwap pool at the same price and keeps
the pool shares forever.

## Why it is built this way

| Problem on other launchpads | What DogFart does |
| --- | --- |
| Snipers and bundlers buy the first block | Every order sent before block 6,530,400 clears in one opening batch at one price. Nobody is first. |
| Sandwiches: a bot pays a higher fee to buy just before you and sells just after | Everyone in a block gets the same price, so buying "just before you" gets nothing. A block can move the price at most 5%, which caps what anyone gains by joining your block and selling in the next. |
| A trade waits in the mempool and fills later at a bad price | Every buy and sell carries a floor and a deadline height (PACKED.md §4). The floor is checked against the worst price the block can reach, so it always holds. |
| Team and insider bags | DFART is minted only for buyers and, once, into the pool. No owner. The only constructor arguments are the BorkinYard and DogeSwap addresses and the logo id, which sit at the end of the deploy inscription: anyone can rebuild the bytecode, append them and compare. |
| Liquidity pulled ("rug") | The pool shares are held by DogFart, which has no code that can remove or move them. |
| Someone opens the DEX pool early at a silly price and spoils graduation | Before graduation, DFART cannot be sent to DogeSwap, so the DFART/BORKIN pool cannot exist until DogFart seeds it. |
| Platform fee on every trade | None. |
| Airdrop farming with fake accounts | There is no airdrop and no points, so there is nothing to farm. |
| A curve paid in DOGE needs someone to hold the DOGE | DOGE cannot sit in a contract without a custodian (spec §14). BORKIN is native to DRC2.0, so the reserve is held by code. |

## Numbers

The curve is fixed by three constants and the 80/20 split. With `a = X0 / X_END = 1/4`:

* DFART sold on the curve: `Y0 · (1 − a) = 800,000,000`.
* DFART into the pool: `GRADUATION_RAISE · y_end / x_end = 200,000,000`, the same price as the curve's last trade, so
  there is no gap to arbitrage at graduation.
* Price rise from start to graduation: `(1/a)² = 16×`.

| BORKIN raised | DFART sold | Spot (BORKIN per DFART) |
| --- | --- | --- |
| 0 | 0 | 0.0045 |
| 1,440,000 | 246,153,846 | 0.007605 |
| 3,600,000 | 457,142,857 | 0.01378 |
| 7,200,000 | 640,000,000 | 0.028125 |
| 14,400,000 | 800,000,000 | 0.072 |

Average price on the curve: 0.018 BORKIN per DFART. Value of all 1B DFART at graduation: 72,000,000 BORKIN.

**Pace.** A 5% spot move per block is a `√1.05` move in `x`, so a block can take at most about
2.47% more BORKIN than the curve holds. At the start that is about 118,500 BORKIN (about 25.7M
DFART) per block, and graduation needs at least 57 blocks (about an hour). The worst price a buy
fills at is about 2.47% above the spot at the start of its block.

## Clearing, exactly

State: `x` (BORKIN, virtual part included) and `y` (DFART). For a batch with `B` BORKIN of buys and
`D` DFART of sells:

1. `up = min(⌊√(x² · 105 / 100)⌋, X_END)` and `lo = max(⌈√(⌈x² · 100 / 105⌉)⌉, X0)`.
2. Fill amounts start at `fillB = B`, `fillD = D`.
   * If `(x + B) · y > up · (y + D)`: buys fill `fillB = ⌊up · (y + D) / y⌋ − x`.
   * Else if `(x + B) · y < lo · (y + D)`: sells fill `fillD = ⌊(x + B) · y / lo⌋ − y`.
3. Price: `num = x + fillB`, `den = y + fillD`, `p = num / den`.
4. Buyers get `⌊fillB · den / num⌋` DFART in all; sellers get `⌊fillD · num / den⌋` BORKIN in all.
5. `x' = num − ⌊fillD · num / den⌋`, `y' = den − ⌊fillB · den / num⌋`. Rounding always favours the
   curve, so `x · y` never shrinks and the real reserve `x − X0` never goes negative.
6. The curve graduates when the buys were limited by `X_END`, or when `x' ≥ X_END`.

Each order gets its share, rounded down: a buy of `b` gets `⌊⌊b · fillB / B⌋ · den / num⌋` DFART
and `⌊b · (B − fillB) / B⌋` BORKIN back; a sell of `d` gets `⌊⌊d · fillD / D⌋ · num / den⌋` BORKIN
and `⌊d · (D − fillD) / D⌋` DFART back. Shares never add up to more than the batch paid out; the
few units of rounding dust stay in the contract and belong to nobody.

The first call in any later block clears the waiting batch (anyone can also call `poke()`).
Your DFART shows in `balanceOf` from the next block. The BORKIN you are owed is paid on your next
action, or by `collect`.

Vectors: [vectors/dog_fart.json](vectors/dog_fart.json), computed by
[reference/dogfart.mjs](reference/dogfart.mjs) separately from the contract (`node
reference/dogfart.mjs` checks them), and `vectors/packed_dogfart.json` (every op, valid and
invalid, generated from the layout).

## Graduation

In the block after the batch that reaches 14,400,000 BORKIN:

1. Buying and selling on the curve end (`graduated()` is true; late orders do nothing and pull nothing).
2. DogFart mints `⌊(x − X0) · y / x⌋` DFART (200M, never more than `MAX_SUPPLY − (Y0 − y)`) and calls
   DogeSwap `addLiquidity(DFART, BORKIN, …)` with all of it and all `x − X0` BORKIN. The pool is new,
   so these amounts set its price: exactly the curve's last price.
3. The pool shares stay with DogFart. It has no function that calls `removeLiquidity` or
   `transferShares`, so nobody can ever take the liquidity out. The 0.30% DogeSwap fee on every
   later trade stays in that pool.
4. If the DogeSwap call ever failed, `SeedFailed` is logged and anyone can retry with `seedPool()`.
   The amounts are fixed at graduation (`seedBorkin`, `seedDfart`).

The DFART the curve never sold is never minted.

## Express calls

Packed calls ([PACKED.md](PACKED.md), layout [packed/DogFart.json](packed/DogFart.json)):

| Op | Bytes | Meaning |
| --- | --- | --- |
| `01 <borkinIn:amount> <minOut:floor> <deadline:uint32>` | up to 29 (8 for a round amount) | buy in this block's batch (the opening batch before 6,530,400) |
| `02 <dfartIn:amount> <minOut:floor> <deadline:uint32>` | up to 29 | sell back to the curve in this block's batch |
| `03` | 1 | cancel your order while its batch is still open |
| `04` | 1 | collect: settle your cleared order |
| `e0 <to:address> <value:amount>` | up to 40 | send DFART (shared token op) |
| `e1 <spender:address> <value:amount>` | up to 40 | approve a spender (shared token op) |

`minOut` is for the whole amount; on a partial fill you get at least that rate for the part that filled.
A buy's floor must be at most `borkinIn · y / up`; a sell's at most `dfartIn · lo / y` (step 1 above),
or the order is refused. Wallets start from those floors (wowweb `dogFartBuyFloor`, `dogFartSellFloor`)
and may loosen them by a room the trader picks, so an order that lands a block or two late is not refused
(doginals.lol offers none / 5% / 10%, default 5%; pre-orders before the opening use the exact floor, since
the price can't move before it).

Each address has one order at a time. A second order in the same block adds to the first (same side only).

## The transactions

A buy or sell is one Dogecoin transaction: input 0 is a coin of the trader's P2PKH or P2SH address
(the DRC2.0 sender, spec §6.2), output 0 is the `OP_RETURN` Express call (0 DOGE), and output 1 is
change (made only when it is at least 0.01 DOGE, otherwise added to the fee).

**Your first buy** also needs BORKIN's approval: an Express `e1` call on BorkinYard naming DogFart.
Wallets send it as a pair: tx 1 approves, tx 2 buys and spends tx 1's change, so both are mined in
the same block, in order (wowweb `buildDogFartBuyPlan`).

**Fee math (Gas Rule).** `fee = ceil(bytes × 0.01 Ð/kB) + 0.01 Ð × (spendable outputs < 0.01 Ð)`.
`OP_RETURN` is unspendable and change below 0.01 DOGE is never made, so there is no dust add-on:
a one-input call is about 230 to 270 bytes, about 0.0027 DOGE at the floor rate. The approve + buy
pair is checked as one plan (`assertGasPlan([approve, buy])`) before either is broadcast. The
smallest outputs these transactions make are the 0-value `OP_RETURN` and change of at least 0.01
DOGE. The regtest bench sends that pair as a chain and requires both to relay and be mined
([bench/](bench/README.md)).

## Deploying (owner)

The launch wizard on doginals.lol `/drc2/studio` walks through these steps, checks each against
the chain and has the button for each one.

1. BorkinYard and DogeSwap are deployed first.
2. Inscribe the logo: `brand/dfart/logo-64.png`, the 64×64 pixel version (942 bytes, one small
   inscription; `tools/pixel-logo.mjs` makes it from `logo.png`, same bytes every time).
3. `node tools/compile.mjs contracts/DogFart.sol`. The bytecode has no addresses in it, so it is
   compiled once and anyone gets the same bytes.
4. Deploy with three constructor arguments, ABI-encoded after the bytecode:
   `(address borkin, address dogeswap, string logo)`. The wizard builds this body in the browser;
   by hand it is `node tools/deploy-body.mjs contracts/out/DogFart.json <argsHex>`. The constructor
   refuses unless BORKIN answers `symbol() = "BORKIN"`, `START_HEIGHT() = 6,520,320` and
   `REWARD_PER_BLOCK() = 10,000`, DogeSwap answers `VERSION() = 1`, the logo is an inscription id
   (`<64 hex>i<n>`), and the block is before 6,530,400. These checks stop a typo, not a fake yard:
   the real DogFart is the address the indexer and the site publish.
5. Read back `BORKIN()`, `DOGESWAP()`, `LOGO()`, `OPEN_HEIGHT()` and `PACKED_CALLS()`, then set
   `DOGEX_DRC2_DOGFART=0x…` (from the deploy receipt). The site opens `/drc2/dfart` only when it is
   set and the contract answers `PACKED_CALLS() = 1`.
6. Opening day: any order clears the batch before it. If a batch closes and nobody orders after it,
   anyone may call `poke()`; if the pool seed fails at graduation, anyone may call `seedPool()`.
7. If BorkinYard's start moves, move `OPEN_HEIGHT` with it (start + 10,080), before compiling.

## Risks, said plainly

* **It is a meme coin.** DFART has no claim on anything and can be worth nothing.
* **You need BORKIN first.** That means burying DOGE (locked until the height you choose) or buying
  BORKIN on DogeSwap.
* **Fills land one block later**, and a busy block may fill only part of your order. The rest comes back.
* **DFART stays inside DRC2.0.** It moves and trades there, not on L1 marketplaces.
* **Verifying it yourself means running the indexer.** Dogecoin miners don't check DRC2.0; every
  DRC2.0 indexer computes the same state from the chain (spec §8.4).
* **A contract bug** could break DFART accounting or lock the BORKIN in it. It cannot touch anyone's DOGE.
