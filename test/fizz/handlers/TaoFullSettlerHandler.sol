// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "../Base.sol";
import {Properties} from "../Properties.sol";
import {OnchainCrossChainOrder} from "../../../src/interfaces/external/ERC7683.sol";
import {IFullSettler} from "../../../src/interfaces/IFullSettler.sol";

/// @notice Handles the interaction with TaoFullSettler
abstract contract TaoFullSettlerHandler is Properties {
    function taoFullSettler_open_clamped(
        uint256 amount
    ) public {
        amount = _clampUsdc(actor, amount);
        if (amount == 0) return;
        taoFullSettler_open(_v1Envelope(address(taoFullSettler), actor, amount, DEST_ETHEREUM));
        _rememberV1(address(taoFullSettler), actor, amount, DEST_ETHEREUM);
    }

    function taoFullSettler_open_full() public {
        taoFullSettler_open_clamped(usdc.balanceOf(actor));
    }

    function taoFullSettler_open_small() public {
        taoFullSettler_open_clamped(1);
    }

    function taoFullSettler_fill_clamped(
        uint256 amount,
        address recipientSeed
    ) public {
        uint256 balance = outputToken.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance);
        address recipient = toActorNotCurrent(recipientSeed);
        (bytes32 orderId, bytes memory originData) =
            _craftV1Fill(address(taoFullSettler), actor, recipient, amount, amount);
        taoFullSettler_fill(orderId, originData, "");
    }

    function taoFullSettler_refund_clamped() public {
        if (!hasTrackedV1[address(taoFullSettler)]) return;
        IFullSettler.OrderData memory data = trackedV1[address(taoFullSettler)];
        if (block.timestamp < data.fillDeadline) vm.warp(data.fillDeadline);
        taoFullSettler_refund(data);
    }

    function taoFullSettler_sendFundsToSettlementChain_clamped(
        uint256 paymentAmount,
        uint256 feeAmount
    ) public {
        (paymentAmount, feeAmount) = _clampSend(address(taoFullSettler), paymentAmount, feeAmount);
        if (paymentAmount + feeAmount == 0) return;
        this.taoFullSettler_sendFundsToSettlementChain{value: 1}(1, paymentAmount, feeAmount);
    }

    function taoFullSettler_donateERC20(
        uint256 amount
    ) public {
        _donateUsdc(address(taoFullSettler), amount);
    }

    function taoFullSettler_donateETH(
        uint256 amount
    ) public {
        _donateEth(address(taoFullSettler), amount);
    }

    function taoFullSettler_secondary(
        uint8 selector,
        uint256 arg0,
        uint256 arg1,
        address arg2
    ) public {
        selector = uint8(selector % 6);
        if (selector == 0) _taoFullSettler_pause();
        else if (selector == 1) _taoFullSettler_setDestinationSettler(arg0, arg1);
        else if (selector == 2) _taoFullSettler_setLzComposeGasLimit(uint128(arg0));
        else if (selector == 3) _taoFullSettler_setProtocolFeeBps(uint16(arg0));
        else if (selector == 4) _taoFullSettler_setRouter(arg2);
        else _taoFullSettler_unpause();
    }

    function taoFullSettler_fill(
        bytes32 orderId,
        bytes memory originData,
        bytes memory fillerData
    ) public payable asActor {
        taoFullSettler.fill{value: msg.value}(orderId, originData, fillerData);
    }

    function taoFullSettler_open(
        OnchainCrossChainOrder memory order
    ) public payable asActor {
        taoFullSettler.open{value: msg.value}(order);
    }

    function taoFullSettler_refund(
        IFullSettler.OrderData memory orderData
    ) public asActor {
        taoFullSettler.refund(orderData);
    }

    function taoFullSettler_sendFundsToSettlementChain(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount
    ) public payable asActor {
        taoFullSettler.sendFundsToSettlementChain{value: msg.value}(bundleId_, paymentAmount, feeAmount);
    }

    function _taoFullSettler_pause() internal {
        vm.prank(admin);
        taoFullSettler.pause();
    }

    function _taoFullSettler_setDestinationSettler(
        uint256 chainId,
        uint256 destinationWord
    ) internal {
        if (chainId == 0) chainId = DEST_ETHEREUM;
        vm.prank(admin);
        taoFullSettler.setDestinationSettler(chainId, bytes32(destinationWord));
    }

    function _taoFullSettler_setLzComposeGasLimit(
        uint128 newLzComposeGasLimit
    ) internal {
        if (newLzComposeGasLimit == 0) newLzComposeGasLimit = 1;
        vm.prank(admin);
        taoFullSettler.setLzComposeGasLimit(newLzComposeGasLimit);
    }

    function _taoFullSettler_setProtocolFeeBps(
        uint16 newProtocolFeeBps
    ) internal {
        if (newProtocolFeeBps > 10_000) newProtocolFeeBps = newProtocolFeeBps % 10_001;
        vm.prank(admin);
        taoFullSettler.setProtocolFeeBps(newProtocolFeeBps);
    }

    function _taoFullSettler_setRouter(
        address newRouter
    ) internal {
        if (newRouter == address(0)) newRouter = address(router);
        vm.prank(admin);
        taoFullSettler.setRouter(newRouter);
    }

    function _taoFullSettler_unpause() internal {
        vm.prank(admin);
        taoFullSettler.unpause();
    }
}
