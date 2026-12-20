# $DFART launch kit

Drafts only: nothing here has been posted. Rules: [DFART.md](../DFART.md). Art: [brand/dfart/](../brand/dfart/)
(`banner.webp` for the thread and link cards, `logo.png` for the avatar and the on-chain logo).

House rules for every post: no price talk ("moon", "100x", "early = rich"), no "investment", no promises. Say what
the code does and how to check it. Never tag or quote a real person as if they endorse it. Every number below comes
from the contract; if a number changes before deploy, change it here too.

Links point at github.com/jonheaven/drc2.0, where the spec is public today. If it moves to the opendogedev org
before launch, update them.

Fill in before posting: `<DOGFART>` (contract address from the deploy receipt), `<LOGO_ID>` (the logo's
inscription id), `<DEPLOY_ID>` (deploy inscription id).

## Facts to use (and only these)

* DRC2.0 = smart contracts on Dogecoin. $DFART is a meme coin sold on a bonding curve in one contract, `DogFart`.
* Priced in BORKIN, the token you earn by burying DOGE. The curve's money is held by code, not by a person.
* Everyone in a block pays the same price. A block can move the price at most 5%.
* Every order sent before block 6,530,400 clears together in that block. No first-block snipers.
* 1,000,000,000 max supply: 800M on the curve, 200M into the pool at graduation. 0 to the team. No presale. No airdrop.
* Graduates at 14,400,000 BORKIN (one day of the yard) into a DFART/BORKIN DogeSwap pool. The contract keeps the
  pool shares forever and has no code to take them out.
* 0% fee on the curve. After graduation, DogeSwap's 0.30% stays in the locked pool.
* One Dogecoin transaction per buy, about 0.003 Ð in network fees. A buy is 8 bytes of call data.
* Before graduation DFART can't be sent to DogeSwap, so nobody can open the pool early at a fake price.

## Launch thread (8 posts)

