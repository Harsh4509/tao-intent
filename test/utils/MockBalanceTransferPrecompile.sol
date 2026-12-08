// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @notice Test-only balance-transfer precompile mock used via vm.etch at 0x...0800.
contract MockBalanceTransferPrecompile {
    bytes32 public lastDestination;
    uint256 public lastValue;

    receive() external payable {}

    function transfer(
        bytes32 data
    ) external payable {
        lastDestination = data;
        lastValue = msg.value;
    }
}
