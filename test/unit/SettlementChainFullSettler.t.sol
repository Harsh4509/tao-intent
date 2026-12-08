// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {BaseSettlerTest} from "../utils/BaseSettlerTest.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";
import {RootSettler} from "../../src/contracts/RootSettler.sol";
import {SettlementChainFullSettler} from "../../src/contracts/bridge-specific-settlers/SettlementChainFullSettler.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";

contract SettlementChainFullSettlerTest is BaseSettlerTest {
    SettlementChainFullSettler public settler;
    RootSettler public rootSettlerContract;
    MockUSDC public i_mockUSDC;

    address public admin = makeAddr("admin");
    address public user = makeAddr("user");
    address public settlementChainUsdc = makeAddr("settlementChainUsdc");
    bytes32 public constant DESTINATION_SETTLER = 0x1234567890123456789012345678901234567890123456789012345678901234;

    uint256 public constant SETTLEMENT_CHAIN_ID = 1;
    uint256 public constant DESTINATION_CHAIN_ID = 2;
    uint256 public constant SUBTENSOR_CHAIN_ID = 945;

    uint256 public constant SEND_AMOUNT = 10_000e6;

    function setUp() public {
        // Create mock USDC token
        i_mockUSDC = new MockUSDC();

        // Deploy RootSettler (needed so fundsReceived can be called; same-chain settler must have FUNDS_RECEIVED_CALLER)
        vm.startPrank(admin);
        rootSettlerContract =
            new RootSettler(address(i_mockUSDC), admin, makeAddr("lzEndpoint"), makeAddr("trustedComposeOApp"));

        // Deploy SettlementChainFullSettler with RootSettler address
        settler = new SettlementChainFullSettler(
            address(i_mockUSDC),
            SETTLEMENT_CHAIN_ID,
            settlementChainUsdc,
            makeAddr("weth"),
            admin,
            address(rootSettlerContract),
            SUBTENSOR_CHAIN_ID
        );

        rootSettlerContract.grantRole(rootSettlerContract.FUNDS_RECEIVED_CALLER(), address(settler));
        vm.stopPrank();

        // Mint USDC tokens to settler
        i_mockUSDC.mint(address(settler), SEND_AMOUNT * 2);

        // Set destination settler and increase balanceEscrowed by opening an order
        vm.startPrank(admin);
        settler.setDestinationSettler(DESTINATION_CHAIN_ID, DESTINATION_SETTLER);
        vm.stopPrank();

        // Open an order to increase balanceEscrowed
        _increaseBalanceEscrowed(
            SEND_AMOUNT * 2, address(settler), i_mockUSDC, user, DESTINATION_CHAIN_ID, address(i_mockUSDC)
        );
    }

    // ============================================================================
    // ------------------------- Constructor tests --------------------------------
    // ============================================================================

    function test_constructor_sets_immutable_values() public view {
        assertEq(settler.i_usdcAddress(), address(i_mockUSDC));
        assertEq(settler.i_settlementChainId(), SETTLEMENT_CHAIN_ID);
        assertEq(settler.i_settlementChainUsdcAddress(), settlementChainUsdc);
        assertEq(settler.i_rootSettlerAddress(), address(rootSettlerContract));
    }

    // ============================================================================
    // ------------------------- sendFundsToSettlementChain tests -----------------
    // ============================================================================

    function test_sendFundsToSettlementChain_transfers_tokens_to_rootSettler() public {
        uint256 settlerBalanceBefore = i_mockUSDC.balanceOf(address(settler));
        uint256 rootSettlerBalanceBefore = i_mockUSDC.balanceOf(address(rootSettlerContract));
        uint256 balanceEscrowedBefore = settler.balanceEscrowed();

        vm.prank(admin);
        settler.sendFundsToSettlementChain(1, SEND_AMOUNT, 0);

        assertEq(i_mockUSDC.balanceOf(address(settler)), settlerBalanceBefore - SEND_AMOUNT);
        assertEq(i_mockUSDC.balanceOf(address(rootSettlerContract)), rootSettlerBalanceBefore + SEND_AMOUNT);
        assertEq(settler.balanceEscrowed(), balanceEscrowedBefore - SEND_AMOUNT);
    }

    function test_sendFundsToSettlementChain_no_native_fee_required() public {
        // SettlementChainFullSettler doesn't require native fees
        uint256 adminBalanceBefore = admin.balance;

        vm.prank(admin);
        settler.sendFundsToSettlementChain(1, SEND_AMOUNT, 0);

        // Admin balance should remain unchanged (no native fee required)
        assertEq(admin.balance, adminBalanceBefore);
    }

    function test_sendFundsToSettlementChain_multiple_calls_each_transfers_tokens() public {
        uint256 amount1 = 1000e6;
        uint256 amount2 = 2000e6;

        // Increase balanceEscrowed for multiple sends
        _increaseBalanceEscrowed(
            amount1 + amount2, address(settler), i_mockUSDC, user, DESTINATION_CHAIN_ID, address(i_mockUSDC)
        );

        uint256 rootSettlerBalanceBefore = i_mockUSDC.balanceOf(address(rootSettlerContract));

        vm.prank(admin);
        settler.sendFundsToSettlementChain(1, amount1, 0);
        assertEq(i_mockUSDC.balanceOf(address(rootSettlerContract)), rootSettlerBalanceBefore + amount1);

        vm.prank(admin);
        settler.sendFundsToSettlementChain(2, amount2, 0);
        assertEq(i_mockUSDC.balanceOf(address(rootSettlerContract)), rootSettlerBalanceBefore + amount1 + amount2);
    }

    function test_sendFundsToSettlementChain_reverts_if_amount_is_zero() public {
        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        settler.sendFundsToSettlementChain(1, 0, 0);
    }

    function test_sendFundsToSettlementChain_reverts_if_insufficient_escrowed_balance() public {
        uint256 excessiveAmount = settler.balanceEscrowed() + 1;

        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__InsufficientEscrowedBalance.selector);
        settler.sendFundsToSettlementChain(1, excessiveAmount, 0);
    }

    function test_sendFundsToSettlementChain_full_escrowed_balance() public {
        uint256 fullBalance = settler.balanceEscrowed();
        uint256 rootSettlerBalanceBefore = i_mockUSDC.balanceOf(address(rootSettlerContract));

        vm.prank(admin);
        settler.sendFundsToSettlementChain(1, fullBalance, 0);

        assertEq(i_mockUSDC.balanceOf(address(rootSettlerContract)), rootSettlerBalanceBefore + fullBalance);
        assertEq(settler.balanceEscrowed(), 0);
    }

    function test_sendFundsToSettlementChain_reverts_without_bridger_role() public {
        address stranger = makeAddr("stranger");
        vm.startPrank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, settler.BRIDGER_ROLE()
            )
        );
        settler.sendFundsToSettlementChain(1, SEND_AMOUNT, 0);
        vm.stopPrank();
    }

    function test_sendFundsToSettlementChain_succeeds_when_bridger_role_granted() public {
        address bridger = makeAddr("bridger");
        vm.startPrank(admin);
        settler.grantRole(settler.BRIDGER_ROLE(), bridger);
        vm.stopPrank();

        vm.startPrank(bridger);
        settler.sendFundsToSettlementChain(1, SEND_AMOUNT, 0);
        vm.stopPrank();
        assertEq(settler.balanceEscrowed(), SEND_AMOUNT);
    }

    // ============================================================================
    // ------------------------- refund role tests --------------------------------
    // ============================================================================

    function test_refund_reverts_without_refunder_role() public {
        IFullSettler.OrderData memory orderData = _buildRefundableOrder();

        // Warp past fillDeadline so the deadline check passes
        vm.warp(block.timestamp + 2 days);

        bytes32 refunderRole = settler.REFUNDER_ROLE();
        address stranger = makeAddr("stranger");
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, refunderRole)
        );
        settler.refund(orderData);
    }

    function test_refund_succeeds_when_refunder_role_granted() public {
        IFullSettler.OrderData memory orderData = _buildRefundableOrder();

        // Warp past fillDeadline
        vm.warp(block.timestamp + 2 days);

        // Grant REFUNDER_ROLE to a dedicated refunder (not admin)
        address refunder = makeAddr("refunder");
        bytes32 refunderRole = settler.REFUNDER_ROLE();
        vm.prank(admin);
        settler.grantRole(refunderRole, refunder);

        uint256 userBalanceBefore = i_mockUSDC.balanceOf(user);

        vm.prank(refunder);
        settler.refund(orderData);

        // User should have received the refund
        assertGt(i_mockUSDC.balanceOf(user), userBalanceBefore);
    }

    // ============================================================================
    // ------------------------- Helpers ------------------------------------------
    // ============================================================================

    /// @notice Opens a single order and returns the OrderData needed for refund.
    function _buildRefundableOrder() internal returns (IFullSettler.OrderData memory) {
        // Open a fresh order with a known amount so we can build exact OrderData
        uint256 orderAmount = 500e6;
        address outputToken = address(i_mockUSDC);

        vm.startPrank(user);
        i_mockUSDC.mint(user, orderAmount);
        i_mockUSDC.approve(address(settler), orderAmount);

        IFullSettler.InputOrderData memory inputOrderData = IFullSettler.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            poolFee: 0,
            inputAmountToSwapFrom: 0,
            swapDeadline: 0,
            inputToken: address(i_mockUSDC),
            inputAmount: orderAmount,
            outputToken: outputToken,
            outputAmount: orderAmount,
            destinationChainId: DESTINATION_CHAIN_ID,
            recipient: bytes32(uint256(uint160(user))),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: user
        });

        bytes32 typeHash = settler.ONCHAIN_ORDER_DATA_TYPEHASH();
        OnchainCrossChainOrder memory order = OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 days),
            orderDataType: typeHash,
            orderData: abi.encode(inputOrderData)
        });

        settler.open(order);
        uint256 nonce = settler.orderNonce();
        vm.stopPrank();

        // Build the canonical OrderData that matches what the contract stored
        // Fee is deducted from inputAmount during open, so we need the net amount
        uint16 feeBps = settler.protocolFeeBps();
        uint256 feeAmount = (orderAmount * feeBps) / 10_000;
        uint256 netInputAmount = orderAmount - feeAmount;

        return IFullSettler.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 days),
            inputToken: address(i_mockUSDC),
            inputAmount: netInputAmount,
            outputToken: outputToken,
            outputAmount: orderAmount,
            originChainId: block.chainid,
            destinationChainId: DESTINATION_CHAIN_ID,
            recipient: bytes32(uint256(uint160(user))),
            destinationSettler: DESTINATION_SETTLER,
            subtensorData: "",
            refundTo: user,
            nonce: nonce
        });
    }
}
