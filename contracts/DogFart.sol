// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

import {DogFartPacked} from "./generated/DogFartPacked.sol";

interface IERC20Min {
    function transfer(address to, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
    function approve(address spender, uint256 value) external returns (bool);
    function symbol() external view returns (string memory);
}

interface IBorkinYardMin {
    function START_HEIGHT() external view returns (uint256);
    function REWARD_PER_BLOCK() external view returns (uint256);
}

interface IDogeSwapMin {
    function VERSION() external view returns (uint256);
    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin,
        uint32 deadline
    ) external returns (uint32 id, uint256 shares);
}

/// @title Dog Fart ($DFART): a meme coin on a bonding curve nobody can snipe or sandwich.
/// @notice DFART is sold on a constant-product curve priced in BORKIN (BURY.md). Every
/// order in a block gets the same price, and no block moves the price more than 5%: if a
/// block's orders want more, everyone in it is filled by the same fraction and gets the rest
/// back. When 14,400,000 BORKIN is in (800M DFART sold), this contract puts all of it and
/// matching new DFART into a DogeSwap pool at the curve's last price and keeps the pool
/// shares forever: it has no code that can remove them.
///
/// No owner, no admin, no pause, no upgrade, no fee, no premine, no team allocation. The
/// constructor takes only where BORKIN and DogeSwap live and the logo's inscription id, all
/// three readable forever and checked before anything is stored. DFART is minted only for
/// buyers and, once, into the pool.
///
/// Rules: DFART.md. Packed calls: packed/DogFart.json (PACKED.md).
contract DogFart is DogFartPacked {
    // ------------------------------------------------------------------
    // Rules (constants: every indexer computes the same thing)
    // ------------------------------------------------------------------

    /// @notice Orders sent before this block all clear together in it (the opening batch).
    uint256 public constant OPEN_HEIGHT = 6_530_400;
    /// @notice Most DFART that can ever exist (18 decimals).
    uint256 public constant MAX_SUPPLY = 1_000_000_000e18;
    /// @notice Virtual BORKIN reserve the curve starts from. Never withdrawable: it only sets the start price.
    uint256 public constant X0 = 4_800_000e18;
    /// @notice Virtual DFART reserve the curve starts from (3.2e27 / 3, rounded down).
    uint256 public constant Y0 = 1_066_666_666_666_666_666_666_666_666;
    /// @notice BORKIN raised at which the curve graduates: one day of the yard (1,440 blocks × 10,000 BORKIN).
    uint256 public constant GRADUATION_RAISE = 14_400_000e18;
    /// @notice Curve BORKIN reserve at graduation.
    uint256 public constant X_END = X0 + GRADUATION_RAISE;
    /// @notice A block may move the spot price by at most MOVE_NUM / MOVE_DEN (5%) either way.
    uint256 public constant MOVE_NUM = 105;
    uint256 public constant MOVE_DEN = 100;

    /// @notice BorkinYard (the BORKIN token). Given at deploy; the constructor refuses anything else.
    address public immutable BORKIN;
    /// @notice DogeSwap (VERSION() == 1). Given at deploy; the constructor refuses anything else.
    address public immutable DOGESWAP;
    /// @notice Inscription id of the logo (brand/dfart/logo-64.png), "<64 hex txid>i<index>".
    string public LOGO;

    // ------------------------------------------------------------------
    // ERC-20
    // ------------------------------------------------------------------

    string public constant name = "Dog Fart";
    string public constant symbol = "DFART";
    uint8 public constant decimals = 18;
    mapping(address => mapping(address => uint256)) public allowance;
    mapping(address => uint256) private _balance;
    /// @dev DFART in balances (pool included).
    uint256 private _supply;
    /// @dev DFART cleared for people but not yet moved into their balance (plus rounding dust).
    uint256 private _unsettled;

    event Transfer(address indexed from, address indexed to, uint256 value);
    event Approval(address indexed owner, address indexed spender, uint256 value);

    // ------------------------------------------------------------------
    // Curve state
    // ------------------------------------------------------------------

    /// @notice Curve BORKIN reserve, virtual part included. Real BORKIN held for the curve = x − X0.
    uint256 public x = X0;
    /// @notice Curve DFART reserve (virtual). DFART that has left the curve = Y0 − y.
    uint256 public y = Y0;
    /// @notice True once the curve has turned into the DogeSwap pool. Buys and sells end.
    bool public graduated;
    /// @notice The DogeSwap pool id, once seeded.
    uint32 public poolId;
    /// @notice What graduation puts into the pool (fixed when the curve graduates).
    uint256 public seedBorkin;
    uint256 public seedDfart;

    /// @notice The batch taking orders or waiting to clear (0 = none).
    uint256 public waitingBatch;
    /// @notice BORKIN of buys and DFART of sells in `waitingBatch`.
    uint256 public batchBorkin;
    uint256 public batchDfart;

    struct Order {
        uint64 batch; // block height the order clears in
        bool sell;
        uint128 amount; // BORKIN for a buy, DFART for a sell
    }

    struct Result {
        uint128 inBorkin; // BORKIN ordered by buyers
        uint128 fillBorkin; // BORKIN of it that bought
        uint128 inDfart; // DFART ordered by sellers
        uint128 fillDfart; // DFART of it that sold
        uint128 num; // price = num / den BORKIN per DFART
        uint128 den;
    }

    /// @notice Each address has at most one order waiting.
    mapping(address => Order) public orders;
    mapping(uint256 => Result) private _results;

    event Ordered(address indexed who, uint256 indexed batch, bool sell, uint256 amount);
    event Cancelled(address indexed who, uint256 indexed batch, bool sell, uint256 amount);
    event Cleared(
        uint256 indexed batch,
        uint256 inBorkin,
        uint256 fillBorkin,
        uint256 inDfart,
        uint256 fillDfart,
        uint256 priceNum,
        uint256 priceDen
    );
    event Settled(address indexed who, uint256 indexed batch, uint256 dfartOut, uint256 borkinOut);
    event Graduated(uint32 poolId, uint256 borkin, uint256 dfart, uint256 shares);
    event SeedFailed();
    event TooLate(address indexed who);

    error Expired();
    error Slippage();
    error ZeroAmount();
    error TooBig();
    error OppositeOrder();
    error NothingToCancel();
    error NotGraduated();
    error InsufficientBalance();
    error InsufficientAllowance();
    error ZeroAddress();
    error NotBeforeGraduation();
    error BadSetup();

    /// @dev The three arguments sit in plain sight at the end of the deploy inscription, so anyone
    /// can rebuild the bytecode, append them and compare. The checks stop a typo, not a fake
    /// yard: which DogFart is the real one is the address dogex and the site publish.
    constructor(address borkin, address dogeswap, string memory logo) {
        if (
            borkin.code.length == 0 || keccak256(bytes(IERC20Min(borkin).symbol())) != keccak256("BORKIN")
                || IBorkinYardMin(borkin).START_HEIGHT() != 6_520_320
                || IBorkinYardMin(borkin).REWARD_PER_BLOCK() != 10_000e18
        ) revert BadSetup();
        if (dogeswap.code.length == 0 || IDogeSwapMin(dogeswap).VERSION() != 1) revert BadSetup();
        if (!_isInscriptionId(bytes(logo))) revert BadSetup();
        if (block.number >= OPEN_HEIGHT) revert BadSetup();
        BORKIN = borkin;
        DOGESWAP = dogeswap;
        LOGO = logo;
    }

    /// @dev "<64 lowercase hex>i<1 to 9 digits>".
    function _isInscriptionId(bytes memory s) private pure returns (bool) {
        if (s.length < 66 || s.length > 74 || s[64] != "i") return false;
        for (uint256 i; i < s.length; ++i) {
            if (i == 64) continue;
            bytes1 c = s[i];
            bool digit = c >= "0" && c <= "9";
            if (i < 64 ? !(digit || (c >= "a" && c <= "f")) : !digit) return false;
        }
        return true;
    }

    // ------------------------------------------------------------------
    // Trading
    // ------------------------------------------------------------------

    /// @notice Orders `borkinIn` BORKIN of DFART in this block's batch (before OPEN_HEIGHT: the
    /// opening batch). Needs a BORKIN approval for this contract. `minOut` is the least DFART
    /// for the whole amount; it is checked against the worst price this block can reach, so
    /// it holds for every BORKIN that fills. Unfilled BORKIN comes back.
    function buyDfart(uint256 borkinIn, uint256 minOut, uint32 deadline) public returns (uint256 batch) {
        if (deadline != 0 && block.number > deadline) revert Expired();
        _poke();
        if (graduated) {
            emit TooLate(msg.sender);
            return 0;
        }
        if (borkinIn == 0) revert ZeroAmount();
        if (borkinIn > type(uint128).max) revert TooBig();
        _settle(msg.sender);
        if (minOut * _upper(x) > borkinIn * y) revert Slippage();
        batch = _join(msg.sender, false, borkinIn);
        batchBorkin += borkinIn;
        _pullBorkin(msg.sender, borkinIn);
    }

    /// @notice Orders `dfartIn` DFART to sell back to the curve in this block's batch.
    /// `minOut` is the least BORKIN for the whole amount, checked against the worst price
    /// this block can reach. Unsold DFART comes back.
    function sellDfart(uint256 dfartIn, uint256 minOut, uint32 deadline) public returns (uint256 batch) {
        if (deadline != 0 && block.number > deadline) revert Expired();
        _poke();
        if (graduated) {
            emit TooLate(msg.sender);
            return 0;
        }
        if (dfartIn == 0) revert ZeroAmount();
        if (dfartIn > type(uint128).max) revert TooBig();
        _settle(msg.sender);
        if (minOut * y > dfartIn * _lower(x)) revert Slippage();
        uint256 have = _balance[msg.sender];
        if (have < dfartIn) revert InsufficientBalance();
        _balance[msg.sender] = have - dfartIn;
        _supply -= dfartIn;
        emit Transfer(msg.sender, address(0), dfartIn);
        batch = _join(msg.sender, true, dfartIn);
        batchDfart += dfartIn;
    }

    /// @notice Takes back your order while its batch is still open (same block, or before
    /// OPEN_HEIGHT for the opening batch).
    function cancel() public {
        _poke();
        Order memory o = orders[msg.sender];
        if (o.batch == 0 || o.batch < block.number) revert NothingToCancel();
        delete orders[msg.sender];
        if (o.sell) {
            batchDfart -= o.amount;
            _mint(msg.sender, o.amount);
        } else {
            batchBorkin -= o.amount;
            _pushBorkin(msg.sender, o.amount);
        }
        if (batchBorkin == 0 && batchDfart == 0) waitingBatch = 0;
        emit Cancelled(msg.sender, o.batch, o.sell, o.amount);
    }

    /// @notice Settles your cleared order: DFART into your balance, BORKIN (sales and
    /// unfilled buys) to you. Every other action does this too.
    function collect() public {
        _poke();
        _settle(msg.sender);
    }

    /// @notice Clears a waiting batch. Anyone may call it; every other action does it too.
    function poke() external {
        _poke();
    }

    /// @notice Retries seeding the pool if it failed at graduation. Anyone may call it.
    function seedPool() external {
        _poke();
        if (!graduated || poolId != 0) revert NotGraduated();
        (uint32 id, uint256 shares) =
            IDogeSwapMin(DOGESWAP).addLiquidity(address(this), BORKIN, seedDfart, seedBorkin, seedDfart, seedBorkin, 0);
        poolId = id;
        emit Graduated(id, seedBorkin, seedDfart, shares);
    }

    // ------------------------------------------------------------------
    // Packed calls (PACKED.md, packed/DogFart.json): one Express OP_RETURN each.
    // ------------------------------------------------------------------

    function _packedBuy(BuyCall memory c) internal override returns (bytes memory) {
        return abi.encode(buyDfart(c.borkinIn, c.minOut, c.deadline));
    }

    function _packedSell(SellCall memory c) internal override returns (bytes memory) {
        return abi.encode(sellDfart(c.dfartIn, c.minOut, c.deadline));
    }

    function _packedCancel() internal override returns (bytes memory) {
        cancel();
        return "";
    }

    function _packedCollect() internal override returns (bytes memory) {
        collect();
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

    /// @notice Spot price as a fraction: BORKIN per DFART = x / y.
    function spot() external view returns (uint256 num, uint256 den) {
        return (x, y);
    }

    /// @notice Real BORKIN in the curve (before graduation) and BORKIN still to raise.
    function progress() external view returns (uint256 raised, uint256 toGo) {
        raised = x - X0;
        toGo = raised >= GRADUATION_RAISE ? 0 : GRADUATION_RAISE - raised;
    }

    /// @notice How a batch cleared (all zero if it has not, or had no orders).
    function resultOf(uint256 batch) external view returns (Result memory) {
        return _results[batch];
    }

    /// @notice What the waiting batch would clear at if it closed now.
    function preview() external view returns (Result memory r, uint256 x1, uint256 y1, bool graduates) {
        (r, x1, y1, graduates) = _clear(x, y, batchBorkin, batchDfart);
    }

    /// @notice What `who` gets from their order once its batch has cleared:
    /// DFART (fills of a buy, or the unsold part of a sell) and BORKIN (sales, or the unfilled part of a buy).
    function pendingOf(address who) public view returns (uint256 dfart, uint256 borkin) {
        Order memory o = orders[who];
        if (o.batch == 0 || o.batch >= block.number) return (0, 0);
        Result memory r = _results[o.batch];
        if (r.den == 0) (r,,,) = _clear(x, y, batchBorkin, batchDfart); // closes on the next action
        return _fill(o, r);
    }

    function balanceOf(address who) external view returns (uint256) {
        (uint256 dfart,) = pendingOf(who);
        return _balance[who] + dfart;
    }

    /// @notice DFART that exists: balances, the pool, and everything cleared for people
    /// but not yet moved into their balance (that last part may include a few units of
    /// rounding dust that belong to nobody).
    function totalSupply() external view returns (uint256) {
        uint256 s = _supply + _unsettled;
        uint256 b = waitingBatch;
        if (b != 0 && b < block.number) {
            (Result memory r,,,) = _clear(x, y, batchBorkin, batchDfart);
            s += _batchDfartOut(r);
        }
        return s;
    }

    // ------------------------------------------------------------------
    // ERC-20
    // ------------------------------------------------------------------

    function transfer(address to, uint256 value) public returns (bool) {
        _poke();
        _settle(msg.sender);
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
        _poke();
        _settle(from);
        _transfer(from, to, value);
        return true;
    }

    /// @dev Before graduation DFART cannot reach DogeSwap: nobody can open the DFART/BORKIN
    /// pool early at a price of their choosing and spoil graduation.
    function _transfer(address from, address to, uint256 value) private {
        if (to == address(0) || to == address(this)) revert ZeroAddress();
        if (to == DOGESWAP && !graduated) revert NotBeforeGraduation();
        uint256 have = _balance[from];
        if (have < value) revert InsufficientBalance();
        _balance[from] = have - value;
        _balance[to] += value;
        emit Transfer(from, to, value);
    }

    function _mint(address to, uint256 value) private {
        _balance[to] += value;
        _supply += value;
        emit Transfer(address(0), to, value);
    }

    // ------------------------------------------------------------------
    // Batches
    // ------------------------------------------------------------------

    /// @dev Puts `who`'s order into the batch of the current block (the opening batch before
    /// OPEN_HEIGHT). One order per address; a second one in the same batch adds to it.
    function _join(address who, bool isSell, uint256 amount) private returns (uint256 batch) {
        batch = block.number < OPEN_HEIGHT ? OPEN_HEIGHT : block.number;
        Order storage o = orders[who];
        if (o.batch == batch) {
            if (o.sell != isSell) revert OppositeOrder();
            uint256 sum = uint256(o.amount) + amount;
            if (sum > type(uint128).max) revert TooBig();
            o.amount = uint128(sum);
        } else {
            // _settle already cleared any older order.
            orders[who] = Order({batch: uint64(batch), sell: isSell, amount: uint128(amount)});
        }
        waitingBatch = batch;
        emit Ordered(who, batch, isSell, amount);
    }

    /// @dev Clears the waiting batch once its block has passed.
    function _poke() private {
        uint256 b = waitingBatch;
        if (b == 0 || b >= block.number) return;
        (Result memory r, uint256 x1, uint256 y1, bool graduates) = _clear(x, y, batchBorkin, batchDfart);
        _results[b] = r;
        x = x1;
        y = y1;
        _unsettled += _batchDfartOut(r);
        waitingBatch = 0;
        batchBorkin = 0;
        batchDfart = 0;
        emit Cleared(b, r.inBorkin, r.fillBorkin, r.inDfart, r.fillDfart, r.num, r.den);
        if (graduates) _graduate();
    }

    /// @dev Moves `who`'s cleared order into their balance and pays their BORKIN.
    function _settle(address who) private {
        Order memory o = orders[who];
        if (o.batch == 0 || o.batch >= block.number) return;
        delete orders[who];
        (uint256 dfart, uint256 borkin) = _fill(o, _results[o.batch]);
        if (dfart > 0) {
            _unsettled -= dfart;
            _balance[who] += dfart;
            _supply += dfart;
            emit Transfer(address(0), who, dfart);
        }
        if (borkin > 0) _pushBorkin(who, borkin);
        emit Settled(who, o.batch, dfart, borkin);
    }

    /// @dev One order's share of its batch. Every share rounds down, so the shares never
    /// add up to more than the batch paid out.
    function _fill(Order memory o, Result memory r) private pure returns (uint256 dfart, uint256 borkin) {
        if (o.sell) {
            uint256 sold = (uint256(o.amount) * r.fillDfart) / r.inDfart;
            dfart = (uint256(o.amount) * (uint256(r.inDfart) - r.fillDfart)) / r.inDfart;
            borkin = (sold * r.num) / r.den;
        } else {
            uint256 spent = (uint256(o.amount) * r.fillBorkin) / r.inBorkin;
            borkin = (uint256(o.amount) * (uint256(r.inBorkin) - r.fillBorkin)) / r.inBorkin;
            dfart = (spent * r.den) / r.num;
        }
    }

    /// @dev DFART a batch hands out: buyers' fills plus sellers' unsold part.
    function _batchDfartOut(Result memory r) private pure returns (uint256) {
        uint256 bought = r.num == 0 ? 0 : (uint256(r.fillBorkin) * r.den) / r.num;
        return bought + (uint256(r.inDfart) - r.fillDfart);
    }

    /// @notice The clearing rule. Everyone in the batch trades at one price,
    /// p = (x + B) / (y + D) BORKIN per DFART, after which x' = p·y and y' = x / p, so x·y
    /// is unchanged. If that would move the spot price x/y by more than 5% (or past
    /// graduation), the larger side fills by the fraction that lands exactly on the limit.
    /// Rounding always favours the curve (x·y never shrinks).
    function _clear(uint256 x0, uint256 y0, uint256 B, uint256 D)
        internal
        pure
        returns (Result memory r, uint256 x1, uint256 y1, bool graduates)
    {
        r.inBorkin = uint128(B);
        r.inDfart = uint128(D);
        if (B == 0 && D == 0) return (r, x0, y0, false);
        uint256 fillB = B;
        uint256 fillD = D;
        uint256 up = _upper(x0);
        uint256 lo = _lower(x0);
        // Unlimited, the curve would end at x' = (x + B)·y / (y + D).
        if ((x0 + B) * y0 > up * (y0 + D)) {
            uint256 t = (up * (y0 + D)) / y0; // the most x + fillB may be
            fillB = t > x0 ? t - x0 : 0;
            if (up == X_END) graduates = true;
        } else if ((x0 + B) * y0 < lo * (y0 + D)) {
            uint256 t = ((x0 + B) * y0) / lo; // the most y + fillD may be
            fillD = t > y0 ? t - y0 : 0;
        }
        uint256 num = x0 + fillB;
        uint256 den = y0 + fillD;
        uint256 boughtDfart = (fillB * den) / num;
        uint256 soldBorkin = (fillD * num) / den;
        x1 = num - soldBorkin;
        y1 = den - boughtDfart;
        if (x1 >= X_END) graduates = true;
        r.fillBorkin = uint128(fillB);
        r.fillDfart = uint128(fillD);
        r.num = uint128(num);
        r.den = uint128(den);
    }

    /// @dev Highest x a batch may end at: spot up 5% (x'² / k ≤ 1.05 · x² / k), or graduation.
    function _upper(uint256 x0) internal pure returns (uint256 up) {
        up = _sqrt((x0 * x0 * MOVE_NUM) / MOVE_DEN);
        if (up > X_END) up = X_END;
    }

    /// @dev Lowest x a batch may end at: spot down 5%, and never below the virtual start
    /// (so the real BORKIN reserve x − X0 can't go negative).
    function _lower(uint256 x0) internal pure returns (uint256 lo) {
        uint256 sq = (x0 * x0 * MOVE_DEN + MOVE_NUM - 1) / MOVE_NUM;
        lo = _sqrt(sq);
        if (lo * lo < sq) lo += 1;
        if (lo < X0) lo = X0;
    }

    // ------------------------------------------------------------------
    // Graduation
    // ------------------------------------------------------------------

    /// @dev All real BORKIN plus DFART at the curve's last price go into DogeSwap. The pool
    /// shares stay with this contract, which has no code to remove or move them.
    function _graduate() private {
        graduated = true;
        uint256 borkin = x - X0;
        uint256 dfart = (borkin * y) / x;
        uint256 room = MAX_SUPPLY - (Y0 - y); // Y0 − y: DFART that left the curve for people
        if (dfart > room) dfart = room;
        seedBorkin = borkin;
        seedDfart = dfart;
        _mint(address(this), dfart);
        allowance[address(this)][DOGESWAP] = dfart;
        IERC20Min(BORKIN).approve(DOGESWAP, borkin);
        try IDogeSwapMin(DOGESWAP).addLiquidity(address(this), BORKIN, dfart, borkin, dfart, borkin, 0) returns (
            uint32 id, uint256 shares
        ) {
            poolId = id;
            emit Graduated(id, borkin, dfart, shares);
        } catch {
            emit SeedFailed();
        }
    }

    // ------------------------------------------------------------------
    // BORKIN
    // ------------------------------------------------------------------

    function _pullBorkin(address from, uint256 amount) private {
        if (!IERC20Min(BORKIN).transferFrom(from, address(this), amount)) revert InsufficientBalance();
    }

    function _pushBorkin(address to, uint256 amount) private {
        if (!IERC20Min(BORKIN).transfer(to, amount)) revert InsufficientBalance();
    }

    function _sqrt(uint256 v) private pure returns (uint256 z) {
        if (v == 0) return 0;
        z = v;
        uint256 t = v / 2 + 1;
        while (t < z) {
            z = t;
            t = (v / t + t) / 2;
        }
    }
}
