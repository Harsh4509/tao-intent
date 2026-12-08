// SPDX-License-Identifier: MIT
pragma solidity ^0.8.16;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";

import {IFullSettler} from "../../../src/interfaces/IFullSettler.sol";
import {OnchainCrossChainOrder} from "../../../src/interfaces/external/ERC7683.sol";
import {AddressToBytes32} from "../../../src/libraries/AddressConversion.sol";
import {SettlerCommonLib} from "../../../src/libraries/SettlerCommonLib.sol";
import {MockBridgeSettler} from "../../mocks/MockBridgeSettler.sol";

/// @title FullSettlerHandler
/// @notice Handler contract for invariant testing of FullSettler (origin side).
///         Exposes bounded actions for open, refund, sendFunds, and fee configuration.
contract FullSettlerHandler is Test {
    using AddressToBytes32 for address;
    using SettlerCommonLib for IFullSettler.OrderData;

    MockBridgeSettler public settler;
    ERC20Mock public inputToken;

    address public admin;
    address public user;
    address public recipient;
    bytes32 public destinationSettler;
    uint256 public destinationChainId;

    uint256 public ghost_totalDeposited;
    uint256 public ghost_totalFees;
    uint256 public ghost_totalFeesRefunded;
    uint256 public ghost_totalRefunded;
    uint256 public ghost_totalBridged;
    uint256 public ghost_orderCount;

    // Track open orders for refund (including nonce)
    IFullSettler.OrderData[] internal openOrders;
    uint256 public openOrderCount;

    constructor(
        MockBridgeSettler settler_,
        ERC20Mock inputToken_,
        address admin_,
        address user_,
        address recipient_,
        bytes32 destinationSettler_,
        uint256 destinationChainId_
    ) {
        settler = settler_;
        inputToken = inputToken_;
        admin = admin_;
        user = user_;
        recipient = recipient_;
        destinationSettler = destinationSettler_;
        destinationChainId = destinationChainId_;
    }

    // ============================================================================
    //                          Actions
    // ============================================================================

    /// @notice Open a new order with a fuzzed input amount.
    function openOrder(
        uint256 inputAmount
    ) external {
        inputAmount = bound(inputAmount, 1, 100_000e6);

        // Mint and approve
        inputToken.mint(user, inputAmount);
        vm.prank(user);
        inputToken.approve(address(settler), inputAmount);

        // Create unique order by using different fillDeadline each time
        uint32 fillDeadline = uint32(block.timestamp + 1 hours + ghost_orderCount);

        IFullSettler.InputOrderData memory inputOrderData = IFullSettler.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            inputAmountToSwapFrom: 0,
            poolFee: 0,
            swapDeadline: 0,
            inputToken: address(inputToken),
            inputAmount: inputAmount,
            outputToken: address(inputToken),
            outputAmount: inputAmount,
            destinationChainId: destinationChainId,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: user
        });

        OnchainCrossChainOrder memory order = OnchainCrossChainOrder({
            fillDeadline: fillDeadline,
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(inputOrderData)
        });

        vm.prank(user);
        settler.open(order);

        // Read the nonce assigned to this order
        uint256 assignedNonce = settler.orderNonce();

        uint256 fee = 0;
        uint16 feeBps = settler.protocolFeeBps();
        if (feeBps > 0) {
            fee = (inputAmount * feeBps) / 10_000;
        }

        ghost_totalDeposited += inputAmount;
        ghost_totalFees += fee;
        ghost_orderCount++;

        // Track the order for potential refund
        IFullSettler.OrderData memory orderData = IFullSettler.OrderData({
            user: user,
            fillDeadline: fillDeadline,
            inputToken: address(inputToken),
            inputAmount: inputAmount - fee,
            outputToken: address(inputToken),
            outputAmount: inputAmount,
            originChainId: block.chainid,
            destinationChainId: destinationChainId,
            recipient: recipient.toBytes32(),
            destinationSettler: destinationSettler,
            subtensorData: "",
            refundTo: user,
            nonce: assignedNonce
        });
        openOrders.push(orderData);
        openOrderCount++;
    }

    /// @notice Refund an expired order.
    function refundOrder(
        uint256 orderIndex
    ) external {
        if (openOrderCount == 0) return;
        orderIndex = bound(orderIndex, 0, openOrderCount - 1);

        IFullSettler.OrderData memory orderData = openOrders[orderIndex];
        bytes32 orderId = orderData.orderIdentifier();

        // Check if order is still deposited
        if (settler.orderStatus(orderId) != IFullSettler.OrderStatus.Deposited) return;

        // Warp past deadline
        if (block.timestamp < orderData.fillDeadline) {
            vm.warp(orderData.fillDeadline + 1);
        }

        // Read the fee stored for this order before refund (refund deletes it)
        uint256 feeForOrder = settler.orderFee(orderId);

        vm.prank(admin);
        settler.refund(orderData);

        ghost_totalRefunded += orderData.inputAmount;
        ghost_totalFeesRefunded += feeForOrder;
    }

    /// @notice Send escrowed funds to settlement chain.
    function sendFunds(
        uint256 amount
    ) external {
        uint256 escrowed = settler.balanceEscrowed();
        if (escrowed == 0) return;

        amount = bound(amount, 1, escrowed);

        vm.prank(admin);
        settler.sendFundsToSettlementChain(1, amount, 0);
        ghost_totalBridged += amount;
    }

    /// @notice Set protocol fee BPS.
    function setFee(
        uint16 feeBps
    ) external {
        feeBps = uint16(bound(feeBps, 0, 10_000));

        vm.prank(admin);
        settler.setProtocolFeeBps(feeBps);
    }

    /// @notice Warp time forward.
    function warpTime(
        uint32 delta
    ) external {
        delta = uint32(bound(delta, 1, 2 hours));
        vm.warp(block.timestamp + delta);
    }
}
