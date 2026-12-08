// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

// --------------------------------- INTERNAL -----------------------------------
import {IFullSettler} from "../interfaces/IFullSettler.sol";

/// @title SettlerCommonLib
/// @notice Common library functions shared between settler contracts
library SettlerCommonLib {
    /// @notice Computes the order identifier from order data.
    /// @dev Uses abi.encode to correctly handle the dynamic `subtensorData` bytes field.
    ///      A raw fixed-length memory hash cannot be used because dynamic types store a
    ///      memory pointer in the struct slot, not the actual content.
    /// @param order The order data (includes destinationSettler)
    /// @return The computed order identifier
    function orderIdentifier(
        IFullSettler.OrderData memory order
    ) internal pure returns (bytes32) {
        return keccak256(abi.encode(order));
    }

    /// @notice Computes the fill record hash for a given solver and timestamp
    /// @param solver The address of the solver
    /// @param timestamp_ The timestamp when the fill occurred
    /// @return recordHash The computed hash used to track fills
    function fillRecordHash(
        address solver,
        uint32 timestamp_
    ) internal pure returns (bytes32 recordHash) {
        assembly {
            mstore(0x00, solver)
            mstore(0x20, timestamp_)
            recordHash := keccak256(0x00, 0x40)
        }
    }
}
