// SPDX-License-Identifier: MIT
pragma solidity ^0.8.16;

import {OriginSettlerBase} from "../OriginSettlerBase.t.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {SettlerCommonLib} from "../../src/libraries/SettlerCommonLib.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";

contract FullSettlerFuzzTest is OriginSettlerBase {
    using AddressToBytes32 for address;
    using SettlerCommonLib for IFullSettler.OrderData;

    // ============================================================================
    //                     Fuzz: setProtocolFeeBps
    // ============================================================================

    /// @notice Fee BPS above 10_000 must revert.
    function testFuzz_setProtocolFeeBps_revertsAboveMax(
        uint16 feeBps
    ) public {
        feeBps = uint16(bound(feeBps, 10_001, type(uint16).max));

        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__InvalidConfig.selector);
        originSettler.setProtocolFeeBps(feeBps);
    }

    /// @notice Fee BPS at or below 10_000 must succeed.
    function testFuzz_setProtocolFeeBps_succeeds(
        uint16 feeBps
    ) public {
        feeBps = uint16(bound(feeBps, 0, 10_000));

        vm.prank(admin);
        originSettler.setProtocolFeeBps(feeBps);
        assertEq(originSettler.protocolFeeBps(), feeBps);
    }

    // ============================================================================
    //                     Fuzz: protocol fee calculation
    // ============================================================================

    /// @notice Fee deduction math: escrowed = inputAmount - fee, fee = inputAmount * feeBps / 10_000.
    function testFuzz_feeCalculation(
        uint256 inputAmount,
        uint16 feeBps
    ) public {
        // Bound to reasonable values to avoid overflow and ensure order validity
        inputAmount = bound(inputAmount, 1, 1_000_000e6);
        feeBps = uint16(bound(feeBps, 1, 10_000));

        vm.prank(admin);
        originSettler.setProtocolFeeBps(feeBps);

        // Mint and approve
        inputToken.mint(user, inputAmount);
        vm.prank(user);
        inputToken.approve(address(originSettler), inputAmount);

        // Create order with fuzzed inputAmount
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputAmount = inputAmount;
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 hours));

        vm.prank(user);
        originSettler.open(order);

        uint256 expectedFee = (inputAmount * feeBps) / 10_000;
        uint256 expectedEscrowed = inputAmount - expectedFee;

        assertEq(originSettler.balanceInFees(), expectedFee, "Fee mismatch");
        assertEq(originSettler.balanceEscrowed(), expectedEscrowed, "Escrowed mismatch");
    }

    // ============================================================================
    //                     Fuzz: orderIdentifier determinism
    // ============================================================================

    /// @notice Same OrderData must always produce the same orderId.
    function testFuzz_orderIdDeterminism(
        uint256 inputAmount,
        uint256 outputAmount,
        uint32 fillDeadline,
        uint256 destinationChainId
    ) public view {
        inputAmount = bound(inputAmount, 1, type(uint128).max);
        outputAmount = bound(outputAmount, 1, type(uint128).max);
        destinationChainId = bound(destinationChainId, 1, type(uint64).max);

        IFullSettler.OrderData memory orderData = IFullSettler.OrderData({
            user: user,
            fillDeadline: fillDeadline,
            inputToken: address(inputToken),
            inputAmount: inputAmount,
            outputToken: address(settlementChainUsdc),
            outputAmount: outputAmount,
            originChainId: block.chainid,
            destinationChainId: destinationChainId,
            recipient: recipient.toBytes32(),
            destinationSettler: DESTINATION_SETTLER,
            subtensorData: "",
            refundTo: address(0),
            nonce: 1
        });

        bytes32 id1 = orderData.orderIdentifier();
        bytes32 id2 = orderData.orderIdentifier();
        assertEq(id1, id2, "Order ID should be deterministic");
    }

    // ============================================================================
    //                     Fuzz: fill deadline enforcement
    // ============================================================================

    /// @notice Fill must revert when block.timestamp >= fillDeadline.
    function testFuzz_fill_revertsAfterDeadline(
        uint32 fillDeadline,
        uint32 warpTo
    ) public {
        fillDeadline = uint32(bound(fillDeadline, 2, type(uint32).max - 1));
        warpTo = uint32(bound(warpTo, fillDeadline, type(uint32).max));

        // Create order data
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, address(originSettler).toBytes32(), fillDeadline);
        orderData.destinationChainId = block.chainid;
        orderData.nonce = 1;
        bytes32 orderId = orderData.orderIdentifier();

        // Warp to after deadline
        vm.warp(warpTo);

        vm.startPrank(admin);
        originSettler.grantRole(originSettler.SOLVER_ROLE(), address(this));
        vm.stopPrank();

        vm.expectRevert(IFullSettler.FullSettler__TimestampPassed.selector);
        originSettler.fill(orderId, abi.encode(orderData), "");
    }

    // ============================================================================
    //                     Fuzz: refund deadline enforcement
    // ============================================================================

    /// @notice Refund must revert before fillDeadline passes.
    function testFuzz_refund_revertsBeforeDeadline(
        uint32 fillDeadline
    ) public {
        uint256 maxFill = uint256(block.timestamp + originSettler.MAX_FILL_DEADLINE_DURATION());
        if (maxFill > type(uint32).max) maxFill = type(uint32).max;
        fillDeadline = uint32(bound(uint256(fillDeadline), block.timestamp + 2, maxFill));

        // Open an order
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        _openOrderWithDirectTransfer(order, INPUT_AMOUNT);

        // Build orderData for refund (matches what open() stored)
        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        orderData.nonce = originSettler.orderNonce();

        // Try to refund before deadline — should revert
        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__DeadlineNotPassed.selector);
        originSettler.refund(orderData);
    }

    // ============================================================================
    //                     Fuzz: duplicate order prevention
    // ============================================================================

    /// @notice Opening two orders with the same params gets distinct IDs (due to nonce).
    function testFuzz_twoOpens_distinctIds(
        uint256 inputAmount
    ) public {
        inputAmount = bound(inputAmount, 1, 1_000_000e6);

        inputToken.mint(user, inputAmount * 2);
        vm.prank(user);
        inputToken.approve(address(originSettler), inputAmount * 2);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputAmount = inputAmount;
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 hours));

        uint256 nonceBefore = originSettler.orderNonce();

        vm.prank(user);
        originSettler.open(order);

        uint256 nonceAfterFirst = originSettler.orderNonce();
        assertEq(nonceAfterFirst, nonceBefore + 1, "Nonce should increment");

        // Second open with same params succeeds (different nonce)
        vm.prank(user);
        originSettler.open(order);

        uint256 nonceAfterSecond = originSettler.orderNonce();
        assertEq(nonceAfterSecond, nonceBefore + 2, "Nonce should increment again");
    }

    // ============================================================================
    //                     Fuzz: sendFundsToSettlementChain bounds
    // ============================================================================

    /// @notice Cannot send more than balanceEscrowed.
    function testFuzz_sendFunds_revertsOverEscrowed(
        uint256 inputAmount,
        uint256 sendAmount
    ) public {
        inputAmount = bound(inputAmount, 1, 1_000_000e6);

        inputToken.mint(user, inputAmount);
        vm.prank(user);
        inputToken.approve(address(originSettler), inputAmount);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputAmount = inputAmount;
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 hours));

        vm.prank(user);
        originSettler.open(order);

        uint256 escrowed = originSettler.balanceEscrowed();
        sendAmount = bound(sendAmount, escrowed + 1, type(uint128).max);

        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__InsufficientEscrowedBalance.selector);
        originSettler.sendFundsToSettlementChain(1, sendAmount, 0);
    }
}
