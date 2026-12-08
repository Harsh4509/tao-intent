// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {LayerZeroFullSettler} from "../../src/contracts/bridge-specific-settlers/LayerZeroFullSettler.sol";

/// @notice Helper contract that reverts on receive to test refund failure
contract RevertingReceiver {
    LayerZeroFullSettler public immutable i_settler;
    uint256 public immutable i_sendAmount;

    constructor(
        address _settler,
        uint256 _sendAmount
    ) {
        i_settler = LayerZeroFullSettler(payable(_settler));
        i_sendAmount = _sendAmount;
    }

    /// @notice Calls sendFundsToSettlementChain on the settler
    /// @dev This contract will receive the refund, but receive() reverts, causing the refund to fail
    function callSendFundsToSettlementChain() external payable {
        i_settler.sendFundsToSettlementChain{value: msg.value}(1, i_sendAmount, 0);
    }

    /// @notice Reverts when receiving ETH, causing refund to fail
    receive() external payable {
        revert("Refund rejected");
    }
}
