// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @notice The ERC-20 function Drc2Airdrop uses. DRC-20 tokens deposited into
/// DRC2.0 are ERC-20s with 18 decimals (the controller's per-ticker wrapper),
/// the same interface DogeSwap uses.
interface IERC20Min {
    function transferFrom(address from, address to, uint256 value) external returns (bool);
}

/// @title Drc2Airdrop
/// @notice Pays a list of DRC2.0 accounts from the caller's own balance in one
/// call. The caller approves this contract on the token, then calls `airdrop`
/// (one amount per recipient) or `airdropEqual` (one amount for everyone).
///
/// Every transfer is `token.transferFrom(msg.sender, to[i], amount)`: tokens go
/// straight from the caller to each recipient and never sit here. If any
/// transfer fails the whole call reverts, so a list is paid in full or not at all.
///
/// Stateless and ownerless: no storage, no fee, no admin, no upgrade, accepts no
/// DOGE or ETH. It can only ever move tokens out of the account that called it.
///
/// Reentrancy: there is no state to corrupt. A token that re-enters during
/// `transferFrom` can only start another airdrop, which again pulls from its own
/// `msg.sender` (the token), never from the original caller, and this contract
/// holds no balance or approval of its own.
contract Drc2Airdrop {
    event Airdrop(address indexed token, address indexed sender, uint256 count, uint256 total);

    error EmptyList();
    error LengthMismatch();
    error NotAContract();
    /// @param index Position in `to` of the recipient whose transfer failed.
    error TransferFailed(uint256 index);

    /// @notice Pays `amounts[i]` of `token` to `to[i]`, from the caller.
    function airdrop(address token, address[] calldata to, uint256[] calldata amounts) external {
        uint256 n = to.length;
        if (n == 0) revert EmptyList();
        if (n != amounts.length) revert LengthMismatch();
        if (token.code.length == 0) revert NotAContract();
        uint256 total;
        for (uint256 i; i < n; ++i) {
            total += amounts[i]; // checked: overflow reverts
            _pull(token, to[i], amounts[i], i);
        }
        emit Airdrop(token, msg.sender, n, total);
    }

    /// @notice Pays `amount` of `token` to every address in `to`, from the caller.
    function airdropEqual(address token, address[] calldata to, uint256 amount) external {
        uint256 n = to.length;
        if (n == 0) revert EmptyList();
        if (token.code.length == 0) revert NotAContract();
        uint256 total = amount * n; // checked: overflow reverts
        for (uint256 i; i < n; ++i) {
            _pull(token, to[i], amount, i);
        }
        emit Airdrop(token, msg.sender, n, total);
    }

    /// @dev Accepts tokens that return `true` and tokens that return nothing
    /// (the code check above rules out a call to an empty account "succeeding").
    function _pull(address token, address to, uint256 amount, uint256 i) private {
        (bool ok, bytes memory ret) = token.call(abi.encodeCall(IERC20Min.transferFrom, (msg.sender, to, amount)));
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed(i);
    }
}
