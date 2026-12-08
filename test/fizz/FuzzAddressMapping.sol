// SPDX-License-Identifier: MIT
pragma solidity ^0.8.30;

/// @dev Runtime stand-in for the Subtensor address-mapping precompile. The coldkey is an
/// immutable so it survives `etch`, which copies code and not storage.
contract FuzzAddressMapping {
    bytes32 internal immutable coldkey;

    constructor(
        bytes32 coldkey_
    ) {
        coldkey = coldkey_;
    }

    function addressMapping(
        address
    ) external view returns (bytes32) {
        return coldkey;
    }
}
