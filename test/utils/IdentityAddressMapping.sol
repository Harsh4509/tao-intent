// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/// @dev Etch at `0x80C` so constructors can resolve `mappedColdkey` before per-address mockCalls.
contract IdentityAddressMapping {
    function addressMapping(
        address account
    ) external pure returns (bytes32) {
        return bytes32(uint256(uint160(account)));
    }
}
