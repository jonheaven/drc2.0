// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {BorkinYardPacked} from "./generated/BorkinYardPacked.sol";

/// @dev DRC2.0 precompiles (spec §7).
interface IDrc2TxId {
    function getTxId() external view returns (bytes32);
}

interface IDrc2TxDetails {
    function getTxDetails(bytes32 txid)
        external
        view
        returns (
            uint256 blockHeight,
            bytes32[] memory vinTxids,
            uint256[] memory vinVouts,
            bytes[] memory vinScriptPubKeys,
            uint256[] memory vinValues,
            bytes[] memory voutScriptPubKeys,
            uint256[] memory voutValues
        );
}

interface IDrc2Lock {
    function getLockedPkscript(bytes calldata pkscript, uint256 unlockHeight) external view returns (bytes memory);
}

/// @title BorkinYard: bury your DOGE, dig up BORKIN.
/// @notice You time-lock your own DOGE to your own key with a plain Dogecoin script
/// (CLTV: "nobody, including you, can spend this before block H") and, in the same
/// transaction, tell this contract about it with one Express call. Every block from
/// `START_HEIGHT` on, `REWARD_PER_BLOCK` BORKIN is shared by all buried DOGE, in
/// proportion to the amount, until each lock's height. Dig (claim) any time.
///
/// The DOGE never leaves its owner's key: this contract cannot move it, hold it or
/// lose it. It only reads the Dogecoin transaction that carried the call.
///
/// No owner, no admin, no pause, no premine, no team allocation, no fee, no
/// constructor arguments. BORKIN exists only as rewards for buried DOGE.
///
/// Locks end on day boundaries (multiples of 1,440 blocks), so expiries are
/// processed once per day boundary, not once per block.
///
/// Every action, BORKIN transfers included, has a packed form (PACKED.md) that fits
/// one Express call, so it costs one Dogecoin transaction.
contract BorkinYard is BorkinYardPacked {
    // ------------------------------------------------------------------
    // Rules (constants: every indexer computes the same thing)
    // ------------------------------------------------------------------

    /// @notice Rewards start after this block. Burials before it wait and start together.
    uint256 public constant START_HEIGHT = 6_520_320;
    /// @notice BORKIN per block, shared by all buried DOGE (18 decimals). Flat forever, like DOGE.
    uint256 public constant REWARD_PER_BLOCK = 10_000e18;
    /// @notice One day of Dogecoin blocks. Lock heights must be multiples of it.
    uint256 public constant EPOCH = 1_440;
    /// @notice Shortest lock: the unlock height is at least this far ahead.
    uint256 public constant MIN_LOCK_BLOCKS = EPOCH;
    /// @notice Longest lock: about a year.
    uint256 public constant MAX_LOCK_BLOCKS = 366 * EPOCH;
    /// @notice Smallest burial: 1 DOGE (koinu).
    uint256 public constant MIN_KOINU = 1e8;
    /// @notice Most unfinished burials one address can hold (keeps `dig` bounded).
    uint256 public constant MAX_ACTIVE = 64;

    address private constant TXID = address(0xfa);
    address private constant TX_DETAILS = address(0xfd);
    address private constant LOCK = address(0xfb);
    uint256 private constant PREC = 1e18;

    // ------------------------------------------------------------------
    // ERC-20 (so BORKIN trades on DogeSwap and moves between DRC2.0 accounts)
    // ------------------------------------------------------------------

    string public constant name = "Borkin";
    string public constant symbol = "BORKIN";
    uint8 public constant decimals = 18;
    uint256 public totalSupply;
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    // ------------------------------------------------------------------
    // The yard
    // ------------------------------------------------------------------

    struct Burial {
        uint64 koinu; // DOGE locked, in koinu
        uint32 unlockHeight; // CLTV height, a multiple of EPOCH
        uint256 accPaid; // reward index already paid out to this burial
    }

    /// @notice Reward index: BORKIN per koinu (× PREC) since deployment.
    uint256 public acc;
    /// @notice Last block whose reward is in `acc`.
    uint256 public lastHeight;
    /// @notice DOGE (koinu) buried right now, earning.
    uint256 public buriedKoinu;
    /// @notice Every burial ever registered.
    uint256 public burialCount;
    /// @notice DOGE (koinu) that stops earning after each day boundary.
    mapping(uint256 => uint256) public endingAt;
    /// @notice `acc` at each day boundary once passed (what an ended burial earned up to).
    mapping(uint256 => uint256) public accAt;
    /// @notice keccak256(txid, vout) → registered. A lock output counts once.
    mapping(bytes32 => bool) public counted;
    mapping(address => Burial[]) private _burials;

    event Buried(address indexed owner, bytes32 indexed txid, uint256 vout, uint256 koinu, uint256 unlockHeight);
    event Dug(address indexed owner, uint256 amount);

    error NotYours();
    error NotALock();
    error BadHeight();
    error TooSmall();
    error AlreadyCounted();
    error TooManyBurials();
    error InsufficientBalance();
    error InsufficientAllowance();
    error ZeroAddress();

    constructor() {
        lastHeight = block.number;
    }

    // ------------------------------------------------------------------
    // Bury
    // ------------------------------------------------------------------

    /// @notice Registers output `vout` of the Dogecoin transaction carrying this call.
    /// It must pay at least 1 DOGE to the CLTV lock of the sender's own address
    /// (input 0's address) at `unlockHeight`.
    function bury(uint256 vout, uint256 unlockHeight) public returns (uint256 koinu) {
        if (
            unlockHeight % EPOCH != 0 || unlockHeight < block.number + MIN_LOCK_BLOCKS
                || unlockHeight > block.number + MAX_LOCK_BLOCKS || unlockHeight <= START_HEIGHT
        ) revert BadHeight();

        bytes32 txid = IDrc2TxId(TXID).getTxId();
        (,,, bytes[] memory vinScripts,, bytes[] memory voutScripts, uint256[] memory voutValues) =
            IDrc2TxDetails(TX_DETAILS).getTxDetails(txid);

        // The sender is input 0's address (DRC2.0 §3.1: account = keccak256(script)[12..]).
        bytes memory ownerScript = vinScripts[0];
        if (address(uint160(uint256(keccak256(ownerScript)))) != msg.sender) revert NotYours();
        if (vout >= voutScripts.length) revert NotALock();
        bytes memory lockScript = IDrc2Lock(LOCK).getLockedPkscript(ownerScript, unlockHeight);
        if (keccak256(voutScripts[vout]) != keccak256(lockScript)) revert NotALock();

        koinu = voutValues[vout];
        if (koinu < MIN_KOINU || koinu > type(uint64).max) revert TooSmall();
        bytes32 key = keccak256(abi.encodePacked(txid, vout));
        if (counted[key]) revert AlreadyCounted();
        counted[key] = true;

        _advance(block.number);
        Burial[] storage list = _burials[msg.sender];
        _compact(list);
        if (list.length >= MAX_ACTIVE) revert TooManyBurials();
        list.push(Burial({koinu: uint64(koinu), unlockHeight: uint32(unlockHeight), accPaid: acc}));
        buriedKoinu += koinu;
        endingAt[unlockHeight] += koinu;
        burialCount += 1;
        emit Buried(msg.sender, txid, vout, koinu, unlockHeight);
    }

    // ------------------------------------------------------------------
    // Dig (claim)
    // ------------------------------------------------------------------

    /// @notice Mints everything your burials have earned to you, and forgets ended ones.
    function dig() public returns (uint256 amount) {
        _advance(block.number);
        Burial[] storage list = _burials[msg.sender];
        for (uint256 i = 0; i < list.length; i++) {
            Burial storage b = list[i];
            uint256 upTo = _accFor(b.unlockHeight);
            amount += (uint256(b.koinu) * (upTo - b.accPaid)) / PREC;
            b.accPaid = upTo;
        }
        _compact(list);
        if (amount > 0) {
            totalSupply += amount;
            balanceOf[msg.sender] += amount;
            emit Transfer(address(0), msg.sender, amount);
        }
        emit Dug(msg.sender, amount);
    }

    /// @notice Brings the reward index up to date, at most `maxBoundaries` day
    /// boundaries at a time. Only needed if the yard sat untouched for months.
    function advance(uint256 maxBoundaries) public {
        _advanceBounded(block.number, maxBoundaries);
    }

    // ------------------------------------------------------------------
    // Packed calls (PACKED.md, packed/BorkinYard.json): one Express OP_RETURN each.
    // BorkinYardPacked (generated) decodes them; these hooks run the matching function.
    // ------------------------------------------------------------------

    function _packedBury(BuryCall memory c) internal override returns (bytes memory) {
        return abi.encode(bury(c.vout, c.unlockHeight));
    }

    function _packedDig() internal override returns (bytes memory) {
        return abi.encode(dig());
    }

    function _packedAdvance(AdvanceCall memory c) internal override returns (bytes memory) {
        advance(c.maxBoundaries);
        return "";
    }

    function _packedTransfer(TransferCall memory c) internal override returns (bytes memory) {
        return abi.encode(transfer(c.to, c.value));
    }

    function _packedApprove(ApproveCall memory c) internal override returns (bytes memory) {
        return abi.encode(approve(c.spender, c.value));
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    function burialsOf(address owner) external view returns (Burial[] memory) {
        return _burials[owner];
    }

    /// @notice BORKIN `owner` could dig at the current engine height.
    function pendingOf(address owner) external view returns (uint256 amount) {
        Burial[] storage list = _burials[owner];
        if (list.length == 0) return 0;
        // Replay the boundaries `_advance` would cross, in memory.
        uint256 a = acc;
        uint256 h = lastHeight;
        uint256 w = buriedKoinu;
        uint256 n = block.number > h ? (block.number / EPOCH) - (h / EPOCH) : 0;
        uint256[] memory bAt = new uint256[](n);
        uint256[] memory bAcc = new uint256[](n);
        uint256 k;
        while (h < block.number) {
            uint256 boundary = (h / EPOCH + 1) * EPOCH;
            uint256 seg = boundary < block.number ? boundary : block.number;
            a += _reward(h, seg, w);
            h = seg;
            if (seg == boundary) {
                bAt[k] = boundary;
                bAcc[k] = a;
                k++;
                w -= endingAt[boundary];
            }
        }
        for (uint256 i = 0; i < list.length; i++) {
            Burial storage b = list[i];
            uint256 upTo = a;
            if (b.unlockHeight <= lastHeight) {
                upTo = accAt[b.unlockHeight];
            } else {
                for (uint256 j = 0; j < k; j++) {
                    if (bAt[j] == b.unlockHeight) {
                        upTo = bAcc[j];
                        break;
                    }
                }
            }
            amount += (uint256(b.koinu) * (upTo - b.accPaid)) / PREC;
        }
    }

    // ------------------------------------------------------------------
    // Rewards
    // ------------------------------------------------------------------

    function _advance(uint256 to) private {
        _advanceBounded(to, type(uint256).max);
    }

    /// @dev Adds the reward of blocks (lastHeight, to] to `acc`, removing burials whose
    /// unlock height is passed at each day boundary.
    function _advanceBounded(uint256 to, uint256 maxBoundaries) private {
        uint256 h = lastHeight;
        uint256 a = acc;
        uint256 w = buriedKoinu;
        uint256 crossed;
        while (h < to && crossed < maxBoundaries) {
            uint256 boundary = (h / EPOCH + 1) * EPOCH;
            uint256 seg = boundary < to ? boundary : to;
            a += _reward(h, seg, w);
            h = seg;
            if (seg == boundary) {
                accAt[boundary] = a;
                w -= endingAt[boundary];
                crossed++;
            }
        }
        lastHeight = h;
        acc = a;
        buriedKoinu = w;
    }

    /// @dev Index growth for blocks (from, to] shared by `w` koinu. Blocks at or before
    /// START_HEIGHT pay nothing; with nothing buried a block's BORKIN is never minted.
    function _reward(uint256 from, uint256 to, uint256 w) private pure returns (uint256) {
        if (w == 0) return 0;
        uint256 lo = from > START_HEIGHT ? from : START_HEIGHT;
        if (to <= lo) return 0;
        return ((to - lo) * REWARD_PER_BLOCK * PREC) / w;
    }

    /// @dev The index a burial has earned up to: its unlock boundary once passed, else now.
    function _accFor(uint256 unlockHeight) private view returns (uint256) {
        return unlockHeight <= lastHeight ? accAt[unlockHeight] : acc;
    }

    /// @dev Drops burials that have ended and been paid in full (swap and pop).
    function _compact(Burial[] storage list) private {
        uint256 i = 0;
        while (i < list.length) {
            Burial storage b = list[i];
            if (b.unlockHeight <= lastHeight && b.accPaid == accAt[b.unlockHeight]) {
                list[i] = list[list.length - 1];
                list.pop();
            } else {
                i++;
            }
        }
    }

    // ------------------------------------------------------------------
    // ERC-20
    // ------------------------------------------------------------------

    function transfer(address to, uint256 value) public returns (bool) {
        _transfer(msg.sender, to, value);
        return true;
    }

    function approve(address spender, uint256 value) public returns (bool) {
        allowance[msg.sender][spender] = value;
        emit Approval(msg.sender, spender, value);
        return true;
    }

    function transferFrom(address from, address to, uint256 value) external returns (bool) {
        uint256 allowed = allowance[from][msg.sender];
        if (allowed != type(uint256).max) {
            if (allowed < value) revert InsufficientAllowance();
            allowance[from][msg.sender] = allowed - value;
        }
        _transfer(from, to, value);
        return true;
    }

    function _transfer(address from, address to, uint256 value) private {
        if (to == address(0)) revert ZeroAddress();
        uint256 have = balanceOf[from];
        if (have < value) revert InsufficientBalance();
        balanceOf[from] = have - value;
        balanceOf[to] += value;
        emit Transfer(from, to, value);
    }
}
