# Stablecoins on DRC2.0

The question: can Dogecoin have a dollar token the way Bitcoin's BRC2.0 has `USDT`-style
6-byte tickers, with "supply created on that side, bridged off"?

## What DRC2.0 gives an issuer

* **A ticker.** A 6-byte DRC-20 v1.1 tick (for example `USDDOG`), deployed by the issuer.
* **Programmable supply.** An issuer contract on DRC2.0 can mint and burn its own ERC-20
  (not a DRC-20 wrapper) under rules it publishes: an allow-list of minters, a pause, a
  cap, proof-of-reserve events.
* **A way back to L1.** DRC-20 tokens deposited into DRC2.0 can be withdrawn to any
  address. A token minted natively in a contract stays in DRC2.0 unless the issuer also
  runs a DRC-20 supply on L1 and swaps between the two.

## What it cannot give

A peg. A dollar token is a claim on dollars held by someone. No indexer rule can hold
dollars, audit a bank, or honour a redemption. A "stablecoin" with no issuer behind it is a
token whose price is whatever the market pays, and calling it stable misleads holders.

DRC-20 v1.1 also has no self-mint: a tick's supply is fixed at deploy and minted by anyone
up to the limit. A dollar token needs issuer-controlled supply, so it lives in a DRC2.0
contract, not in a plain DRC-20 deploy.

## The design we would support

1. A regulated issuer deploys `IssuerToken` (ERC-20) on DRC2.0 with mint and burn limited
   to its own DRC2.0 account, which is the EVM address of a Dogecoin script it controls
   (a P2SH multisig, so no single key can mint).
2. The issuer publishes reserves off chain and emits an on-chain attestation event per
   period.
3. Users redeem by sending tokens to the issuer's redeem function; the issuer pays dollars
   off chain.
4. doginals.lol lists it with the issuer's name and reserve link, and never as "stable"
   without them.

Until an issuer exists, doginals.lol does not list any token as a stablecoin.
