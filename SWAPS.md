# Cross-chain swaps with Htlc

**Status: draft.** Contract compiled, not deployed. No indexer rule changes: on DRC2.0, `Htlc` is
an ordinary contract like DogeSwap and Drc2Airdrop.

Two people swap assets on two chains with no custodian. Each locks their side under the same
`hashlock = sha256(secret)`. Whoever made the secret claims the other side, which publishes the
secret, which lets the other person claim theirs. If either stops, both sides refund after their
deadlines. No contract on either chain verifies the other chain: only the 32-byte secret crosses.

The first profile is **DOGE on Dogecoin ⇄ an ERC-20 on Base** (USDC). The same contract runs on
DRC2.0, so DRC2.0 tokens swap the same way (claim and refund fit Express: 36 bytes of calldata).

## 1. The secret

* `secret`: exactly 32 random bytes. `hashlock = SHA-256(secret)`.
* Both legs MUST refuse any other length. The EVM side takes a `bytes32`; the Dogecoin script checks
  `OP_SIZE 32`. Without that check, a 33-byte secret could claim on Dogecoin while the other side
  could never claim on the EVM.

## 2. The Dogecoin leg (P2SH)

```
OP_IF
  OP_SIZE 32 OP_EQUALVERIFY OP_SHA256 <hashlock> OP_EQUALVERIFY OP_DUP OP_HASH160 <claimer pkh>
OP_ELSE
  <locktime> OP_CHECKLOCKTIMEVERIFY OP_DROP OP_DUP OP_HASH160 <refunder pkh>
OP_ENDIF
OP_EQUALVERIFY OP_CHECKSIG
```

* Claim: `<sig> <pubkey> <secret> OP_TRUE <redeem>`. Refund: `<sig> <pubkey> OP_FALSE <redeem>`,
  `nLockTime = locktime`, input sequence `0xfffffffe`.
* `locktime` is a block height. Claimer and refunder are P2PKH addresses (pkh form: the script
  needs only addresses, not public keys).
* Funding is a plain payment to the P2SH address. Anything output-bound (a Doginal, Ðunes, Dunes,
  Ðalkanes) can sit there too if the claim and refund transactions route it; DRC-20 and Treats
  cannot (their balances are not output-bound).

## 3. The EVM leg ([contracts/Htlc.sol](contracts/Htlc.sol))

```
lock(token, recipient, amount, hashlock, deadline)   // pulls an approved ERC-20
claim(bytes32 secret)                                 // pays the fixed recipient before the deadline
refund(bytes32 hashlock)                              // returns it to the sender from the deadline on
locks(bytes32) → (token, sender, recipient, amount, deadline, state)
event Claimed(bytes32 indexed hashlock, address indexed recipient, bytes32 preimage)
```

* One bytecode for every chain. On DRC2.0 deadlines are Dogecoin block heights; elsewhere, unix
  time (`heightClock`, chosen by chain id at deployment).
* A hashlock is usable once, ever. Fee-on-transfer tokens are refused. No owner, no fee.
* Artifact: [contracts/out/Htlc.json](contracts/out/Htlc.json) (solc 0.8.28, optimizer 200, cancun).
  DRC2.0 deploy body: [contracts/out/Htlc.deploy.json](contracts/out/Htlc.deploy.json).

## 4. Roles and deadlines

The **initiator** makes the secret and locks first, with the **long** deadline. The **responder**
locks second with the **short** one.

| | Initiator lock | Responder lock |
| --- | --- | --- |
| Deadline | ≈ 24 h (1,440 Dogecoin blocks, or now + 24 h on Base) | ≈ 12 h (720 blocks, or now + 12 h) |
| Before locking, check | | the initiator's lock is confirmed (Dogecoin: 6+ blocks), matches the ticket, and has ≥ 20 h left |
| Claims | the responder's lock, revealing the secret, at least 2 h before its deadline | the initiator's lock, with the revealed secret, before the long deadline |

The 12-hour gap is the responder's safety margin: time to see the secret and claim. Dogecoin block
times vary, so wallets SHOULD convert heights to time conservatively and warn near every deadline.

**Free option.** The initiator can wait and walk away if the price moves, leaving the responder's
funds locked until the short deadline. Keep deadlines short, and makers may price that in.

## 5. The ticket (a shareable link)

A swap is agreed off-chain by sharing one link. The terms ride in the URL fragment (never sent to a
server) as base64url JSON:

```json
{
  "v": 1,
  "kind": "doge-evm",
  "gives": "doge",
  "h": "<hashlock hex>",
  "initiator": { "doge": "D…", "evm": "0x…" },
  "responder": { "doge": "D…", "evm": "0x…" },
  "doge": { "koinu": "100000000000", "locktime": 6501440 },
  "evm": { "chainId": 8453, "htlc": "0x…", "token": "0x8335…2913", "amount": "10000000", "deadline": 1766000000 }
}
```

* `gives`: what the initiator gives, `doge` or `evm`.
  * Initiator gives DOGE: the Dogecoin leg pays `responder.doge`, refunds to `initiator.doge`; the EVM
    leg is the responder's lock for `initiator.evm`.
  * Initiator gives the token: the EVM leg is the initiator's lock for `responder.evm`; the Dogecoin
    leg pays `initiator.doge` and refunds to `responder.doge`.
* `doge.locktime` and `evm.deadline` are the two deadlines of §4, whichever leg is long or short.
* The secret is never in the ticket. The initiator's wallet keeps it (and SHOULD offer a backup).
* Both sides recompute the P2SH address and read the EVM lock from the chain. The ticket is a
  proposal, never proof.
