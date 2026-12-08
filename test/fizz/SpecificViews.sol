// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

/// @notice Read-only surface of a FullSettlerV2 used by the specific properties.
interface ISpLedger {
    function balanceSameChain(
        address token
    ) external view returns (uint256);
    function pendingSameChainFees(
        address token
    ) external view returns (uint256);
    function balanceSameChainFees(
        address token
    ) external view returns (uint256);
    function orderStatus(
        bytes32 orderId
    ) external view returns (uint8);
    function orderFee(
        bytes32 orderId
    ) external view returns (uint256);
    function fillRecords(
        bytes32 orderId
    ) external view returns (bytes32);
}
