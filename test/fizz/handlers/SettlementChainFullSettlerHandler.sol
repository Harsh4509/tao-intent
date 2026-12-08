// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "../Base.sol";
import {Properties} from "../Properties.sol";
import {OnchainCrossChainOrder} from "../../../src/interfaces/external/ERC7683.sol";
import {IFullSettler} from "../../../src/interfaces/IFullSettler.sol";

/// @notice Handles the interaction with SettlementChainFullSettler
abstract contract SettlementChainFullSettlerHandler is Properties {
    function settlementChainFullSettler_open_clamped(
        uint256 amount
    ) public {
        amount = _clampUsdc(actor, amount);
        if (amount == 0) return;
        settlementChainFullSettler_open(_v1Envelope(address(settlementChainFullSettler), actor, amount, DEST_ETHEREUM));
        _rememberV1(address(settlementChainFullSettler), actor, amount, DEST_ETHEREUM);
    }

    function settlementChainFullSettler_open_full() public {
        settlementChainFullSettler_open_clamped(usdc.balanceOf(actor));
    }

    function settlementChainFullSettler_fill_clamped(
        uint256 amount,
        address recipientSeed
    ) public {
        uint256 balance = outputToken.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance);
        address recipient = toActorNotCurrent(recipientSeed);
        (bytes32 orderId, bytes memory originData) =
            _craftV1Fill(address(settlementChainFullSettler), actor, recipient, amount, amount);
        settlementChainFullSettler_fill(orderId, originData, "");
    }

    function settlementChainFullSettler_refund_clamped() public {
        if (!hasTrackedV1[address(settlementChainFullSettler)]) return;
        IFullSettler.OrderData memory data = trackedV1[address(settlementChainFullSettler)];
        if (block.timestamp < data.fillDeadline) vm.warp(data.fillDeadline);
        settlementChainFullSettler_refund(data);
    }

    function settlementChainFullSettler_sendFundsToSettlementChain_clamped(
        uint256 paymentAmount,
        uint256 feeAmount
    ) public {
        (paymentAmount, feeAmount) = _clampSend(address(settlementChainFullSettler), paymentAmount, feeAmount);
        if (paymentAmount + feeAmount == 0) return;
        settlementChainFullSettler_sendFundsToSettlementChain(1, paymentAmount, feeAmount);
    }

    function settlementChainFullSettler_donateERC20(
        uint256 amount
    ) public {
        _donateUsdc(address(settlementChainFullSettler), amount);
    }

    function settlementChainFullSettler_secondary(
        uint8 selector,
        uint256 arg0,
        uint256 arg1,
        address arg2
    ) public {
        selector = uint8(selector % 5);
        if (selector == 0) _settlementChainFullSettler_pause();
        else if (selector == 1) _settlementChainFullSettler_setDestinationSettler(arg0, arg1);
        else if (selector == 2) _settlementChainFullSettler_setProtocolFeeBps(uint16(arg0));
        else if (selector == 3) _settlementChainFullSettler_setRouter(arg2);
        else _settlementChainFullSettler_unpause();
    }

    function settlementChainFullSettler_fill(
        bytes32 orderId,
        bytes memory originData,
        bytes memory fillerData
    ) public payable asActor {
        settlementChainFullSettler.fill{value: msg.value}(orderId, originData, fillerData);
    }

    function settlementChainFullSettler_open(
        OnchainCrossChainOrder memory order
    ) public payable asActor {
        settlementChainFullSettler.open{value: msg.value}(order);
    }

    function settlementChainFullSettler_refund(
        IFullSettler.OrderData memory orderData
    ) public asActor {
        settlementChainFullSettler.refund(orderData);
    }

    function settlementChainFullSettler_sendFundsToSettlementChain(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount
    ) public payable asActor {
        settlementChainFullSettler.sendFundsToSettlementChain{value: msg.value}(bundleId_, paymentAmount, feeAmount);
    }

    function _settlementChainFullSettler_pause() internal {
        vm.prank(admin);
        settlementChainFullSettler.pause();
    }

    function _settlementChainFullSettler_setDestinationSettler(
        uint256 chainId,
        uint256 destinationWord
    ) internal {
        if (chainId == 0) chainId = DEST_ETHEREUM;
        vm.prank(admin);
        settlementChainFullSettler.setDestinationSettler(chainId, bytes32(destinationWord));
    }

    function _settlementChainFullSettler_setProtocolFeeBps(
        uint16 newProtocolFeeBps
    ) internal {
        if (newProtocolFeeBps > 10_000) newProtocolFeeBps = newProtocolFeeBps % 10_001;
        vm.prank(admin);
        settlementChainFullSettler.setProtocolFeeBps(newProtocolFeeBps);
    }

    function _settlementChainFullSettler_setRouter(
        address newRouter
    ) internal {
        if (newRouter == address(0)) newRouter = address(router);
        vm.prank(admin);
        settlementChainFullSettler.setRouter(newRouter);
    }

    function _settlementChainFullSettler_unpause() internal {
        vm.prank(admin);
        settlementChainFullSettler.unpause();
    }
}
