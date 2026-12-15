# Drc2Airdrop

An ordinary DRC2.0 contract that lets any holder of a DRC2.0 token pay a whole list of
accounts in one call. It is optional: nothing in the spec depends on it, it adds no
operation, and any other multisend contract works the same way.

| | |
| --- | --- |
| Source | [contracts/Drc2Airdrop.sol](contracts/Drc2Airdrop.sol) (MIT) |
| Artifact | [contracts/out/Drc2Airdrop.json](contracts/out/Drc2Airdrop.json): solc 0.8.28 (Emscripten), optimizer 200 runs, `evmVersion` cancun, the same settings as DogeSwap |
| Deploy body | [contracts/out/Drc2Airdrop.deploy.json](contracts/out/Drc2Airdrop.deploy.json): 1,470 code bytes, zstd, 1,238-byte body (one reveal), gas limit 14,856,000 |

## Contract

```solidity
function airdrop(address token, address[] calldata to, uint256[] calldata amounts) external;
function airdropEqual(address token, address[] calldata to, uint256 amount) external;
event Airdrop(address indexed token, address indexed sender, uint256 count, uint256 total);
```

* Each recipient is paid with `token.transferFrom(msg.sender, to[i], amount)`. Tokens go
  straight from the caller to the recipient; the contract never holds any.
* All or nothing: if any transfer fails (`TransferFailed(index)`), the whole call reverts.
  Empty lists (`EmptyList`), `to` / `amounts` length mismatch (`LengthMismatch`) and a
  token address with no code (`NotAContract`) revert too.
* Tokens that return `true` and tokens that return nothing are both accepted.
* Stateless and ownerless: no storage, no fee, no owner, no upgrade, not payable, no
  `receive` or `fallback`. It can only move tokens out of the account that calls it.

Amounts are ERC-20 units of the DRC2.0 token, 18 decimals: a DRC-20 amount `amt` is
`amt × 10^(18 − dec)` engine units (spec §5.1). An amount that is not a multiple of
`10^(18 − dec)` can be sent but cannot be withdrawn to L1 in full (spec §5.2).

## Deploy

1. Inscribe the `body` of `contracts/out/Drc2Airdrop.deploy.json` and move it onto the
   module script (spec §4.2). It needs no constructor arguments. Rebuild the body with
   `node tools/deploy-body.mjs contracts/out/Drc2Airdrop.json`.
2. Read the new contract address from the deploy receipt.
3. Set `DOGEX_DRC2_AIRDROP=<address>` on dogex. It is then shown as `airdrop` in
   `/api/drc2/status`, where wallets find it.

## Use

1. **Approve** the airdrop contract on the token once: `approve(<airdrop>, amount)` on the
   token's ERC-20 address. This fits in one Express `OP_RETURN` (spec §6). The contract
   only ever pulls from `msg.sender`, inside a call that sender signs.
2. **Call** `airdropEqual` (one amount for everyone) or `airdrop` (one amount each) with an
   inscription (spec §4). Recipients are DRC2.0 accounts: `keccak256(scriptPubKey)[12..]`
   of their Dogecoin address (spec §3.1).

The approval must be in the engine before the call runs (spec §6.3 orders operations by
transaction), so wallets wait for it to confirm. Calldata is 32 bytes per recipient for
`airdropEqual` and 64 for `airdrop`, before encoding; with nada encoding a call body is
about 30 to 45 bytes per recipient. The gas limit (12,000 × body bytes, spec §8.3) is
several times what each `transferFrom` uses, so gas does not limit list length; the
inscription size does. doginals.lol sends at most 500 recipients per call.
