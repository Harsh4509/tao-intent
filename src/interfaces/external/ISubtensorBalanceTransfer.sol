// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.0;

// Full interface: https://github.com/opentensor/subtensor/blob/main/precompiles/src/solidity/balanceTransfer.sol

address constant ISUBTENSOR_BALANCE_TRANSFER_ADDRESS = 0x0000000000000000000000000000000000000800;

/// @title ISubtensorBalanceTransfer
/// @notice Transfers native TAO from the caller's EVM balance to a Substrate AccountId32 free balance.
interface ISubtensorBalanceTransfer {
    /// @param data 32-byte Substrate account ID (public key decoded from SS58).
    function transfer(
        bytes32 data
    ) external payable;
}
