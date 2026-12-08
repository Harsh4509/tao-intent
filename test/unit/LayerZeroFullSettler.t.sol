// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {SendParam} from "@layerzerolabs/lz-evm-oapp-v2/contracts/oft/interfaces/IOFT.sol";

import {MockUSDC} from "../mocks/MockUSDC.sol";
import {StargatePoolMock} from "../mocks/StargatePoolMock.sol";
import {BaseSettlerTest} from "../utils/BaseSettlerTest.sol";
import {RevertingReceiver} from "../utils/RevertingReceiver.sol";
import {LayerZeroFullSettler} from "../../src/contracts/bridge-specific-settlers/LayerZeroFullSettler.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";

contract LayerZeroFullSettlerTest is BaseSettlerTest {
    LayerZeroFullSettler public settler;
    StargatePoolMock public stargatePoolMock;
    MockUSDC public mockUSDC;

    address public admin = makeAddr("admin");
    address public user = makeAddr("user");
    address public rootSettler = makeAddr("rootSettler");
    address public settlementChainUsdc = makeAddr("settlementChainUsdc");
    bytes32 public constant DESTINATION_SETTLER = 0x1234567890123456789012345678901234567890123456789012345678901234;

    uint256 public constant SETTLEMENT_CHAIN_ID = 5;
    uint256 public constant DESTINATION_CHAIN_ID = 2;
    uint32 public constant DST_EID = 30_110; // Example LayerZero endpoint ID
    uint16 public constant SLIPPAGE_BPS = 50; // 0.5%
    uint256 public constant SUBTENSOR_CHAIN_ID = 945;

    uint256 public constant SEND_AMOUNT = 10_000e6;
    uint256 public constant NATIVE_FEE = 0.01 ether;

    function setUp() public {
        // Create mock USDC token
        mockUSDC = new MockUSDC();

        // Create Stargate pool mock that wraps USDC
        stargatePoolMock = new StargatePoolMock(address(mockUSDC), true); // No approval required initially
        stargatePoolMock.setNativeFee(NATIVE_FEE);

        // Deploy LayerZeroFullSettler directly
        settler = new LayerZeroFullSettler(
            address(mockUSDC),
            SETTLEMENT_CHAIN_ID,
            settlementChainUsdc,
            makeAddr("weth"),
            admin,
            rootSettler,
            SUBTENSOR_CHAIN_ID,
            address(stargatePoolMock),
            DST_EID
        );

        // Mint USDC tokens to settler
        mockUSDC.mint(address(settler), SEND_AMOUNT * 2);

        // Set destination settler and increase balanceEscrowed by opening an order
        vm.startPrank(admin);
        settler.setDestinationSettler(DESTINATION_CHAIN_ID, DESTINATION_SETTLER);
        vm.stopPrank();

        // Open an order to increase balanceEscrowed
        _increaseBalanceEscrowed(
            SEND_AMOUNT * 2, address(settler), mockUSDC, user, DESTINATION_CHAIN_ID, settlementChainUsdc
        );
    }

    // ============================================================================
    // ------------------------- Constructor tests --------------------------------
    // ============================================================================

    function test_constructor_sets_dstEid() public view {
        assertEq(settler.i_bridgeDstEid(), DST_EID);
    }

    function test_constructor_reverts_if_stargateAdapter_is_zero() public {
        vm.expectRevert(IFullSettler.FullSettler__InvalidConfig.selector);
        new LayerZeroFullSettler(
            address(mockUSDC),
            SETTLEMENT_CHAIN_ID,
            settlementChainUsdc,
            makeAddr("weth"),
            admin,
            rootSettler,
            SUBTENSOR_CHAIN_ID,
            address(0),
            DST_EID
        );
    }

    function test_constructor_reverts_if_dstEid_is_zero() public {
        vm.expectRevert(IFullSettler.FullSettler__InvalidConfig.selector);
        new LayerZeroFullSettler(
            address(mockUSDC),
            SETTLEMENT_CHAIN_ID,
            settlementChainUsdc,
            makeAddr("weth"),
            admin,
            rootSettler,
            SUBTENSOR_CHAIN_ID,
            address(stargatePoolMock),
            0 // Invalid dstEid
        );
    }

    function test_lzComposeGasLimit_default_is_200k() public view {
        assertEq(settler.lzComposeGasLimit(), 200_000);
    }

    // ============================================================================
    // ------------------------- setLzComposeGasLimit tests ----------------------
    // ============================================================================

    function test_setLzComposeGasLimit_updates_value() public {
        vm.prank(admin);
        settler.setLzComposeGasLimit(150_000);
        assertEq(settler.lzComposeGasLimit(), 150_000);
    }

    function test_setLzComposeGasLimit_reverts_if_zero() public {
        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__InvalidConfig.selector);
        settler.setLzComposeGasLimit(0);
    }

    function test_setLzComposeGasLimit_only_admin() public {
        vm.prank(user);
        vm.expectRevert();
        settler.setLzComposeGasLimit(100_000);
    }

    function test_sendFundsToSettlementChain_uses_updated_lzComposeGasLimit() public {
        vm.prank(admin);
        settler.setLzComposeGasLimit(100_000);
        assertEq(settler.lzComposeGasLimit(), 100_000);

        vm.deal(admin, NATIVE_FEE);
        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(1, SEND_AMOUNT, 0);

        SendParam memory lastParam = stargatePoolMock.getLastSendParam();
        assertTrue(lastParam.extraOptions.length > 0);
    }

    // ============================================================================
    // ------------------------- sendFundsToSettlementChain tests -----------------
    // ============================================================================

    function test_sendFundsToSettlementChain_calls_send_with_expected_args() public {
        vm.deal(admin, NATIVE_FEE);
        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(1, SEND_AMOUNT, 0);

        assertEq(stargatePoolMock.sendCallCount(), 1);
        SendParam memory lastParam = stargatePoolMock.getLastSendParam();
        assertEq(lastParam.dstEid, DST_EID);
        assertEq(lastParam.to, bytes32(uint256(uint160(rootSettler))));
        assertEq(lastParam.amountLD, SEND_AMOUNT);
        assertEq(lastParam.minAmountLD, SEND_AMOUNT);
        assertEq(lastParam.oftCmd.length, 0); // Taxi mode
        assertEq(lastParam.composeMsg, abi.encode(block.chainid, uint256(1), block.timestamp, SEND_AMOUNT, uint256(0)));
        assertTrue(lastParam.extraOptions.length > 0);
    }

    function test_sendFundsToSettlementChain_transfers_tokens_from_settler() public {
        uint256 settlerBalanceBefore = mockUSDC.balanceOf(address(settler));
        uint256 stargateBalanceBefore = mockUSDC.balanceOf(address(stargatePoolMock));
        uint256 balanceEscrowedBefore = settler.balanceEscrowed();

        vm.deal(admin, NATIVE_FEE);
        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(1, SEND_AMOUNT, 0);

        assertEq(mockUSDC.balanceOf(address(settler)), settlerBalanceBefore - SEND_AMOUNT);
        assertEq(mockUSDC.balanceOf(address(stargatePoolMock)), stargateBalanceBefore + SEND_AMOUNT);
        assertEq(settler.balanceEscrowed(), balanceEscrowedBefore - SEND_AMOUNT);
    }

    function test_sendFundsToSettlementChain_pays_native_fee() public {
        vm.deal(admin, NATIVE_FEE);
        uint256 adminBalanceBefore = admin.balance;
        uint256 stargateBalanceBefore = address(stargatePoolMock).balance;

        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(1, SEND_AMOUNT, 0);

        assertEq(admin.balance, adminBalanceBefore - NATIVE_FEE);
        assertEq(address(stargatePoolMock).balance, stargateBalanceBefore + NATIVE_FEE);
        assertEq(stargatePoolMock.totalNativeFeesReceived(), NATIVE_FEE);
    }

    function test_sendFundsToSettlementChain_refunds_excess_native() public {
        uint256 excessAmount = 0.005 ether;
        uint256 totalSent = NATIVE_FEE + excessAmount;
        vm.deal(admin, totalSent);
        uint256 adminBalanceBefore = admin.balance;

        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: totalSent}(1, SEND_AMOUNT, 0);

        // Admin should have received excess refund
        assertEq(admin.balance, adminBalanceBefore - NATIVE_FEE);
    }

    function test_sendFundsToSettlementChain_reverts_if_insufficient_native_fee() public {
        uint256 insufficientFee = NATIVE_FEE - 1;
        vm.deal(admin, insufficientFee);

        vm.prank(admin);
        vm.expectRevert(LayerZeroFullSettler.LayerZeroFullSettler__InsufficientNativeFee.selector);
        settler.sendFundsToSettlementChain{value: insufficientFee}(1, SEND_AMOUNT, 0);
    }

    function test_sendFundsToSettlementChain_multiple_calls_each_invokes_send() public {
        vm.deal(admin, NATIVE_FEE * 3);

        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(1, 1000e6, 0);
        assertEq(stargatePoolMock.sendCallCount(), 1);
        assertEq(stargatePoolMock.getLastSendParam().amountLD, 1000e6);

        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(2, 2000e6, 0);
        assertEq(stargatePoolMock.sendCallCount(), 2);
        assertEq(stargatePoolMock.getLastSendParam().amountLD, 2000e6);
    }

    function test_sendFundsToSettlementChain_with_no_approval_required() public {
        // Set approval required to false - this means we won't approve, and transfer should fail
        stargatePoolMock.setApprovalRequired(false);

        vm.deal(admin, NATIVE_FEE);
        vm.prank(admin);

        // Should revert with ERC20InsufficientAllowance since we didn't approve
        vm.expectRevert(
            abi.encodeWithSelector(
                IERC20Errors.ERC20InsufficientAllowance.selector, address(stargatePoolMock), 0, SEND_AMOUNT
            )
        );
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(1, SEND_AMOUNT, 0);
    }

    function test_sendFundsToSettlementChain_slippage_calculation() public {
        uint256 amount = 100_000e6;

        // Increase balanceEscrowed
        _increaseBalanceEscrowed(amount, address(settler), mockUSDC, user, DESTINATION_CHAIN_ID, settlementChainUsdc);

        vm.deal(admin, NATIVE_FEE);
        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(1, amount, 0);

        // minAmountLD equals paymentAmount (feeAmount is 0 here, so paymentAmount == amount)
        assertEq(stargatePoolMock.getLastSendParam().minAmountLD, amount);
    }

    function test_sendFundsToSettlementChain_uses_taxi_mode() public {
        vm.deal(admin, NATIVE_FEE);
        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(1, SEND_AMOUNT, 0);

        // Taxi mode means oftCmd is empty bytes; composeMsg and extraOptions are set for fundsReceived notification
        SendParam memory lastParam = stargatePoolMock.getLastSendParam();
        assertEq(lastParam.oftCmd.length, 0);
        assertTrue(lastParam.composeMsg.length > 0);
        assertTrue(lastParam.extraOptions.length > 0);
    }

    function test_sendFundsToSettlementChain_sets_refund_address_to_settler() public {
        vm.deal(admin, NATIVE_FEE);
        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(1, SEND_AMOUNT, 0);

        // The Stargate refund address should be the original caller who paid the native fee
        assertEq(stargatePoolMock.lastRefundAddress(), admin);
    }

    /// @dev When Stargate consumes slightly less than the approved amount, approval on the adapter should be cleared.
    function test_sendFundsToSettlementChain_clears_stargate_approval_after_partial_use() public {
        // Configure mock to use slightly less than the total bridged amount
        uint256 amountUsed = SEND_AMOUNT - 1e6;
        stargatePoolMock.setAmountLDToUse(amountUsed);

        vm.deal(admin, NATIVE_FEE);
        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(1, SEND_AMOUNT, 0);

        assertEq(mockUSDC.allowance(address(settler), address(stargatePoolMock)), 0);
    }

    function test_sendFundsToSettlementChain_reverts_if_refund_fails() public {
        uint256 excessAmount = 0.005 ether;
        uint256 totalSent = NATIVE_FEE + excessAmount;

        // Create a contract that will reject refunds
        RevertingReceiver reverter = new RevertingReceiver(address(settler), SEND_AMOUNT);

        vm.startPrank(admin);
        settler.grantRole(settler.BRIDGER_ROLE(), address(reverter));
        vm.stopPrank();

        // Fund the reverter with native tokens
        vm.deal(address(reverter), totalSent);

        // Call sendFundsToSettlementChain through the reverter
        // The refund will fail because RevertingReceiver rejects ETH in receive()
        vm.expectRevert(LayerZeroFullSettler.LayerZeroFullSettler__RefundFailed.selector);
        reverter.callSendFundsToSettlementChain{value: totalSent}();
    }

    function test_sendFundsToSettlementChain_reverts_if_stargate_send_fails() public {
        uint256 balanceEscrowedBefore = settler.balanceEscrowed();

        // Configure wrapper to revert on send()
        stargatePoolMock.setShouldRevertOnSend(true);

        vm.deal(admin, NATIVE_FEE);
        vm.prank(admin);

        // Should revert when stargate.send() fails
        vm.expectRevert("StargatePoolMock: send() reverted");
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(1, SEND_AMOUNT, 0);

        // Verify balanceEscrowed was NOT decreased (atomic operation)
        assertEq(settler.balanceEscrowed(), balanceEscrowedBefore);
    }

    function test_sendFundsToSettlementChain_reverts_if_amount_is_zero() public {
        vm.deal(admin, NATIVE_FEE);
        vm.prank(admin);

        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        settler.sendFundsToSettlementChain{value: NATIVE_FEE}(1, 0, 0);
    }
}
