// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @notice The ERC-20 subset DogeSwap uses. DRC-20 tokens deposited into
/// DRC2.0 are ERC-20s with 18 decimals (the controller's per-ticker wrapper).
interface IERC20Min {
    function transfer(address to, uint256 value) external returns (bool);
    function transferFrom(address from, address to, uint256 value) external returns (bool);
    function balanceOf(address account) external view returns (uint256);
}

/// @title DogeSwap 2
/// @notice Constant-product pools (x * y = k) for DRC2.0, in one immutable
/// contract. Every pool lives here and is named by a small integer id, so a
/// swap fits in one Dogecoin OP_RETURN (DRC2.0 Express).
///
/// Fee: 0.30% of every swap input, all of it kept by the pool for its
/// liquidity providers. Nobody else is paid: no protocol fee, no owner, no
/// upgrade, no pause, no constructor arguments. Who deploys it changes nothing.
///
/// Callers approve DogeSwap on a token once (an Express call to the token),
/// then swap and add liquidity. A DRC-20 deposit and a swap can share one
/// Dogecoin transaction: DRC2.0 runs the deposit before the Express call.
///
/// Changes from DogeSwap 1: the 0.05% protocol fee is gone; swaps take a
/// deadline (a Dogecoin block height); two-hop swaps (A → B → C) in one call;
/// packed Express ops for adding liquidity and creating a pool.
contract DogeSwap {
    struct Pool {
        address token0;
        address token1;
        uint128 reserve0;
        uint128 reserve1;
        uint256 totalShares;
    }

    uint256 public constant VERSION = 2;
    uint256 public constant FEE_BPS = 30;
    uint256 public constant MINIMUM_LIQUIDITY = 1000;

    uint32 public poolCount;
    mapping(uint32 => Pool) public pools;
    /// @notice `keccak256(token0, token1)` → pool id (0 = none; ids start at 1).
    mapping(bytes32 => uint32) public poolIdOf;
    mapping(uint32 => mapping(address => uint256)) public sharesOf;

    uint256 private unlocked = 1;

    event PoolCreated(uint32 indexed id, address indexed token0, address indexed token1);
    event LiquidityAdded(uint32 indexed id, address indexed provider, uint256 amount0, uint256 amount1, uint256 shares);
    event LiquidityRemoved(uint32 indexed id, address indexed provider, uint256 amount0, uint256 amount1, uint256 shares);
    event Swap(uint32 indexed id, address indexed trader, bool zeroForOne, uint256 amountIn, uint256 amountOut);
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
    error Expired();
    error BadRoute();

    modifier lock() {
        if (unlocked != 1) revert Locked();
        unlocked = 2;
        _;
        unlocked = 1;
    }

    /// @dev `deadline` is a Dogecoin block height (DRC2.0 engine blocks carry
    /// Dogecoin heights). 0 means no deadline.
    modifier notExpired(uint32 deadline) {
        if (deadline != 0 && block.number > deadline) revert Expired();
        _;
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

    /// @notice Output for `amountIn` of token0 (zeroForOne) or token1, after the fee.
    function quote(uint32 id, bool zeroForOne, uint256 amountIn) public view returns (uint256 amountOut) {
        Pool storage p = _pool(id);
        (uint256 rIn, uint256 rOut) = _reserves(p, zeroForOne);
        return _out(amountIn, rIn, rOut);
    }

    /// @notice Output of a two-hop swap: pool `id1` then pool `id2`.
    function quote2(uint32 id1, bool zeroForOne1, uint32 id2, bool zeroForOne2, uint256 amountIn) external view returns (uint256 amountOut) {
        _route(id1, zeroForOne1, id2, zeroForOne2);
        return quote(id2, zeroForOne2, quote(id1, zeroForOne1, amountIn));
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
        uint256 amountBMin,
        uint32 deadline
    ) external lock notExpired(deadline) returns (uint32 id, uint256 shares) {
        id = poolId(tokenA, tokenB);
        if (id == 0) id = createPool(tokenA, tokenB);
        bool aIs0 = tokenA == pools[id].token0;
        (uint256 d0, uint256 d1, uint256 m0, uint256 m1) =
            aIs0 ? (amountADesired, amountBDesired, amountAMin, amountBMin) : (amountBDesired, amountADesired, amountBMin, amountAMin);
        shares = _add(id, d0, d1, m0, m1);
    }

    function _add(uint32 id, uint256 d0, uint256 d1, uint256 m0, uint256 m1) private returns (uint256 shares) {
        Pool storage p = _pool(id);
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

    function removeLiquidity(uint32 id, uint256 shares, uint256 amount0Min, uint256 amount1Min, uint32 deadline)
        public
        lock
        notExpired(deadline)
        returns (uint256 amount0, uint256 amount1)
    {
        Pool storage p = _pool(id);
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

    function swap(uint32 id, bool zeroForOne, uint256 amountIn, uint256 minAmountOut, uint32 deadline)
        public
        lock
        notExpired(deadline)
        returns (uint256 amountOut)
    {
        Pool storage p = _pool(id);
        uint256 got = _pull(zeroForOne ? p.token0 : p.token1, amountIn);
        amountOut = _swapIn(id, p, zeroForOne, got);
        if (amountOut < minAmountOut) revert Slippage();
        _push(zeroForOne ? p.token1 : p.token0, msg.sender, amountOut);
    }

    /// @notice Two hops in one call: the output of pool `id1` is the input of
    /// pool `id2`. The middle token never leaves the contract.
    function swap2(
        uint32 id1,
        bool zeroForOne1,
        uint32 id2,
        bool zeroForOne2,
        uint256 amountIn,
        uint256 minAmountOut,
        uint32 deadline
    ) public lock notExpired(deadline) returns (uint256 amountOut) {
        (Pool storage p1, Pool storage p2) = _route(id1, zeroForOne1, id2, zeroForOne2);
        uint256 got = _pull(zeroForOne1 ? p1.token0 : p1.token1, amountIn);
        uint256 mid = _swapIn(id1, p1, zeroForOne1, got);
        amountOut = _swapIn(id2, p2, zeroForOne2, mid);
        if (amountOut < minAmountOut) revert Slippage();
        _push(zeroForOne2 ? p2.token1 : p2.token0, msg.sender, amountOut);
    }

    /// @dev Moves `amountIn` (already held by the contract) through one pool.
    function _swapIn(uint32 id, Pool storage p, bool zeroForOne, uint256 amountIn) private returns (uint256 amountOut) {
        (uint256 rIn, uint256 rOut) = _reserves(p, zeroForOne);
        amountOut = _out(amountIn, rIn, rOut);
        if (amountOut == 0) revert InsufficientAmount();
        if (zeroForOne) _sync(id, p, rIn + amountIn, rOut - amountOut);
        else _sync(id, p, rOut - amountOut, rIn + amountIn);
        emit Swap(id, msg.sender, zeroForOne, amountIn, amountOut);
    }

    function _route(uint32 id1, bool zeroForOne1, uint32 id2, bool zeroForOne2)
        private
        view
        returns (Pool storage p1, Pool storage p2)
    {
        if (id1 == id2) revert BadRoute();
        p1 = _pool(id1);
        p2 = _pool(id2);
        address mid1 = zeroForOne1 ? p1.token1 : p1.token0;
        address mid2 = zeroForOne2 ? p2.token0 : p2.token1;
        if (mid1 != mid2) revert BadRoute();
    }

    // ------------------------------------------------------------------
    // Packed calls (DRC2.0 Express): no selector, fixed big-endian fields.
    // Express carries at most 56 bytes of calldata.
    //   0x01 swap:   op(1) id(4) zeroForOne(1) amountIn(16) minOut(16) deadline(4)                  = 42
    //   0x02 swap2:  op(1) id1(4) zfo1(1) id2(4) zfo2(1) amountIn(16) minOut(16) deadline(4)        = 47
    //   0x03 remove: op(1) id(4) shares(16) min0(16) min1(16)                                       = 53
    //   0x04 add:    op(1) id(4) amount0(16) amount1(16) slippageBps(2) deadline(4)                 = 43
    //   0x05 create: op(1) tokenA(20) tokenB(20)                                                    = 41
    // `add` takes desired amounts and accepts down to (10000 − slippageBps)/10000 of each.
    // `remove` has no deadline field (it would not fit); its minimums protect it.
    // ------------------------------------------------------------------

    fallback(bytes calldata data) external returns (bytes memory) {
        if (data.length == 0) revert BadPacked();
        uint8 op = uint8(data[0]);
        if (op == 0x01 && data.length == 42) {
            return abi.encode(
                swap(_u32(data, 1), data[5] != 0, _u128(data, 6), _u128(data, 22), _u32(data, 38))
            );
        }
        if (op == 0x02 && data.length == 47) {
            return abi.encode(_packedSwap2(data));
        }
        if (op == 0x03 && data.length == 53) {
            (uint256 a0, uint256 a1) = removeLiquidity(_u32(data, 1), _u128(data, 5), _u128(data, 21), _u128(data, 37), 0);
            return abi.encode(a0, a1);
        }
        if (op == 0x04 && data.length == 43) {
            return abi.encode(_packedAdd(data));
        }
        if (op == 0x05 && data.length == 41) {
            return abi.encode(createPool(address(bytes20(data[1:21])), address(bytes20(data[21:41]))));
        }
        revert BadPacked();
    }

    function _packedSwap2(bytes calldata data) private returns (uint256) {
        bool zfo1 = data[5] != 0;
        bool zfo2 = data[10] != 0;
        return swap2(_u32(data, 1), zfo1, _u32(data, 6), zfo2, _u128(data, 11), _u128(data, 27), _u32(data, 43));
    }

    function _packedAdd(bytes calldata data) private lock notExpired(_u32(data, 39)) returns (uint256) {
        uint256 bps = uint16(bytes2(data[37:39]));
        if (bps > 10_000) revert BadPacked();
        uint256 d0 = _u128(data, 5);
        uint256 d1 = _u128(data, 21);
        return _add(_u32(data, 1), d0, d1, (d0 * (10_000 - bps)) / 10_000, (d1 * (10_000 - bps)) / 10_000);
    }

    function _u32(bytes calldata data, uint256 at) private pure returns (uint32) {
        return uint32(bytes4(data[at:at + 4]));
    }

    function _u128(bytes calldata data, uint256 at) private pure returns (uint256) {
        return uint128(bytes16(data[at:at + 16]));
    }

    // ------------------------------------------------------------------
    // Internals
    // ------------------------------------------------------------------

    function _pool(uint32 id) private view returns (Pool storage p) {
        p = pools[id];
        if (p.token0 == address(0)) revert NoPool();
    }

    function _reserves(Pool storage p, bool zeroForOne) private view returns (uint256 rIn, uint256 rOut) {
        (rIn, rOut) = zeroForOne ? (uint256(p.reserve0), uint256(p.reserve1)) : (uint256(p.reserve1), uint256(p.reserve0));
    }

    function _out(uint256 amountIn, uint256 rIn, uint256 rOut) private pure returns (uint256 amountOut) {
        if (amountIn == 0) revert InsufficientAmount();
        if (rIn == 0 || rOut == 0) revert InsufficientLiquidity();
        uint256 inWithFee = amountIn * (10_000 - FEE_BPS);
        amountOut = (inWithFee * rOut) / (rIn * 10_000 + inWithFee);
    }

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
        if (token.code.length == 0) revert TransferFailed();
        (bool ok, bytes memory ret) = token.call(data);
        if (!ok || (ret.length != 0 && (ret.length != 32 || !abi.decode(ret, (bool))))) revert TransferFailed();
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
