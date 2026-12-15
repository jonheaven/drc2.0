// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @title Htlc
/// @notice Hash time-locked ERC-20 escrow for cross-chain atomic swaps. One source, one
/// bytecode, deployed on Base (or any EVM chain) and on DRC2.0.
///
/// A swap locks tokens under `hashlock = sha256(secret)` for a recipient. The recipient's
/// side is claimed by revealing the 32-byte secret before the deadline; after it, only the
/// sender can take the tokens back. The same hash on the other chain (a Dogecoin P2SH
/// script, or this contract elsewhere) makes the two legs atomic: claiming one reveals the
/// secret that claims the other. See SWAPS.md.
///
/// Locks are keyed by the hashlock, so `claim(bytes32)` and `refund(bytes32)` are 36 bytes
/// of calldata and fit a DRC2.0 Express call. A hashlock can be used once, ever.
///
/// Clock: on DRC2.0 (chain id "DRC20", or the testnet id) deadlines are Dogecoin block
/// heights (`block.number`); on every other chain they are unix timestamps.
///
/// No owner, no fee, no upgrade, no native coin. Tokens that charge a fee on transfer are
/// refused at lock time, so a lock always holds exactly what it promises.
contract Htlc {
    enum State {
        None,
        Locked,
        Claimed,
        Refunded
    }

    struct Lock {
        address token;
        address sender;
        address recipient;
        uint256 amount;
        uint256 deadline;
        State state;
    }

    /// @notice True on DRC2.0, where deadlines are block heights.
    bool public immutable heightClock;

    mapping(bytes32 => Lock) public locks;

    uint256 private _entered;

    event Locked(
        bytes32 indexed hashlock,
        address indexed token,
        address indexed sender,
        address recipient,
        uint256 amount,
        uint256 deadline
    );
    event Claimed(bytes32 indexed hashlock, address indexed recipient, bytes32 preimage);
    event Refunded(bytes32 indexed hashlock, address indexed sender);

    error HashUsed();
    error ZeroAmount();
    error ZeroRecipient();
    error DeadlinePassed();
    error NotAContract();
    error TransferFailed();
    error FeeOnTransfer();
    error NotLocked();
    error Expired();
    error NotExpired();
    error Reentered();

    constructor() {
        heightClock = block.chainid == 0x4452433230 || block.chainid == 0x445243323074;
    }

    modifier guarded() {
        if (_entered != 0) revert Reentered();
        _entered = 1;
        _;
        _entered = 0;
    }

    /// @notice The clock deadlines are measured against: block height on DRC2.0, else time.
    function clock() public view returns (uint256) {
        return heightClock ? block.number : block.timestamp;
    }

    /// @notice Lock `amount` of `token` (approved to this contract) for `recipient` until
    /// `deadline`, claimable with the 32-byte preimage of `hashlock`.
    function lock(address token, address recipient, uint256 amount, bytes32 hashlock, uint256 deadline)
        external
        guarded
    {
        if (locks[hashlock].state != State.None) revert HashUsed();
        if (amount == 0) revert ZeroAmount();
        if (recipient == address(0)) revert ZeroRecipient();
        if (deadline <= clock()) revert DeadlinePassed();
        if (token.code.length == 0) revert NotAContract();

        locks[hashlock] = Lock(token, msg.sender, recipient, amount, deadline, State.Locked);

        uint256 before = _balance(token);
        _call(token, abi.encodeWithSelector(0x23b872dd, msg.sender, address(this), amount)); // transferFrom
        if (_balance(token) - before != amount) revert FeeOnTransfer();

        emit Locked(hashlock, token, msg.sender, recipient, amount, deadline);
    }

    /// @notice Pay the lock to its recipient. Anyone may send it: the recipient is fixed, so
    /// revealing the preimage lets nobody else take the tokens.
    function claim(bytes32 preimage) external guarded {
        bytes32 hashlock = sha256(abi.encodePacked(preimage));
        Lock storage l = locks[hashlock];
        if (l.state != State.Locked) revert NotLocked();
        if (clock() >= l.deadline) revert Expired();
        l.state = State.Claimed;
        _call(l.token, abi.encodeWithSelector(0xa9059cbb, l.recipient, l.amount)); // transfer
        emit Claimed(hashlock, l.recipient, preimage);
    }

    /// @notice After the deadline, return the lock to its sender. Anyone may send it.
    function refund(bytes32 hashlock) external guarded {
        Lock storage l = locks[hashlock];
        if (l.state != State.Locked) revert NotLocked();
        if (clock() < l.deadline) revert NotExpired();
        l.state = State.Refunded;
        _call(l.token, abi.encodeWithSelector(0xa9059cbb, l.sender, l.amount)); // transfer
        emit Refunded(hashlock, l.sender);
    }

    function _balance(address token) private view returns (uint256) {
        (bool ok, bytes memory ret) = token.staticcall(abi.encodeWithSelector(0x70a08231, address(this))); // balanceOf
        if (!ok || ret.length < 32) revert TransferFailed();
        return abi.decode(ret, (uint256));
    }

    /// Tokens that return nothing and tokens that return `true` both pass.
    function _call(address token, bytes memory data) private {
        (bool ok, bytes memory ret) = token.call(data);
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed();
    }
}
