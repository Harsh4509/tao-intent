// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "../Base.sol";
import {Properties} from "../Properties.sol";
import {GaslessCrossChainOrder, OnchainCrossChainOrder} from "../../../src/interfaces/external/ERC7683.sol";
import {IFullSettlerV2} from "../../../src/interfaces/IFullSettlerV2.sol";
import {ISpLedger} from "../SpecificViews.sol";

/// @notice Handles the interaction with TaoFullSettlerV2
abstract contract TaoFullSettlerV2Handler is Properties {
    function taoFullSettlerV2_open_clamped(
        uint256 amount
    ) public {
        amount = _clampUsdc(actor, amount);
        if (amount == 0) return;
        taoFullSettlerV2_open(_v2Envelope(address(taoFullSettlerV2), actor, amount, DEST_ETHEREUM));
        _rememberV2(address(taoFullSettlerV2), actor, amount, DEST_ETHEREUM);
    }

    function taoFullSettlerV2_open_full() public {
        taoFullSettlerV2_open_clamped(usdc.balanceOf(actor));
    }

    function taoFullSettlerV2_open_small() public {
        taoFullSettlerV2_open_clamped(1);
    }

    function taoFullSettlerV2_openFor_clamped(
        uint256 amount,
        address relayerSeed
    ) public {
        amount = _clampUsdc(actor, amount);
        if (amount == 0) return;
        address user = actor;
        (GaslessCrossChainOrder memory order, bytes memory signature) =
            _gaslessOrder(address(taoFullSettlerV2), user, amount);
        actor = toActorNotCurrent(relayerSeed);
        taoFullSettlerV2_openFor(order, signature, "");
        actor = user;
        _rememberV2(address(taoFullSettlerV2), user, amount, DEST_ETHEREUM);
        trackedV2[address(taoFullSettlerV2)].nonce = taoFullSettlerV2.userNonce(user) - 1;
    }

    function taoFullSettlerV2_fill_clamped(
        uint256 amount,
        address recipientSeed
    ) public {
        uint256 balance = outputToken.balanceOf(actor);
        if (balance == 0) return;
        amount = clampBetween(amount, 1, balance);
        address recipient = toActorNotCurrent(recipientSeed);
        (bytes32 orderId, bytes memory originData, bytes memory fillerData) =
            _craftV2Fill(address(taoFullSettlerV2), actor, recipient, amount, amount);
        taoFullSettlerV2_fill(orderId, originData, fillerData);
    }

    /// @notice Fills a Subtensor order: op 1 AlphaStake, 2 TransferTao, 3 GammaMint. Native output paid by the solver.
    function taoFullSettlerV2_fillSubtensor_clamped(
        uint8 opSeed,
        uint256 unitsSeed,
        address payToSeed
    ) public {
        uint8 op = uint8(opSeed % 3) + 1;
        uint256 amount = clampBetween(unitsSeed, 1, 1000) * RAO;
        if (amount > actor.balance) return;
        address payTo = toActorNotCurrent(payToSeed);
        (bytes32 orderId, bytes memory originData, bytes memory fillerData) = _craftSubtensorFill(
            op, actor, payTo, amount, uint256(keccak256(abi.encode(block.timestamp, unitsSeed, op)))
        );
        address settler = address(taoFullSettlerV2);
        SpSnap memory b = _spSnap(settler, address(usdc), actor, actor);
        uint256 solverNativeBefore = actor.balance;
        this.taoFullSettlerV2_fill{value: amount}(orderId, originData, fillerData);
        property_subtensorFillNativeConserved(
            settler, orderId, amount, solverNativeBefore, op != 1, b, _spSnap(settler, address(usdc), actor, actor)
        );
    }

    function taoFullSettlerV2_refund_clamped() public {
        if (!hasTrackedV2[address(taoFullSettlerV2)]) return;
        IFullSettlerV2.OrderData memory data = trackedV2[address(taoFullSettlerV2)];
        if (block.timestamp < data.fillDeadline) vm.warp(data.fillDeadline);
        taoFullSettlerV2_refund(data);
    }

    function taoFullSettlerV2_sendFundsToSettlementChain_clamped(
        uint256 paymentAmount,
        uint256 feeAmount
    ) public {
        (paymentAmount, feeAmount) = _clampSend(address(taoFullSettlerV2), paymentAmount, feeAmount);
        if (paymentAmount + feeAmount == 0) return;
        this.taoFullSettlerV2_sendFundsToSettlementChain{value: 1}(1, paymentAmount, feeAmount);
    }

    function taoFullSettlerV2_donateERC20(
        uint256 amount
    ) public {
        _donateUsdc(address(taoFullSettlerV2), amount);
    }

    function taoFullSettlerV2_donateETH(
        uint256 amount
    ) public {
        _donateEth(address(taoFullSettlerV2), amount);
    }

    function taoFullSettlerV2_secondary(
        uint8 selector,
        uint256 arg0,
        uint256 arg1,
        address arg2,
        address arg3
    ) public {
        selector = uint8(selector % 7);
        if (selector == 0) _taoFullSettlerV2_pause();
        else if (selector == 1) _taoFullSettlerV2_setDestinationSettler(arg0, arg1);
        else if (selector == 2) _taoFullSettlerV2_setLzComposeGasLimit(uint128(arg0));
        else if (selector == 3) _taoFullSettlerV2_setProtocolFeeBps(uint16(arg0));
        else if (selector == 4) _taoFullSettlerV2_setRouter(arg2);
        else if (selector == 5) _taoFullSettlerV2_unpause();
        else _taoFullSettlerV2_withdrawSameChainFees(arg2, arg3, arg0);
    }

    function taoFullSettlerV2_fill(
        bytes32 orderId,
        bytes memory originData,
        bytes memory fillerData
    ) public payable asActor {
        IFullSettlerV2.OrderData memory o = abi.decode(originData, (IFullSettlerV2.OrderData));
        bool sameChain = o.originChainId == o.destinationChainId;
        address payTo = sameChain ? abi.decode(fillerData, (IFullSettlerV2.FillData)).payTo : actor;
        uint256 statusBefore = ISpLedger(address(taoFullSettlerV2)).orderStatus(orderId);
        uint256 feeBefore = ISpLedger(address(taoFullSettlerV2)).orderFee(orderId);
        SpSnap memory b = _spSnap(address(taoFullSettlerV2), o.inputToken, payTo, o.user);
        taoFullSettlerV2.fill{value: msg.value}(orderId, originData, fillerData);
        SpSnap memory a = _spSnap(address(taoFullSettlerV2), o.inputToken, payTo, o.user);
        if (!sameChain) {
            property_crossChainFillLeavesOriginUntouched(
                address(taoFullSettlerV2), orderId, statusBefore, feeBefore, b, a
            );
        } else if (statusBefore == 1) {
            property_sameChainFillExact(address(taoFullSettlerV2), o, orderId, feeBefore, b, a);
        }
        // SP-14: the same order cannot be filled twice
        bool again;
        try taoFullSettlerV2.fill{value: msg.value}(orderId, originData, fillerData) {
            again = true;
        } catch {}
        property_fillRefundExclusive(again);
    }

    function taoFullSettlerV2_open(
        OnchainCrossChainOrder memory order
    ) public payable asActor {
        SpSnap memory b = _spOpenBefore(address(taoFullSettlerV2), order.orderData, false);
        taoFullSettlerV2.open{value: msg.value}(order);
        _spCheckOpen(address(taoFullSettlerV2), order.orderData, msg.value, false, b);
    }

    function taoFullSettlerV2_openFor(
        GaslessCrossChainOrder memory order,
        bytes memory signature,
        bytes memory originFillerData
    ) public asActor {
        SpSnap memory b = _spOpenBefore(address(taoFullSettlerV2), order.orderData, true);
        taoFullSettlerV2.openFor(order, signature, originFillerData);
        _spCheckOpen(address(taoFullSettlerV2), order.orderData, 0, true, b);
    }

    function taoFullSettlerV2_refund(
        IFullSettlerV2.OrderData memory orderData
    ) public asActor {
        bytes32 id = keccak256(abi.encode(orderData));
        uint256 feeBefore = ISpLedger(address(taoFullSettlerV2)).orderFee(id);
        SpSnap memory b = _spSnap(address(taoFullSettlerV2), orderData.inputToken, orderData.refundTo, orderData.user);
        taoFullSettlerV2.refund(orderData);
        SpSnap memory a = _spSnap(address(taoFullSettlerV2), orderData.inputToken, orderData.refundTo, orderData.user);
        property_refundExact(address(taoFullSettlerV2), orderData, id, feeBefore, b, a);
        // SP-14: a second refund of the same order must revert
        bool again;
        try taoFullSettlerV2.refund(orderData) {
            again = true;
        } catch {}
        property_fillRefundExclusive(again);
    }

    function taoFullSettlerV2_sendFundsToSettlementChain(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount
    ) public payable asActor {
        SpSnap memory b =
            _spSnap(address(taoFullSettlerV2), address(usdc), address(taoFullSettlerV2), address(taoFullSettlerV2));
        uint256 sgBefore = usdc.balanceOf(address(stargate));
        taoFullSettlerV2.sendFundsToSettlementChain{value: msg.value}(bundleId_, paymentAmount, feeAmount);
        property_sendFundsExact(
            paymentAmount,
            feeAmount,
            b,
            _spSnap(address(taoFullSettlerV2), address(usdc), address(taoFullSettlerV2), address(taoFullSettlerV2))
        );
        property_stargateEgressAndAllowance(address(taoFullSettlerV2), sgBefore, paymentAmount + feeAmount);
    }

    function _taoFullSettlerV2_pause() internal {
        vm.prank(admin);
        taoFullSettlerV2.pause();
    }

    function _taoFullSettlerV2_setDestinationSettler(
        uint256 chainId,
        uint256 destinationWord
    ) internal {
        if (chainId == 0) chainId = DEST_ETHEREUM;
        vm.prank(admin);
        taoFullSettlerV2.setDestinationSettler(chainId, bytes32(destinationWord));
    }

    function _taoFullSettlerV2_setLzComposeGasLimit(
        uint128 newLzComposeGasLimit
    ) internal {
        if (newLzComposeGasLimit == 0) newLzComposeGasLimit = 1;
        vm.prank(admin);
        taoFullSettlerV2.setLzComposeGasLimit(newLzComposeGasLimit);
    }

    function _taoFullSettlerV2_setProtocolFeeBps(
        uint16 newProtocolFeeBps
    ) internal {
        if (newProtocolFeeBps > 10_000) newProtocolFeeBps = newProtocolFeeBps % 10_001;
        vm.prank(admin);
        taoFullSettlerV2.setProtocolFeeBps(newProtocolFeeBps);
    }

    function _taoFullSettlerV2_setRouter(
        address newRouter
    ) internal {
        if (newRouter == address(0)) newRouter = address(router);
        vm.prank(admin);
        taoFullSettlerV2.setRouter(newRouter);
    }

    function _taoFullSettlerV2_unpause() internal {
        vm.prank(admin);
        taoFullSettlerV2.unpause();
    }

    function _taoFullSettlerV2_withdrawSameChainFees(
        address token,
        address to,
        uint256 amount
    ) internal {
        if (token == address(0)) token = address(usdc);
        uint256 bucket = taoFullSettlerV2.balanceSameChainFees(token);
        if (bucket == 0 || to == address(0) || to == address(taoFullSettlerV2)) return;
        amount = clampBetween(amount, 1, bucket);
        vm.prank(admin);
        taoFullSettlerV2.withdrawSameChainFees(token, to, amount);
    }
}