**1/** (attach banner.webp)
> DRC2.0 is live on Dogecoin. Smart contracts, real ones, on the chain you already hold.
>
> Its first meme: $DFART 💨🐕
>
> A bonding curve nobody can snipe or sandwich. No team bag, no fee, liquidity locked by code.
>
> Opens at block 6,530,400. 🧵

**2/**
> How every launchpad gets you:
> • bots buy the first block
> • someone pays a higher fee to trade right before you and right after you
> • the team dumps its bag
> • the liquidity walks
>
> $DFART's contract makes each of those impossible. Here's how.

**3/**
> One price per block.
>
> Every buy and sell in a Dogecoin block clears together at the same price:
> (BORKIN in + reserve) ÷ (DFART in + reserve)
>
> Jumping ahead of you in a block gets nothing: you both pay the same.

**4/**
> No block can move the price more than 5%.
>
> If a block wants more, everyone in it fills by the same fraction and gets the rest back.
>
> Graduating takes at least 57 blocks (about an hour). No whale can buy the whole curve in one go.

**5/**
> No first-block snipers.
>
> Every order sent before block 6,530,400 clears together in that one block, at one price.
>
> Send yours an hour early or a day early: it's the same.

**6/**
> 1,000,000,000 $DFART:
> • 800M sold on the curve
> • 200M into the pool at graduation
> • 0 to the team, 0 presale, 0 airdrop
>
> At 14.4M BORKIN raised the contract opens a DFART/BORKIN pool on DogeSwap and keeps the pool shares forever. It has no code to pull them.

**7/**
> Why BORKIN and not DOGE? A contract can't hold DOGE without someone holding the key. BORKIN lives inside DRC2.0, so the curve's money is held by code alone.
>
> No BORKIN? Bury DOGE (it never leaves your wallet) and dig it up every block: doginals.lol/drc2/bury

**8/**
> One Dogecoin transaction per buy, ~0.003 Ð. 0% curve fee.
>
> Rules, contract and test vectors are public, CC0/MIT:
> github.com/jonheaven/drc2.0/blob/main/DFART.md
>
> Pre-orders open now: doginals.lol/drc2/dfart
>
> Much fart. Very fair. #DogFart #Dogecoin

## Short announcement (one post)

> $DFART is the first meme on DRC2.0, smart contracts on Dogecoin. 💨
>
> One price per block, max 5% move per block, pre-orders clear together. 0 team, 0 fee, liquidity locked by code. 1B supply, priced in BORKIN.
>
> Opens block 6,530,400 → doginals.lol/drc2/dfart

## "Verify it yourself" post

> Don't trust the dog. Check the fart. 🔍
>
> 1. Rebuild the bytecode: `node tools/compile.mjs contracts/DogFart.sol` in the drc2.0 repo, and compare it to deploy `<DEPLOY_ID>`.
> 2. Read it: no owner, no fee, no withdraw for the pool shares.
> 3. Run the indexer, or ask `eth_call` at `<DOGFART>`: `x()`, `y()`, `progress()`.
> 4. Every batch logs `Cleared` with its price. Recompute it with `reference/dogfart.mjs`.

## Reply bank

| They say | Reply |
| --- | --- |
| "Wen moon?" | No price talk from us. What we can say: the price is set by the curve, everyone in a block pays the same, and the rules can't change. |
| "Is this a rug?" | There's nothing to rug. The pool shares are held by the contract, which has no code to remove them. No owner, no admin key. Read it: github.com/jonheaven/drc2.0/blob/main/contracts/DogFart.sol |
| "Team allocation?" | Zero. DFART is minted only for buyers and once into the pool at graduation. |
| "Why not pay with DOGE?" | A contract can't hold DOGE unless someone holds the key. We didn't want anyone holding your money, so it's priced in BORKIN, which lives inside DRC2.0. |
| "How do I get BORKIN?" | Bury DOGE at doginals.lol/drc2/bury: it stays locked to your own key and earns BORKIN every block. Or buy BORKIN on DogeSwap. |
| "My buy only half filled?" | That block had more buyers than a 5% move allows, so everyone in it filled by the same fraction. The rest of your BORKIN comes back on your next action, or with Collect. |
| "Where are my tokens?" | Fills land the block after you send. Your DFART shows in your balance from then on. |
| "Can I sell?" | Yes, back to the curve, any block before graduation; on DogeSwap after. |
| "Can bots snipe it?" | Everything sent before block 6,530,400 clears in one batch at one price. After that, each block is one price. |
| "Sandwich?" | Everyone in a block pays the same price, so trading just before you gains nothing, and a block moves 5% at most. |
| "Can I withdraw DFART to L1 / doggy.market?" | No. Like BORKIN, DFART lives inside DRC2.0 and trades on DogeSwap. |
| "What's DRC2.0?" | Smart contracts for Dogecoin, ported from Best in Slot's BRC2.0. Calls fit in one Dogecoin transaction. Spec: github.com/jonheaven/drc2.0 |
| "Fees?" | 0% on the curve. You pay the Dogecoin network fee, about 0.003 Ð a transaction. |
| "Is this financial advice?" | No. It's a meme coin with no claim on anything. It can go to zero. |
| "Fartcoin copy?" | Fart memes are universal. What's new is the curve: one price per block, a 5% cap, locked liquidity, on Dogecoin. |

## FAQ (for the site and pinned replies)

**What is $DFART?** A meme coin on DRC2.0, sold on a bonding curve in the `DogFart` contract and priced in BORKIN.

**When does it open?** Block 6,530,400. Orders sent before then wait and all clear in that block at one price.

**How is the price set?** By a constant-product curve: it starts at 0.0045 BORKIN per DFART and reaches 0.072 when
800M are sold (16×). Every order in a block clears at one price, and a block moves the price at most 5%.

**What happens at graduation?** At 14,400,000 BORKIN raised, the contract puts all of it and 200M DFART into a
DFART/BORKIN DogeSwap pool at the same price and keeps the pool shares forever. Buying and selling continue on
DogeSwap.

**Is there a team allocation, presale or fee?** No, none of them.

**What does it cost?** The Dogecoin network fee, about 0.003 Ð per transaction. Your first buy also needs a BORKIN
approval, sent together with it.

**Why do I need BORKIN?** Because a contract can't hold DOGE without a custodian. BORKIN lives inside DRC2.0, so
code alone holds the curve's money.

**When do I get my DFART?** The block after you send. If the block was oversubscribed, part of your BORKIN comes back.

**Can I lose my DOGE?** DogFart never touches DOGE. You can lose the BORKIN you spend; DFART can be worth nothing.

**Can DFART leave DRC2.0?** No, like BORKIN.

**How do I check all this?** The contract, its rules and a reference model are public (link above). Run the
indexer, or read `x()`, `y()`, `progress()` and the `Cleared` logs.

## Launch-day timeline

Heights are the plan; times are rough (1 block ≈ 1 minute).

| When | What | Who |
| --- | --- | --- |
| Before 6,520,320 | BorkinYard and DogeSwap deployed; set `DOGEX_DRC2_BORKIN_YARD` / `DOGEX_DRC2_DOGESWAP` | owner |
| 6,520,320 (about 30 Dec) | BORKIN starts. Post the Bury thread; tease $DFART with the logo only ("something smells… 6,530,400") | owner posts |
| Start + 2 days | Check DOGE buried. If too little for BORKIN to be within reach, move `OPEN_HEIGHT` later (start + n × 1,440) before compiling | owner decides |
| Start + 3–5 days | Follow the launch wizard on `/drc2/studio`: inscribe `logo-64.png`, deploy with the BorkinYard + DogeSwap addresses and `<LOGO_ID>`, check the read-back, set `DOGEX_DRC2_DOGFART`. Small real test: one pre-order + cancel, check `/api/tx/watch` | owner |
| Same day | Post the launch thread (pre-orders open) and the verify-it-yourself post | owner posts |
| OPEN − 60 blocks | "One hour: every order sent before 6,530,400 clears together." | owner posts |
| OPEN (6,530,400, about 6 Jan) | Opening batch clears on the first call after it. Post the opening price and fill fraction from the `Cleared` log. | owner posts |
| During | Share progress milestones (25/50/75% of 14.4M BORKIN) with the progress bar screenshot. Answer with the reply bank. | owner |
| Graduation | Post the pool id and the `Graduated` log: "liquidity locked by code, forever." Point trading to DogeSwap. | owner posts |
| After | Write up the measured numbers (blocks to graduate, fill fractions, fees paid) in the drc2.0 repo; never estimates. | owner |
