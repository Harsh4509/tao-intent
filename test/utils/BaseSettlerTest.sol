// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";

import {FullSettler} from "../../src/contracts/FullSettler.sol";
import {OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";

/// @notice Base test for FullSettler tests. Provides _increaseBalanceEscrowed.
abstract contract BaseSettlerTest is Test {
    /// @notice Increase balanceEscrowed by opening a minimal order.
    function _increaseBalanceEscrowed(
        uint256 amount,
        address settler,
        MockUSDC token,
        address user,
        uint256 destinationChainId,
        address outputToken
    ) internal {
        vm.startPrank(user);
        token.mint(user, amount);
        token.approve(settler, amount);

        IFullSettler.InputOrderData memory inputOrderData = IFullSettler.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            poolFee: 0,
            inputAmountToSwapFrom: 0,
            swapDeadline: 0,
            inputToken: address(token),
            inputAmount: amount,
            outputToken: outputToken,
            outputAmount: amount,
            destinationChainId: destinationChainId,
            recipient: bytes32(uint256(uint160(user))),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: user
        });

        bytes32 typeHash = FullSettler(payable(settler)).ONCHAIN_ORDER_DATA_TYPEHASH();
        OnchainCrossChainOrder memory order = OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 days),
            orderDataType: typeHash,
            orderData: abi.encode(inputOrderData)
        });

        FullSettler(payable(settler)).open(order);
        vm.stopPrank();
    }
}
