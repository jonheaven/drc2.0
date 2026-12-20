// SPDX-License-Identifier: MIT
pragma solidity 0.8.28;

/// @title PackedCalls: decoders for DRC2.0 packed calls (PACKED.md).
/// @notice A packed call is `op ‖ fields`, small enough for one Express OP_RETURN.
/// Numbers are minimal LEB128; token amounts are decimal (m × 10^e). Every value has
/// exactly one valid encoding: anything else reverts with `BadPacked`.
library PackedCalls {
    error BadPacked();
    error Unguarded();

    /// @dev `amount` mantissas: anything whose value fits 128 bits.
    uint256 internal constant AMOUNT = type(uint128).max;
    /// @dev `floor` mantissas: at most 6 significant digits.
    uint256 internal constant FLOOR = 999_999;

    /// @notice Unsigned LEB128 at `at`, minimal, below 2^bits (bits ≤ 133).
    function readUint(bytes calldata d, uint256 at, uint256 bits) internal pure returns (uint256 v, uint256 next) {
        uint256 shift;
        while (true) {
            if (at >= d.length) revert BadPacked();
            uint256 b = uint8(d[at]);
            at++;
            v |= (b & 0x7f) << shift;
            if (b < 0x80) {
                // A last byte of 0x00 after others adds nothing: not minimal.
                if (b == 0 && shift != 0) revert BadPacked();
                break;
            }
            shift += 7;
            if (shift >= bits) revert BadPacked();
        }
        if (v >> bits != 0) revert BadPacked();
        return (v, at);
    }

    /// @notice Decimal number at `at`: x = m × 32 + e, value = m × 10^e (PACKED.md §3).
    function readDecimal(bytes calldata d, uint256 at, uint256 maxMantissa) internal pure returns (uint256 v, uint256 next) {
        uint256 x;
        (x, next) = readUint(d, at, 133);
        uint256 m = x >> 5;
        uint256 e = x & 31;
        if (m == 0) {
            if (e != 0) revert BadPacked();
            return (0, next);
        }
        if (m > maxMantissa || (m % 10 == 0 && e != 31)) revert BadPacked();
        // m < 2^128 and 10^31 < 2^104, so this cannot overflow.
        v = m * 10 ** e;
        if (v > type(uint128).max) revert BadPacked();
    }

    function readBool(bytes calldata d, uint256 at) internal pure returns (bool v, uint256 next) {
        if (at >= d.length) revert BadPacked();
        uint8 b = uint8(d[at]);
        if (b > 1) revert BadPacked();
        return (b == 1, at + 1);
    }

    function readAddress(bytes calldata d, uint256 at) internal pure returns (address v, uint256 next) {
        if (at + 20 > d.length) revert BadPacked();
        return (address(bytes20(d[at:at + 20])), at + 20);
    }

    function readBytes32(bytes calldata d, uint256 at) internal pure returns (bytes32 v, uint256 next) {
        if (at + 32 > d.length) revert BadPacked();
        return (bytes32(d[at:at + 32]), at + 32);
    }

    /// @notice The call must end exactly here.
    function done(bytes calldata d, uint256 at) internal pure {
        if (at != d.length) revert BadPacked();
    }
}
