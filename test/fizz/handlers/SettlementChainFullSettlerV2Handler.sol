// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "../Base.sol";
import {Properties} from "../Properties.sol";
import {GaslessCrossChainOrder, OnchainCrossChainOrder} from "../../../src/interfaces/external/ERC7683.sol";
import {IFullSettlerV2} from "../../../src/interfaces/IFullSettlerV2.sol";
import {ISpLedger} from "../SpecificViews.sol";

/// @notice Handles the interaction with SettlementChainFullSettlerV2
/// @dev Same surface as OftFullSettlerV2. The bridge is local: it transfers USDC to the root
///      and calls `fundsReceived`, so `sendFundsToSettlementChain` takes no native value.
abstract contract SettlementChainFullSettlerV2Handler is Properties {
    // ――――――――――――――――――――――――― Clamped ――――――――――――――――――――――――――

    function settlementChainFullSettlerV2_open_clamped(
        uint256 amount
    ) public {
        amount = _clampUsdc(actor, amount);
        if (amount == 0) return;
        settlementChainFullSettlerV2_open(
            _v2Envelope(address(settlementChainFullSettlerV2), actor, amount, DEST_ETHEREUM)
        );
        _rememberV2(address(settlementChainFullSettlerV2), actor, amount, DEST_ETHEREUM);
    }

    function settlementChainFullSettlerV2_open_full() public {
        settlementChainFullSettlerV2_open_clamped(usdc.balanceOf(actor));
    }

    /// @notice Native-input open (wrap + router swap to USDC). `zero` sends a zero native amount.
    function settlementChainFullSettlerV2_openNative_clamped(
        uint256 amount,
        bool zero
    ) public {
        amount = zero ? 0 : clampBetween(amount, 1, 10 ether);
        if (amount > actor.balance) return;
        if (zero) {
            // SP-01: zero native input must revert (called directly so the assertion is not swallowed)
            bool succeeded;
            OnchainCrossChainOrder memory zeroOrder = _v2NativeEnvelope(address(settlementChainFullSettlerV2), actor, 0);
            vm.prank(actor);
            try settlementChainFullSettlerV2.open(zeroOrder) {
                succeeded = true;
            } catch {}
            property_zeroInputOpenReverts(succeeded);
            return;
        }
        this.settlementChainFullSettlerV2_open{value: amount}(
            _v2NativeEnvelope(address(settlementChainFullSettlerV2), actor, amount)
        );
    }

    function settlementChainFullSettlerV2_open_small() public {
        settlementChainFullSettlerV2_open_clamped(1);
    }

    function settlementChainFullSettlerV2_openFor_clamped(
        uint256 amount,
        address relayerSeed
    ) public {
        amount = _clampUsdc(actor, amount);
        if (amount == 0) return;
        address user = actor;
        (GaslessCrossChainOrder memory order, bytes memory signature) =
            _gaslessOrder(address(settlementChainFullSettlerV2), user, amount);
        actor = toActorNotCurrent(relayerSeed);
        settlementChainFullSettlerV2_openFor(order, signature, "");
        actor = user;
        _rememberV2(address(settlementChainFullSettlerV2), user, amount, DEST_ETHEREUM);
        trackedV2[address(settlementChainFullSettlerV2)].nonce = settlementChainFullSettlerV2.userNonce(user) - 1;
    }

    function settlementChainFullSettlerV2_fill_clamped(
        uint256 amount,
        address recipientSeed
    ) public {
        uint256 balance = outputToken.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance);
        address recipient = toActorNotCurrent(recipientSeed);
        (bytes32 orderId, bytes memory originData, bytes memory fillerData) =
            _craftV2Fill(address(settlementChainFullSettlerV2), actor, recipient, amount, amount);
        settlementChainFullSettlerV2_fill(orderId, originData, fillerData);
    }

    function settlementChainFullSettlerV2_refund_clamped() public {
        if (!hasTrackedV2[address(settlementChainFullSettlerV2)]) return;
        IFullSettlerV2.OrderData memory data = trackedV2[address(settlementChainFullSettlerV2)];
        if (block.timestamp < data.fillDeadline) vm.warp(data.fillDeadline);
        settlementChainFullSettlerV2_refund(data);
    }

    function settlementChainFullSettlerV2_sendFundsToSettlementChain_clamped(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount
    ) public {
        (paymentAmount, feeAmount) = _clampSend(address(settlementChainFullSettlerV2), paymentAmount, feeAmount);
        if (paymentAmount + feeAmount == 0) return;
        settlementChainFullSettlerV2_sendFundsToSettlementChain(bundleId_, paymentAmount, feeAmount);
    }

    function settlementChainFullSettlerV2_sendFunds_full(
        uint256 bundleId_
    ) public {
        settlementChainFullSettlerV2_sendFundsToSettlementChain_clamped(bundleId_, type(uint256).max, type(uint256).max);
    }

    function settlementChainFullSettlerV2_donateERC20(
        uint256 amount
    ) public {
        _donateUsdc(address(settlementChainFullSettlerV2), amount);
    }

    function settlementChainFullSettlerV2_secondary(
        uint8 selector,
        uint256 arg0,
        uint256 arg1,
        address arg2,
        address arg3
    ) public {
        selector = uint8(selector % 7);
        if (selector == 0) _settlementChainFullSettlerV2_pause();
        else if (selector == 1) _settlementChainFullSettlerV2_setDestinationSettler(arg0, arg1);
        else if (selector == 2) _settlementChainFullSettlerV2_setLzComposeGasLimit(uint128(arg0));
        else if (selector == 3) _settlementChainFullSettlerV2_setProtocolFeeBps(uint16(arg0));
        else if (selector == 4) _settlementChainFullSettlerV2_setRouter(arg2);
        else if (selector == 5) _settlementChainFullSettlerV2_unpause();
        else _settlementChainFullSettlerV2_withdrawSameChainFees(arg2, arg3, arg0);
    }

    // ―――――――――――――――――――――――― Unclamped ―――――――――――――――――――――――――

    function settlementChainFullSettlerV2_fill(
        bytes32 orderId,
        bytes memory originData,
        bytes memory fillerData
    ) public payable asActor {
        IFullSettlerV2.OrderData memory o = abi.decode(originData, (IFullSettlerV2.OrderData));
        bool sameChain = o.originChainId == o.destinationChainId;
        address payTo = sameChain ? abi.decode(fillerData, (IFullSettlerV2.FillData)).payTo : actor;
        uint256 statusBefore = ISpLedger(address(settlementChainFullSettlerV2)).orderStatus(orderId);
        uint256 feeBefore = ISpLedger(address(settlementChainFullSettlerV2)).orderFee(orderId);
        SpSnap memory b = _spSnap(address(settlementChainFullSettlerV2), o.inputToken, payTo, o.user);
        settlementChainFullSettlerV2.fill{value: msg.value}(orderId, originData, fillerData);
        SpSnap memory a = _spSnap(address(settlementChainFullSettlerV2), o.inputToken, payTo, o.user);
        if (!sameChain) {
            property_crossChainFillLeavesOriginUntouched(
                address(settlementChainFullSettlerV2), orderId, statusBefore, feeBefore, b, a
            );
        } else if (statusBefore == 1) {
            property_sameChainFillExact(address(settlementChainFullSettlerV2), o, orderId, feeBefore, b, a);
        }
        // SP-14: the same order cannot be filled twice
        bool again;
        try settlementChainFullSettlerV2.fill{value: msg.value}(orderId, originData, fillerData) {
            again = true;
        } catch {}
        property_fillRefundExclusive(again);
    }

    function settlementChainFullSettlerV2_open(
        OnchainCrossChainOrder memory order
    ) public payable asActor {
        SpSnap memory b = _spOpenBefore(address(settlementChainFullSettlerV2), order.orderData, false);
        settlementChainFullSettlerV2.open{value: msg.value}(order);
        _spCheckOpen(address(settlementChainFullSettlerV2), order.orderData, msg.value, false, b);
    }

    function settlementChainFullSettlerV2_openFor(
        GaslessCrossChainOrder memory order,
        bytes memory signature,
        bytes memory originFillerData
    ) public asActor {
        SpSnap memory b = _spOpenBefore(address(settlementChainFullSettlerV2), order.orderData, true);
        settlementChainFullSettlerV2.openFor(order, signature, originFillerData);
        _spCheckOpen(address(settlementChainFullSettlerV2), order.orderData, 0, true, b);
    }

    function settlementChainFullSettlerV2_refund(
        IFullSettlerV2.OrderData memory orderData
    ) public asActor {
        bytes32 id = keccak256(abi.encode(orderData));
        uint256 feeBefore = ISpLedger(address(settlementChainFullSettlerV2)).orderFee(id);
        SpSnap memory b =
            _spSnap(address(settlementChainFullSettlerV2), orderData.inputToken, orderData.refundTo, orderData.user);
        settlementChainFullSettlerV2.refund(orderData);
        SpSnap memory a =
            _spSnap(address(settlementChainFullSettlerV2), orderData.inputToken, orderData.refundTo, orderData.user);
        property_refundExact(address(settlementChainFullSettlerV2), orderData, id, feeBefore, b, a);
        // SP-14: a second refund of the same order must revert
        bool again;
        try settlementChainFullSettlerV2.refund(orderData) {
            again = true;
        } catch {}
        property_fillRefundExclusive(again);
    }

    function settlementChainFullSettlerV2_sendFundsToSettlementChain(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount
    ) public payable asActor {
        SpSnap memory b = _spSnap(
            address(settlementChainFullSettlerV2),
            address(usdc),
            address(settlementChainFullSettlerV2),
            address(settlementChainFullSettlerV2)
        );
        SpRoot memory rb = _spRoot();
        settlementChainFullSettlerV2.sendFundsToSettlementChain{value: msg.value}(bundleId_, paymentAmount, feeAmount);
        property_sendFundsExact(
            paymentAmount,
            feeAmount,
            b,
            _spSnap(
                address(settlementChainFullSettlerV2),
                address(usdc),
                address(settlementChainFullSettlerV2),
                address(settlementChainFullSettlerV2)
            )
        );
        property_localBridgeCreditsRoot(paymentAmount, feeAmount, rb, _spRoot());
        // SP-11: an identical second send in the same timestamp must revert
        bool again;
        try settlementChainFullSettlerV2.sendFundsToSettlementChain{value: msg.value}(
            bundleId_, paymentAmount, feeAmount
        ) {
            again = true;
        } catch {}
        property_duplicateSendAtomic(again);
    }

    function _settlementChainFullSettlerV2_pause() internal {
        vm.prank(admin);
        settlementChainFullSettlerV2.pause();
    }

    function _settlementChainFullSettlerV2_setDestinationSettler(
        uint256 chainId,
        uint256 destinationWord
    ) internal {
        if (chainId == 0) chainId = DEST_ETHEREUM;
        vm.prank(admin);
        settlementChainFullSettlerV2.setDestinationSettler(chainId, bytes32(destinationWord));
    }

    function _settlementChainFullSettlerV2_setLzComposeGasLimit(
        uint128 newLzComposeGasLimit
    ) internal {
        if (newLzComposeGasLimit == 0) newLzComposeGasLimit = 1;
        vm.prank(admin);
        settlementChainFullSettlerV2.setLzComposeGasLimit(newLzComposeGasLimit);
    }

    function _settlementChainFullSettlerV2_setProtocolFeeBps(
        uint16 newProtocolFeeBps
    ) internal {
        if (newProtocolFeeBps > 10_000) newProtocolFeeBps = newProtocolFeeBps % 10_001;
        vm.prank(admin);
        settlementChainFullSettlerV2.setProtocolFeeBps(newProtocolFeeBps);
    }

    function _settlementChainFullSettlerV2_setRouter(
        address newRouter
    ) internal {
        if (newRouter == address(0)) newRouter = address(router);
        vm.prank(admin);
        settlementChainFullSettlerV2.setRouter(newRouter);
    }

    function _settlementChainFullSettlerV2_unpause() internal {
        vm.prank(admin);
        settlementChainFullSettlerV2.unpause();
    }

    function _settlementChainFullSettlerV2_withdrawSameChainFees(
        address token,
        address to,
        uint256 amount
    ) internal {
        if (token == address(0)) token = address(usdc);
        uint256 bucket = settlementChainFullSettlerV2.balanceSameChainFees(token);
        if (bucket == 0 || to == address(0) || to == address(settlementChainFullSettlerV2)) return;
        amount = clampBetween(amount, 1, bucket);
        SpSnap memory b = _spSnap(address(settlementChainFullSettlerV2), token, to, to);
        vm.prank(admin);
        settlementChainFullSettlerV2.withdrawSameChainFees(token, to, amount);
        property_withdrawSameChainFeesExact(
            amount,
            to,
            address(settlementChainFullSettlerV2),
            b,
            _spSnap(address(settlementChainFullSettlerV2), token, to, to)
        );
    }
}
