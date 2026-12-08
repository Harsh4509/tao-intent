// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "../Base.sol";
import {Properties} from "../Properties.sol";
import {GaslessCrossChainOrder, OnchainCrossChainOrder} from "../../../src/interfaces/external/ERC7683.sol";
import {IFullSettlerV2} from "../../../src/interfaces/IFullSettlerV2.sol";
import {ISpLedger} from "../SpecificViews.sol";

/// @notice Handles the interaction with OftFullSettlerV2
abstract contract OftFullSettlerV2Handler is Properties {
    // ――――――――――――――――――――――――― Clamped ――――――――――――――――――――――――――

    function oftFullSettlerV2_open_clamped(
        uint256 amount
    ) public {
        amount = _clampUsdc(actor, amount);
        if (amount == 0) return;
        oftFullSettlerV2_open(_v2Envelope(address(oftFullSettlerV2), actor, amount, DEST_ETHEREUM));
        _rememberV2(address(oftFullSettlerV2), actor, amount, DEST_ETHEREUM);
    }

    function oftFullSettlerV2_open_full() public {
        oftFullSettlerV2_open_clamped(usdc.balanceOf(actor));
    }

    /// @notice Same-chain sell: escrow wstTao (whole or partial units) for a USDC output on this chain.
    /// @param partialUnit when true the wst amount is not a multiple of 1e9 (sub-unit escrow).
    function oftFullSettlerV2_openSameChain_clamped(
        uint256 unitsSeed,
        uint256 usdcOutSeed,
        bool partialUnit
    ) public {
        uint256 wstAmount = clampBetween(unitsSeed, 1, 1000) * RAO;
        if (partialUnit) wstAmount += usdcOutSeed % RAO;
        if (wstAmount > wstTao.balanceOf(actor)) return;
        uint256 usdcOut = clampBetween(usdcOutSeed, 1, 1000e6);
        (OnchainCrossChainOrder memory order, IFullSettlerV2.OrderData memory tracked) =
            _v2SameChainEnvelope(address(oftFullSettlerV2), actor, wstAmount, usdcOut);
        oftFullSettlerV2_open(order);
        tracked.nonce = oftFullSettlerV2.orderNonce(); // same convention as _rememberV2 (read after open)
        trackedSameChain[address(oftFullSettlerV2)] = tracked;
        hasTrackedSameChain[address(oftFullSettlerV2)] = true;
        trackedV2[address(oftFullSettlerV2)] = tracked;
        hasTrackedV2[address(oftFullSettlerV2)] = true;
    }

    /// @notice Same-chain fill of the last same-chain order: solver pays USDC, `payTo` gets the escrowed wst.
    function oftFullSettlerV2_fillSameChain_clamped(
        address payToSeed
    ) public {
        if (!hasTrackedSameChain[address(oftFullSettlerV2)]) return;
        IFullSettlerV2.OrderData memory order = trackedSameChain[address(oftFullSettlerV2)];
        if (usdc.balanceOf(actor) < order.outputAmount) return;
        address payTo = toActor(payToSeed);
        bytes memory originData = abi.encode(order);
        oftFullSettlerV2_fill(
            keccak256(originData), originData, abi.encode(IFullSettlerV2.FillData({payTo: payTo, swapData: ""}))
        );
    }

    /// @notice Native-input open (wrap + router swap to USDC). `zero` sends a zero native amount.
    function oftFullSettlerV2_openNative_clamped(
        uint256 amount,
        bool zero
    ) public {
        amount = zero ? 0 : clampBetween(amount, 1, 10 ether);
        if (amount > actor.balance) return;
        if (zero) {
            // SP-01: zero native input must revert (called directly so the assertion is not swallowed)
            bool succeeded;
            OnchainCrossChainOrder memory zeroOrder = _v2NativeEnvelope(address(oftFullSettlerV2), actor, 0);
            vm.prank(actor);
            try oftFullSettlerV2.open(zeroOrder) {
                succeeded = true;
            } catch {}
            property_zeroInputOpenReverts(succeeded);
            return;
        }
        this.oftFullSettlerV2_open{value: amount}(_v2NativeEnvelope(address(oftFullSettlerV2), actor, amount));
    }

    function oftFullSettlerV2_open_small() public {
        oftFullSettlerV2_open_clamped(1);
    }

    function oftFullSettlerV2_openFor_clamped(
        uint256 amount,
        address relayerSeed
    ) public {
        amount = _clampUsdc(actor, amount);
        if (amount == 0) return;
        address user = actor;
        (GaslessCrossChainOrder memory order, bytes memory signature) =
            _gaslessOrder(address(oftFullSettlerV2), user, amount);
        actor = toActorNotCurrent(relayerSeed);
        oftFullSettlerV2_openFor(order, signature, "");
        actor = user;
        _rememberV2(address(oftFullSettlerV2), user, amount, DEST_ETHEREUM);
        trackedV2[address(oftFullSettlerV2)].nonce = oftFullSettlerV2.userNonce(user) - 1;
    }

    function oftFullSettlerV2_fill_clamped(
        uint256 amount,
        address recipientSeed
    ) public {
        uint256 balance = outputToken.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance);
        address recipient = toActorNotCurrent(recipientSeed);
        (bytes32 orderId, bytes memory originData, bytes memory fillerData) =
            _craftV2Fill(address(oftFullSettlerV2), actor, recipient, amount, amount);
        oftFullSettlerV2_fill(orderId, originData, fillerData);
    }

    function oftFullSettlerV2_refund_clamped() public {
        if (!hasTrackedV2[address(oftFullSettlerV2)]) return;
        IFullSettlerV2.OrderData memory data = trackedV2[address(oftFullSettlerV2)];
        if (block.timestamp < data.fillDeadline) vm.warp(data.fillDeadline);
        oftFullSettlerV2_refund(data);
    }

    function oftFullSettlerV2_sendFundsToSettlementChain_clamped(
        uint256 paymentAmount,
        uint256 feeAmount
    ) public {
        (paymentAmount, feeAmount) = _clampSend(address(oftFullSettlerV2), paymentAmount, feeAmount);
        if (paymentAmount + feeAmount == 0) return;
        this.oftFullSettlerV2_sendFundsToSettlementChain{value: 1}(1, paymentAmount, feeAmount);
    }

    function oftFullSettlerV2_sendFunds_full() public {
        oftFullSettlerV2_sendFundsToSettlementChain_clamped(type(uint256).max, type(uint256).max);
    }

    function oftFullSettlerV2_donateERC20(
        uint256 amount
    ) public {
        _donateUsdc(address(oftFullSettlerV2), amount);
    }

    function oftFullSettlerV2_donateETH(
        uint256 amount
    ) public {
        _donateEth(address(oftFullSettlerV2), amount);
    }

    function oftFullSettlerV2_secondary(
        uint8 selector,
        uint256 arg0,
        uint256 arg1,
        address arg2,
        address arg3
    ) public {
        selector = uint8(selector % 7);
        if (selector == 0) _oftFullSettlerV2_pause();
        else if (selector == 1) _oftFullSettlerV2_setDestinationSettler(arg0, arg1);
        else if (selector == 2) _oftFullSettlerV2_setLzComposeGasLimit(uint128(arg0));
        else if (selector == 3) _oftFullSettlerV2_setProtocolFeeBps(uint16(arg0));
        else if (selector == 4) _oftFullSettlerV2_setRouter(arg2);
        else if (selector == 5) _oftFullSettlerV2_unpause();
        else _oftFullSettlerV2_withdrawSameChainFees(arg2, arg3, arg0);
    }

    // ―――――――――――――――――――――――― Unclamped ―――――――――――――――――――――――――

    function oftFullSettlerV2_fill(
        bytes32 orderId,
        bytes memory originData,
        bytes memory fillerData
    ) public payable asActor {
        IFullSettlerV2.OrderData memory o = abi.decode(originData, (IFullSettlerV2.OrderData));
        bool sameChain = o.originChainId == o.destinationChainId;
        address payTo = sameChain ? abi.decode(fillerData, (IFullSettlerV2.FillData)).payTo : actor;
        uint256 statusBefore = ISpLedger(address(oftFullSettlerV2)).orderStatus(orderId);
        uint256 feeBefore = ISpLedger(address(oftFullSettlerV2)).orderFee(orderId);
        SpSnap memory b = _spSnap(address(oftFullSettlerV2), o.inputToken, payTo, o.user);
        oftFullSettlerV2.fill{value: msg.value}(orderId, originData, fillerData);
        SpSnap memory a = _spSnap(address(oftFullSettlerV2), o.inputToken, payTo, o.user);
        if (!sameChain) {
            property_crossChainFillLeavesOriginUntouched(
                address(oftFullSettlerV2), orderId, statusBefore, feeBefore, b, a
            );
        } else if (statusBefore == 1) {
            property_sameChainFillExact(address(oftFullSettlerV2), o, orderId, feeBefore, b, a);
        }
        // SP-14: the same order cannot be filled twice
        bool again;
        try oftFullSettlerV2.fill{value: msg.value}(orderId, originData, fillerData) {
            again = true;
        } catch {}
        property_fillRefundExclusive(again);
    }

    function oftFullSettlerV2_open(
        OnchainCrossChainOrder memory order
    ) public payable asActor {
        SpSnap memory b = _spOpenBefore(address(oftFullSettlerV2), order.orderData, false);
        oftFullSettlerV2.open{value: msg.value}(order);
        _spCheckOpen(address(oftFullSettlerV2), order.orderData, msg.value, false, b);
    }

    function oftFullSettlerV2_openFor(
        GaslessCrossChainOrder memory order,
        bytes memory signature,
        bytes memory originFillerData
    ) public asActor {
        SpSnap memory b = _spOpenBefore(address(oftFullSettlerV2), order.orderData, true);
        oftFullSettlerV2.openFor(order, signature, originFillerData);
        _spCheckOpen(address(oftFullSettlerV2), order.orderData, 0, true, b);
    }

    function oftFullSettlerV2_refund(
        IFullSettlerV2.OrderData memory orderData
    ) public asActor {
        bytes32 id = keccak256(abi.encode(orderData));
        uint256 feeBefore = ISpLedger(address(oftFullSettlerV2)).orderFee(id);
        SpSnap memory b = _spSnap(address(oftFullSettlerV2), orderData.inputToken, orderData.refundTo, orderData.user);
        oftFullSettlerV2.refund(orderData);
        SpSnap memory a = _spSnap(address(oftFullSettlerV2), orderData.inputToken, orderData.refundTo, orderData.user);
        property_refundExact(address(oftFullSettlerV2), orderData, id, feeBefore, b, a);
        // SP-14: a second refund of the same order must revert
        bool again;
        try oftFullSettlerV2.refund(orderData) {
            again = true;
        } catch {}
        property_fillRefundExclusive(again);
    }

    function oftFullSettlerV2_sendFundsToSettlementChain(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount
    ) public payable asActor {
        SpSnap memory b =
            _spSnap(address(oftFullSettlerV2), address(usdc), address(oftFullSettlerV2), address(oftFullSettlerV2));
        uint256 sgBefore = usdc.balanceOf(address(stargate));
        oftFullSettlerV2.sendFundsToSettlementChain{value: msg.value}(bundleId_, paymentAmount, feeAmount);
        property_sendFundsExact(
            paymentAmount,
            feeAmount,
            b,
            _spSnap(address(oftFullSettlerV2), address(usdc), address(oftFullSettlerV2), address(oftFullSettlerV2))
        );
        property_stargateEgressAndAllowance(address(oftFullSettlerV2), sgBefore, paymentAmount + feeAmount);
    }

    function _oftFullSettlerV2_pause() internal {
        vm.prank(admin);
        oftFullSettlerV2.pause();
    }

    function _oftFullSettlerV2_setDestinationSettler(
        uint256 chainId,
        uint256 destinationWord
    ) internal {
        if (chainId == 0) chainId = DEST_ETHEREUM;
        vm.prank(admin);
        oftFullSettlerV2.setDestinationSettler(chainId, bytes32(destinationWord));
    }

    function _oftFullSettlerV2_setLzComposeGasLimit(
        uint128 newLzComposeGasLimit
    ) internal {
        if (newLzComposeGasLimit == 0) newLzComposeGasLimit = 1;
        vm.prank(admin);
        oftFullSettlerV2.setLzComposeGasLimit(newLzComposeGasLimit);
    }

    function _oftFullSettlerV2_setProtocolFeeBps(
        uint16 newProtocolFeeBps
    ) internal {
        if (newProtocolFeeBps > 10_000) newProtocolFeeBps = newProtocolFeeBps % 10_001;
        vm.prank(admin);
        oftFullSettlerV2.setProtocolFeeBps(newProtocolFeeBps);
    }

    function _oftFullSettlerV2_setRouter(
        address newRouter
    ) internal {
        if (newRouter == address(0)) newRouter = address(router);
        vm.prank(admin);
        oftFullSettlerV2.setRouter(newRouter);
    }

    function _oftFullSettlerV2_unpause() internal {
        vm.prank(admin);
        oftFullSettlerV2.unpause();
    }

    function _oftFullSettlerV2_withdrawSameChainFees(
        address token,
        address to,
        uint256 amount
    ) internal {
        if (token == address(0)) token = address(usdc);
        uint256 bucket = oftFullSettlerV2.balanceSameChainFees(token);
        if (bucket == 0 || to == address(0) || to == address(oftFullSettlerV2)) return;
        amount = clampBetween(amount, 1, bucket);
        SpSnap memory b = _spSnap(address(oftFullSettlerV2), token, to, to);
        vm.prank(admin);
        oftFullSettlerV2.withdrawSameChainFees(token, to, amount);
        property_withdrawSameChainFeesExact(
            amount, to, address(oftFullSettlerV2), b, _spSnap(address(oftFullSettlerV2), token, to, to)
        );
    }
}
