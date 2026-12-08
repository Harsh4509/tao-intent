// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {IFullSettlerV2} from "../../src/interfaces/IFullSettlerV2.sol";
import {TaoFullSettler} from "../../src/contracts/bridge-specific-settlers/TaoFullSettler.sol";

/**
 * @title StructAbiHelper
 * @notice Registry-export helper: never deployed. Its compiled ABI is the machine-readable
 *         source for the exact tuple layouts off-chain consumers must ABI-encode/decode
 *         (`registry/contracts/structs.json`). Changing a struct changes this ABI, which
 *         forces a registry regeneration via the CI freshness gate.
 */
contract StructAbiHelper {
    function inputOrderData(
        IFullSettler.InputOrderData calldata data
    ) external pure returns (bytes32) {
        return keccak256(abi.encode(data));
    }

    function orderData(
        IFullSettler.OrderData calldata data
    ) external pure returns (bytes32) {
        return keccak256(abi.encode(data));
    }

    function swapData(
        IFullSettler.SwapData calldata data
    ) external pure returns (bytes32) {
        return keccak256(abi.encode(data));
    }

    function subtensorData(
        TaoFullSettler.SubtensorData calldata data
    ) external pure returns (bytes32) {
        return keccak256(abi.encode(data));
    }

    function inputOrderDataV2(
        IFullSettlerV2.InputOrderData calldata data
    ) external pure returns (bytes32) {
        return keccak256(abi.encode(data));
    }

    function orderDataV2(
        IFullSettlerV2.OrderData calldata data
    ) external pure returns (bytes32) {
        return keccak256(abi.encode(data));
    }
}
