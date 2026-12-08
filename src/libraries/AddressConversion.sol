// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @title AddressToBytes32
/// @notice Using library for address type to enable .toBytes32() syntax
library AddressToBytes32 {
    /// @notice Converts an address to bytes32
    /// @param addr The address to convert
    /// @return The bytes32 representation of the address
    function toBytes32(
        address addr
    ) internal pure returns (bytes32) {
        return bytes32(uint256(uint160(addr)));
    }

    /// @notice Converts bytes32 to an address
    /// @param b The bytes32 value to convert
    /// @return The address representation
    function toAddress(
        bytes32 b
    ) internal pure returns (address) {
        return address(uint160(uint256(b)));
    }
}
