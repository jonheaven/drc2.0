// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @notice The ERC-20 subset DogeSwap uses. DRC-20 tokens deposited into
/// DRC2.0 are ERC-20s with 18 decimals (the controller's per-ticker wrapper).
interface IERC20Min {
    function transfer(address to, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/// @title DogeSwap
/// @notice Constant-product pools (x * y = k) for DRC2.0, in one immutable
/// contract. Every pool lives here and is named by a small integer id, so a
/// swap fits in one Dogecoin OP_RETURN (DRC2.0 Express, 38 bytes of calldata).
///
/// Fees: 0.30% of every swap input. 0.25% stays in the pool for liquidity
/// providers; 0.05% goes to `feeTo`, fixed at deployment. Nothing else can
/// change: no owner, no upgrade, no pause.
///
/// Callers approve DogeSwap on a token once, then swap and add liquidity.
contract DogeSwap {
    struct Pool {
        address token0;
        address token1;
        uint128 reserve0;
        uint128 reserve1;
        uint256 totalShares;
    }

    uint256 public constant FEE_BPS = 30;
    uint256 public constant PROTOCOL_BPS = 5;
    uint256 public constant MINIMUM_LIQUIDITY = 1000;

    /// @notice Receives the 0.05% protocol fee.
    address public immutable feeTo;

    uint32 public poolCount;
    mapping(uint32 => Pool) public pools;
    /// @notice `keccak256(token0, token1)` → pool id (0 = none; ids start at 1).
    mapping(bytes32 => uint32) public poolIdOf;
    mapping(uint32 => mapping(address => uint256)) public sharesOf;

    uint256 private unlocked = 1;

    event PoolCreated(uint32 indexed id, address indexed token0, address indexed token1);
    event LiquidityAdded(uint32 indexed id, address indexed provider, uint256 amount0, uint256 amount1, uint256 shares);
    event LiquidityRemoved(uint32 indexed id, address indexed provider, uint256 amount0, uint256 amount1, uint256 shares);
    event Swap(uint32 indexed id, address indexed trader, bool zeroForOne, uint256 amountIn, uint256 amountOut, uint256 protocolFee);
    event Sync(uint32 indexed id, uint128 reserve0, uint128 reserve1);
    event SharesTransferred(uint32 indexed id, address indexed from, address indexed to, uint256 shares);

    error Locked();
    error IdenticalTokens();
    error ZeroAddress();
    error PoolExists();
    error NoPool();
    error InsufficientAmount();
    error InsufficientLiquidity();
    error Slippage();
    error TransferFailed();
    error Overflow();
    error BadPacked();

    modifier lock() {
        if (unlocked != 1) revert Locked();
        unlocked = 2;
        _;
        unlocked = 1;
    }

    constructor() {
        feeTo = msg.sender;
    }

    // ------------------------------------------------------------------
    // Views
    // ------------------------------------------------------------------

    function sortTokens(address a, address b) public pure returns (address token0, address token1) {
        if (a == b) revert IdenticalTokens();
        (token0, token1) = a < b ? (a, b) : (b, a);
        if (token0 == address(0)) revert ZeroAddress();
    }

    function poolId(address tokenA, address tokenB) public view returns (uint32) {
        (address t0, address t1) = sortTokens(tokenA, tokenB);
        return poolIdOf[keccak256(abi.encodePacked(t0, t1))];
    }

    function getPool(uint32 id) external view returns (address token0, address token1, uint128 reserve0, uint128 reserve1, uint256 totalShares) {
        Pool storage p = pools[id];
        return (p.token0, p.token1, p.reserve0, p.reserve1, p.totalShares);
    }

    /// @notice Output for `amountIn` of token0 (zeroForOne) or token1, after fees.
    function quote(uint32 id, bool zeroForOne, uint256 amountIn) public view returns (uint256 amountOut, uint256 protocolFee) {
        Pool storage p = pools[id];
        if (p.token0 == address(0)) revert NoPool();
        (uint256 rIn, uint256 rOut) = zeroForOne ? (uint256(p.reserve0), uint256(p.reserve1)) : (uint256(p.reserve1), uint256(p.reserve0));
        return _out(amountIn, rIn, rOut);
    }

    function _out(uint256 amountIn, uint256 rIn, uint256 rOut) private pure returns (uint256 amountOut, uint256 protocolFee) {
        if (amountIn == 0) revert InsufficientAmount();
        if (rIn == 0 || rOut == 0) revert InsufficientLiquidity();
        protocolFee = (amountIn * PROTOCOL_BPS) / 10_000;
        uint256 inWithFee = amountIn * (10_000 - FEE_BPS);
        amountOut = (inWithFee * rOut) / (rIn * 10_000 + inWithFee);
    }

    // ------------------------------------------------------------------
    // Pools and liquidity
    // ------------------------------------------------------------------

    function createPool(address tokenA, address tokenB) public returns (uint32 id) {
        (address t0, address t1) = sortTokens(tokenA, tokenB);
        bytes32 key = keccak256(abi.encodePacked(t0, t1));
        if (poolIdOf[key] != 0) revert PoolExists();
        id = ++poolCount;
        poolIdOf[key] = id;
        pools[id].token0 = t0;
        pools[id].token1 = t1;
        emit PoolCreated(id, t0, t1);
    }

    /// @notice Adds liquidity at the pool's price. Creates the pool if needed
    /// (the first provider sets the price).
    function addLiquidity(
        address tokenA,
        address tokenB,
        uint256 amountADesired,
        uint256 amountBDesired,
        uint256 amountAMin,
        uint256 amountBMin
    ) external lock returns (uint32 id, uint256 shares) {
        id = poolId(tokenA, tokenB);
        if (id == 0) id = createPool(tokenA, tokenB);
        Pool storage p = pools[id];
        bool aIs0 = tokenA == p.token0;
        (uint256 d0, uint256 d1, uint256 m0, uint256 m1) =
            aIs0 ? (amountADesired, amountBDesired, amountAMin, amountBMin) : (amountBDesired, amountADesired, amountBMin, amountAMin);
        (uint256 a0, uint256 a1) = _optimal(p, d0, d1, m0, m1);
        uint256 got0 = _pull(p.token0, a0);
        uint256 got1 = _pull(p.token1, a1);
        shares = _mintShares(id, p, got0, got1);
    }

    function _optimal(Pool storage p, uint256 d0, uint256 d1, uint256 m0, uint256 m1) private view returns (uint256, uint256) {
        if (p.reserve0 == 0 && p.reserve1 == 0) return (d0, d1);
        uint256 b1 = (d0 * p.reserve1) / p.reserve0;
        if (b1 <= d1) {
            if (b1 < m1) revert Slippage();
            return (d0, b1);
        }
        uint256 b0 = (d1 * p.reserve0) / p.reserve1;
        if (b0 > d0 || b0 < m0) revert Slippage();
        return (b0, d1);
    }

    function _mintShares(uint32 id, Pool storage p, uint256 a0, uint256 a1) private returns (uint256 shares) {
        uint256 total = p.totalShares;
        if (total == 0) {
            shares = _sqrt(a0 * a1);
            if (shares <= MINIMUM_LIQUIDITY) revert InsufficientLiquidity();
            shares -= MINIMUM_LIQUIDITY;
            sharesOf[id][address(0)] = MINIMUM_LIQUIDITY;
            total = MINIMUM_LIQUIDITY;
        } else {
            uint256 s0 = (a0 * total) / p.reserve0;
            uint256 s1 = (a1 * total) / p.reserve1;
            shares = s0 < s1 ? s0 : s1;
        }
        if (shares == 0) revert InsufficientLiquidity();
        p.totalShares = total + shares;
        sharesOf[id][msg.sender] += shares;
        _sync(id, p, uint256(p.reserve0) + a0, uint256(p.reserve1) + a1);
        emit LiquidityAdded(id, msg.sender, a0, a1, shares);
    }

    function removeLiquidity(uint32 id, uint256 shares, uint256 amount0Min, uint256 amount1Min)
        public
        lock
        returns (uint256 amount0, uint256 amount1)
    {
        Pool storage p = pools[id];
        if (p.token0 == address(0)) revert NoPool();
        if (shares == 0 || sharesOf[id][msg.sender] < shares) revert InsufficientLiquidity();
        uint256 total = p.totalShares;
        amount0 = (shares * p.reserve0) / total;
        amount1 = (shares * p.reserve1) / total;
        if (amount0 < amount0Min || amount1 < amount1Min) revert Slippage();
        sharesOf[id][msg.sender] -= shares;
        p.totalShares = total - shares;
        _sync(id, p, uint256(p.reserve0) - amount0, uint256(p.reserve1) - amount1);
        _push(p.token0, msg.sender, amount0);
        _push(p.token1, msg.sender, amount1);
        emit LiquidityRemoved(id, msg.sender, amount0, amount1, shares);
    }

    function transferShares(uint32 id, address to, uint256 shares) external {
        if (to == address(0)) revert ZeroAddress();
        uint256 have = sharesOf[id][msg.sender];
        if (have < shares) revert InsufficientLiquidity();
        sharesOf[id][msg.sender] = have - shares;
        sharesOf[id][to] += shares;
        emit SharesTransferred(id, msg.sender, to, shares);
    }

    // ------------------------------------------------------------------
    // Swaps
    // ------------------------------------------------------------------

    function swap(uint32 id, bool zeroForOne, uint256 amountIn, uint256 minAmountOut) public lock returns (uint256 amountOut) {
        Pool storage p = pools[id];
        if (p.token0 == address(0)) revert NoPool();
        (address tIn, address tOut) = zeroForOne ? (p.token0, p.token1) : (p.token1, p.token0);
        uint256 got = _pull(tIn, amountIn);
        (uint256 rIn, uint256 rOut) = zeroForOne ? (uint256(p.reserve0), uint256(p.reserve1)) : (uint256(p.reserve1), uint256(p.reserve0));
        uint256 fee;
        (amountOut, fee) = _out(got, rIn, rOut);
        if (amountOut < minAmountOut || amountOut == 0) revert Slippage();
        if (fee > 0) _push(tIn, feeTo, fee);
        uint256 newIn = rIn + got - fee;
        uint256 newOut = rOut - amountOut;
        if (zeroForOne) _sync(id, p, newIn, newOut);
        else _sync(id, p, newOut, newIn);
        _push(tOut, msg.sender, amountOut);
        emit Swap(id, msg.sender, zeroForOne, got, amountOut, fee);
    }

    // ------------------------------------------------------------------
    // Packed calls (DRC2.0 Express): no selector, fixed big-endian fields
    //   0x01 swap:    op(1) id(4) zeroForOne(1) amountIn(16) minOut(16)       = 38 bytes
    //   0x03 remove:  op(1) id(4) shares(16) min0(16) min1(16)                = 53 bytes
    // ------------------------------------------------------------------

    fallback(bytes calldata data) external returns (bytes memory) {
        if (data.length == 0) revert BadPacked();
        uint8 op = uint8(data[0]);
        if (op == 0x01 && data.length == 38) {
            uint32 id = uint32(bytes4(data[1:5]));
            bool zeroForOne = data[5] != 0;
            uint256 amountIn = uint128(bytes16(data[6:22]));
            uint256 minOut = uint128(bytes16(data[22:38]));
            return abi.encode(swap(id, zeroForOne, amountIn, minOut));
        }
        if (op == 0x03 && data.length == 53) {
            uint32 id = uint32(bytes4(data[1:5]));
            uint256 shares = uint128(bytes16(data[5:21]));
            uint256 min0 = uint128(bytes16(data[21:37]));
            uint256 min1 = uint128(bytes16(data[37:53]));
            (uint256 a0, uint256 a1) = removeLiquidity(id, shares, min0, min1);
            return abi.encode(a0, a1);
        }
        revert BadPacked();
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    function _sync(uint32 id, Pool storage p, uint256 r0, uint256 r1) private {
        if (r0 > type(uint128).max || r1 > type(uint128).max) revert Overflow();
        p.reserve0 = uint128(r0);
        p.reserve1 = uint128(r1);
        emit Sync(id, uint128(r0), uint128(r1));
    }

    /// @dev Pulls `amount` from the caller and returns what actually arrived.
    function _pull(address token, uint256 amount) private returns (uint256) {
        if (amount == 0) revert InsufficientAmount();
        uint256 before = IERC20Min(token).balanceOf(address(this));
        _call(token, abi.encodeCall(IERC20Min.transferFrom, (msg.sender, address(this), amount)));
        return IERC20Min(token).balanceOf(address(this)) - before;
    }

    function _push(address token, address to, uint256 amount) private {
        if (amount == 0) return;
        _call(token, abi.encodeCall(IERC20Min.transfer, (to, amount)));
    }

    function _call(address token, bytes memory data) private {
        (bool ok, bytes memory ret) = token.call(data);
        if (!ok || (ret.length != 0 && !abi.decode(ret, (bool)))) revert TransferFailed();
    }

    function _sqrt(uint256 y) private pure returns (uint256 z) {
        if (y > 3) {
            z = y;
            uint256 x = y / 2 + 1;
            while (x < z) {
                z = x;
                x = (y / x + x) / 2;
            }
        } else if (y != 0) {
            z = 1;
        }
    }
}
