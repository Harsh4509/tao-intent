// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";

// Internal Contracts
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {SettlerCommonLib} from "../../src/libraries/SettlerCommonLib.sol";
import {MockBridgeSettler} from "../../test/mocks/MockBridgeSettler.sol";
import {EthRejecter} from "../../test/utils/EthRejecter.sol";
import {MockRouter} from "../../test/utils/MockRouter.sol";
import {MockWETH} from "../../test/utils/MockWETH.sol";

contract DestinationSettlerTest is Test {
    using AddressToBytes32 for address;
    using SettlerCommonLib for IFullSettler.OrderData;

    MockBridgeSettler public destinationSettler;
    ERC20Mock public outputToken;
    MockRouter public mockRouter;
    uint256 public DESTINATION_CHAIN_ID;
    uint256 public constant ORIGIN_CHAIN_ID = 1;

    address public admin = makeAddr("admin");
    address public solver = makeAddr("solver");
    address public recipient = makeAddr("recipient");
    address public user = makeAddr("user");
    address public rootSettler = makeAddr("rootSettler");

    MockWETH public mockWeth;
    ERC20Mock public swapInputToken;

    address constant NATIVE_TOKEN = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    uint256 public constant OUTPUT_AMOUNT = 2000;
    uint256 public constant INPUT_AMOUNT = 1000;
    uint256 public constant SWAP_INPUT_AMOUNT = 1500;

    uint24 public constant POOL_FEE = 3000;
    uint256 public constant SUBTENSOR_CHAIN_ID = 945;

    function setUp() public {
        DESTINATION_CHAIN_ID = block.chainid;

        // Deploy MockWETH first so weth address is available for settler constructor
        mockWeth = new MockWETH();
        vm.deal(address(mockWeth), 10 ether);

        // Deploy settler directly with admin set in constructor
        address placeholderUsdc = address(1);

        destinationSettler = new MockBridgeSettler(
            placeholderUsdc, ORIGIN_CHAIN_ID, placeholderUsdc, address(mockWeth), admin, rootSettler, SUBTENSOR_CHAIN_ID
        );

        // Deploy output token and swap input token
        outputToken = new ERC20Mock();
        swapInputToken = new ERC20Mock();

        mockRouter = new MockRouter();

        // Mint tokens to solver for filling orders
        outputToken.mint(solver, OUTPUT_AMOUNT * 10);
        swapInputToken.mint(solver, SWAP_INPUT_AMOUNT * 10);

        // Give mockRouter WETH balance so it can transfer WETH to settler in native-output fills
        mockWeth.mint(address(mockRouter), OUTPUT_AMOUNT * 10);

        vm.startPrank(admin);
        destinationSettler.setRouter(address(mockRouter));
        destinationSettler.grantRole(destinationSettler.SOLVER_ROLE(), solver);
        vm.stopPrank();
    }

    // ============================================================================
    // ----------------------------- Fill Method Tests ---------------------------
    // ============================================================================

    function test_fill_reverts_without_solver_role() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        address stranger = makeAddr("stranger");
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, destinationSettler.SOLVER_ROLE()
            )
        );
        vm.prank(stranger);
        destinationSettler.fill(orderId, originData, "");
    }

    function test_fill_success() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();

        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);
        bytes memory fillerData = "";

        // Approve tokens from solver
        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);

        // Expect IntentFilled event
        vm.expectEmit(true, false, false, true);
        emit IFullSettler.IntentFilled(solver, orderData);

        // Fill the order
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();

        // Verify tokens were transferred
        assertEq(outputToken.balanceOf(recipient), OUTPUT_AMOUNT);
        assertEq(outputToken.balanceOf(solver), OUTPUT_AMOUNT * 9); // 10 - 1 = 9

        // Verify order cannot be filled again
        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__FillAlreadyExecuted.selector);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_wrong_chain() public {
        uint256 wrongChainId = DESTINATION_CHAIN_ID + 1;
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.destinationChainId = wrongChainId;

        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);
        bytes memory fillerData = "";

        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);

        vm.expectRevert(abi.encodeWithSelector(IFullSettler.FullSettler__WrongChain.selector, wrongChainId));
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_invalid_order_id() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();

        bytes32 wrongOrderId = keccak256("wrong-order-id"); // Wrong order ID (does not match orderData + solver)
        bytes memory originData = abi.encode(orderData);
        bytes memory fillerData = "";

        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);

        vm.expectRevert(IFullSettler.FullSettler__InvalidOrderId.selector);
        destinationSettler.fill(wrongOrderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_order_id_mismatch() public {
        // Create order data with correct destinationSettler
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        bytes32 correctOrderId = orderData.orderIdentifier();

        // Create order data with different destinationSettler
        address differentSettler = makeAddr("differentSettler");
        IFullSettler.OrderData memory orderDataWithDifferentSettler = IFullSettler.OrderData({
            user: orderData.user,
            fillDeadline: orderData.fillDeadline,
            inputToken: orderData.inputToken,
            inputAmount: orderData.inputAmount,
            outputToken: orderData.outputToken,
            outputAmount: orderData.outputAmount,
            originChainId: orderData.originChainId,
            destinationChainId: orderData.destinationChainId,
            recipient: orderData.recipient,
            destinationSettler: differentSettler.toBytes32(),
            subtensorData: "",
            refundTo: address(0),
            nonce: 0
        });
        bytes32 wrongOrderId = orderDataWithDifferentSettler.orderIdentifier();

        // Verify orderIds are different
        assertTrue(correctOrderId != wrongOrderId, "OrderIds should be different");

        // originData contains orderData with correct destinationSettler
        bytes memory originData = abi.encode(orderData);
        bytes memory fillerData = "";

        // Using wrong orderId should fail because it doesn't match the orderData in originData
        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);

        vm.expectRevert(IFullSettler.FullSettler__InvalidOrderId.selector);
        destinationSettler.fill(wrongOrderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_refundTo_matches_order_id() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.refundTo = makeAddr("refundTo");
        bytes32 orderId = orderData.orderIdentifier();

        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);
        destinationSettler.fill(orderId, abi.encode(orderData), "");
        vm.stopPrank();

        assertEq(outputToken.balanceOf(recipient), OUTPUT_AMOUNT);

        orderData.refundTo = address(0);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidOrderId.selector);
        destinationSettler.fill(orderId, abi.encode(orderData), "");
    }

    function test_fill_revert_wrong_destination_settler() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.destinationSettler = makeAddr("differentSettler").toBytes32();

        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);

        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        destinationSettler.fill(orderId, originData, "");
        vm.stopPrank();
    }

    function test_fill_revert_timestamp_passed() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.fillDeadline = uint32(block.timestamp - 1); // Already passed

        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);
        bytes memory fillerData = "";

        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);

        vm.expectRevert(IFullSettler.FullSettler__TimestampPassed.selector);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_invalid_amount() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.outputAmount = 0;

        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);
        bytes memory fillerData = "";

        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);

        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_invalid_recipient() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.recipient = bytes32(0);

        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);
        bytes memory fillerData = "";

        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);

        vm.expectRevert(IFullSettler.FullSettler__InvalidRecipient.selector);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_invalid_recipient_partial_zero() public {
        // bytes32 where leftmost 12 bytes are non-zero but rightmost 20 bytes are zero
        bytes32 invalidRecipient = bytes32(uint256(0x1234567890123456789012) << 160);
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.recipient = invalidRecipient;

        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);
        bytes memory fillerData = "";

        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);

        vm.expectRevert(IFullSettler.FullSettler__InvalidRecipient.selector);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_fill_already_executed() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();

        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);
        bytes memory fillerData = "";

        // Fill the order first time
        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT * 2); // Approve for 2 fills
        destinationSettler.fill(orderId, originData, fillerData);

        // Try to fill the same order again
        vm.expectRevert(IFullSettler.FullSettler__FillAlreadyExecuted.selector);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_insufficient_allowance() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();

        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);
        bytes memory fillerData = "";

        // Approve insufficient amount
        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT - 1);

        vm.expectRevert(); // ERC20InsufficientAllowance
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_insufficient_balance() public {
        address poorSolver = makeAddr("poorSolver");
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();

        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);
        bytes memory fillerData = "";

        // Approve but don't have enough balance
        vm.startPrank(poorSolver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);

        vm.expectRevert(); // ERC20InsufficientBalance
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_no_approval() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();

        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);
        bytes memory fillerData = "";

        // Don't approve at all
        vm.startPrank(solver);
        vm.expectRevert(); // ERC20InsufficientAllowance
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_non_native_output_with_native_value() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        destinationSettler.fill{value: OUTPUT_AMOUNT}(orderId, originData, "");
    }

    function test_fill_weth_output_with_native_value_auto_wrap() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.outputToken = address(mockWeth);
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        uint256 recipientWethBefore = mockWeth.balanceOf(recipient);

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        destinationSettler.fill{value: OUTPUT_AMOUNT}(orderId, originData, "");

        assertEq(mockWeth.balanceOf(recipient), recipientWethBefore + OUTPUT_AMOUNT);
    }

    function test_fill_native_output_without_swap_with_weth_auto_unwrap() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.outputToken = NATIVE_TOKEN;
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        uint256 recipientBalanceBefore = recipient.balance;
        mockWeth.mint(solver, OUTPUT_AMOUNT);

        vm.startPrank(solver);
        mockWeth.approve(address(destinationSettler), OUTPUT_AMOUNT);
        destinationSettler.fill(orderId, originData, "");
        vm.stopPrank();

        assertEq(recipient.balance, recipientBalanceBefore + OUTPUT_AMOUNT);
    }

    function test_fill_native_output_without_swap_with_native_value_success() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.outputToken = NATIVE_TOKEN;
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        uint256 recipientBalanceBefore = recipient.balance;

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        destinationSettler.fill{value: OUTPUT_AMOUNT}(orderId, originData, "");

        assertEq(recipient.balance, recipientBalanceBefore + OUTPUT_AMOUNT);
    }

    function test_fill_native_output_without_swap_with_native_value_transfer_failed_reverts() public {
        EthRejecter ethRejecter = new EthRejecter();

        // Build order with NATIVE_TOKEN as output, recipient = EthRejecter (rejects ETH transfers)
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.outputToken = NATIVE_TOKEN;
        orderData.recipient = address(ethRejecter).toBytes32();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__TransferFailed.selector);
        destinationSettler.fill{value: OUTPUT_AMOUNT}(orderId, originData, "");
    }

    function test_fill_native_output_without_swap_with_native_value_wrong_amount_reverts() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.outputToken = NATIVE_TOKEN;
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        destinationSettler.fill{value: OUTPUT_AMOUNT - 1}(orderId, originData, "");
    }

    function test_fill_with_swap_reverts_when_native_value_sent() public {
        // Any fillerData length > 0 triggers the swap branch.
        bytes memory fillerData = hex"01";

        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        vm.deal(solver, 1);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        destinationSettler.fill{value: 1}(orderId, originData, fillerData);
    }

    function test_fill_native_output_without_swap_with_weth_auto_unwrap_transfer_failed_reverts() public {
        EthRejecter ethRejecter = new EthRejecter();

        // Build order with NATIVE_TOKEN as output, recipient = EthRejecter (rejects ETH transfers)
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.outputToken = NATIVE_TOKEN;
        orderData.recipient = address(ethRejecter).toBytes32();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        // Unwrap path: solver must supply WETH (msg.value == 0)
        mockWeth.mint(solver, OUTPUT_AMOUNT);

        vm.startPrank(solver);
        mockWeth.approve(address(destinationSettler), OUTPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__TransferFailed.selector);
        destinationSettler.fill(orderId, originData, "");
        vm.stopPrank();
    }

    // ============================================================================
    // ------------------------- Fill with swap Tests -----------------------------
    // ============================================================================

    function test_fill_success_with_swap() public {
        ERC20Mock inputToken = new ERC20Mock();
        inputToken.mint(solver, OUTPUT_AMOUNT * 10);

        uint256 amountInUsed = 1500;
        mockRouter.setAmountInToReturn(amountInUsed);
        outputToken.mint(address(mockRouter), OUTPUT_AMOUNT * 10);

        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        uint256 inputAmountMax = 2000;
        bytes memory fillerData = abi.encode(
            IFullSettler.SwapData({
                poolFee: POOL_FEE,
                inputToken: address(inputToken),
                inputAmount: inputAmountMax,
                swapDeadline: uint32(block.timestamp + 60),
                refundAddress: solver
            })
        );

        vm.startPrank(solver);
        inputToken.approve(address(destinationSettler), inputAmountMax);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();

        assertEq(outputToken.balanceOf(recipient), OUTPUT_AMOUNT);
        assertEq(inputToken.balanceOf(solver), OUTPUT_AMOUNT * 10 - amountInUsed);
        assertEq(inputToken.balanceOf(address(destinationSettler)), 0);
        assertEq(inputToken.balanceOf(address(mockRouter)), amountInUsed);
    }

    function test_fill_revert_swap_output_amount_mismatch() public {
        ERC20Mock inputToken = new ERC20Mock();
        inputToken.mint(solver, OUTPUT_AMOUNT * 10);

        uint256 amountInUsed = 1500;
        mockRouter.setAmountInToReturn(amountInUsed);
        mockRouter.setAmountOutDelivered(OUTPUT_AMOUNT - 1);
        outputToken.mint(address(mockRouter), OUTPUT_AMOUNT * 10);

        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        bytes memory fillerData = abi.encode(
            IFullSettler.SwapData({
                poolFee: POOL_FEE,
                inputToken: address(inputToken),
                inputAmount: 2000,
                swapDeadline: uint32(block.timestamp + 60),
                refundAddress: solver
            })
        );

        vm.startPrank(solver);
        inputToken.approve(address(destinationSettler), 2000);
        vm.expectRevert(
            abi.encodeWithSelector(
                IFullSettler.FullSettler__InvalidSwapWethOutput.selector, OUTPUT_AMOUNT - 1, OUTPUT_AMOUNT
            )
        );
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_success_with_swap_no_refund() public {
        ERC20Mock inputToken = new ERC20Mock();
        inputToken.mint(solver, OUTPUT_AMOUNT * 10);

        uint256 amountInUsed = 2000;
        mockRouter.setAmountInToReturn(amountInUsed);
        outputToken.mint(address(mockRouter), OUTPUT_AMOUNT * 10);

        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        bytes memory fillerData = abi.encode(
            IFullSettler.SwapData({
                poolFee: POOL_FEE,
                inputToken: address(inputToken),
                inputAmount: amountInUsed,
                swapDeadline: uint32(block.timestamp + 60),
                refundAddress: solver
            })
        );

        vm.startPrank(solver);
        inputToken.approve(address(destinationSettler), amountInUsed);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();

        assertEq(outputToken.balanceOf(recipient), OUTPUT_AMOUNT);
        assertEq(inputToken.balanceOf(solver), OUTPUT_AMOUNT * 10 - amountInUsed);
        assertEq(inputToken.balanceOf(address(mockRouter)), amountInUsed);
    }

    function test_fill_revert_swap_router_not_set() public {
        ERC20Mock inputToken = new ERC20Mock();

        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        bytes memory fillerData = abi.encode(
            IFullSettler.SwapData({
                poolFee: POOL_FEE,
                inputToken: address(inputToken),
                inputAmount: OUTPUT_AMOUNT,
                swapDeadline: uint32(block.timestamp + 60),
                refundAddress: solver
            })
        );
        vm.prank(admin);
        destinationSettler.setRouter(address(0));

        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__SwapRouterNotSet.selector);
        destinationSettler.fill(orderId, originData, fillerData);
    }

    function test_fill_revert_invalid_swap_data_zero_input_token() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        bytes memory fillerData = abi.encode(
            IFullSettler.SwapData({
                poolFee: POOL_FEE,
                inputToken: address(0),
                inputAmount: OUTPUT_AMOUNT,
                swapDeadline: uint32(block.timestamp + 60),
                refundAddress: solver
            })
        );

        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__InvalidSwapData.selector);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_invalid_swap_data_zero_input_amount() public {
        ERC20Mock inputToken = new ERC20Mock();
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        bytes memory fillerData = abi.encode(
            IFullSettler.SwapData({
                poolFee: POOL_FEE,
                inputToken: address(inputToken),
                inputAmount: 0,
                swapDeadline: uint32(block.timestamp + 60),
                refundAddress: solver
            })
        );

        vm.startPrank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidSwapData.selector);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    function test_fill_revert_swap_deadline_passed() public {
        ERC20Mock inputToken = new ERC20Mock();
        inputToken.mint(solver, OUTPUT_AMOUNT * 10);
        outputToken.mint(address(mockRouter), OUTPUT_AMOUNT * 10);

        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        bytes memory fillerData = abi.encode(
            IFullSettler.SwapData({
                poolFee: POOL_FEE,
                inputToken: address(inputToken),
                inputAmount: SWAP_INPUT_AMOUNT,
                swapDeadline: uint32(block.timestamp - 1),
                refundAddress: solver
            })
        );

        vm.startPrank(solver);
        inputToken.approve(address(destinationSettler), SWAP_INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__TimestampPassed.selector);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    // ============================================================================
    // ---------------------- Receive & Getter Tests -----------------------------
    // ============================================================================

    function test_receive_revert_non_weth_sender() public {
        // Only i_WETH may push ETH to this contract; any other sender should revert
        vm.deal(address(this), 1);
        (bool ok, bytes memory returnData) = address(destinationSettler).call{value: 1}("");
        assertFalse(ok);
        assertEq(bytes4(returnData), IFullSettler.FullSettler__InvalidCall.selector);
    }

    function test_getter_fill_records_before_and_after_fill() public {
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        // Before fill the record is empty
        assertEq(destinationSettler.fillRecords(orderId), bytes32(0));

        vm.startPrank(solver);
        outputToken.approve(address(destinationSettler), OUTPUT_AMOUNT);
        destinationSettler.fill(orderId, originData, "");
        vm.stopPrank();

        // After fill the record is a non-zero hash
        assertNotEq(destinationSettler.fillRecords(orderId), bytes32(0));
    }

    // ============================================================================
    // -------------------- Fill with Native Output Tests ------------------------
    // ============================================================================

    function test_fill_native_output_with_swap_success() public {
        // Build order with NATIVE_TOKEN as output
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.outputToken = NATIVE_TOKEN;
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        // Router will consume all SWAP_INPUT_AMOUNT of swapInputToken
        mockRouter.setAmountInToReturn(SWAP_INPUT_AMOUNT);

        bytes memory fillerData = abi.encode(
            IFullSettler.SwapData({
                poolFee: POOL_FEE,
                inputToken: address(swapInputToken),
                inputAmount: SWAP_INPUT_AMOUNT,
                swapDeadline: uint32(block.timestamp + 60),
                refundAddress: solver
            })
        );

        uint256 recipientBalanceBefore = recipient.balance;

        vm.startPrank(solver);
        swapInputToken.approve(address(destinationSettler), SWAP_INPUT_AMOUNT);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();

        // Recipient received OUTPUT_AMOUNT of native ETH
        assertEq(recipient.balance, recipientBalanceBefore + OUTPUT_AMOUNT);
    }

    function test_fill_native_output_with_swap_revert_transfer_failed() public {
        EthRejecter ethRejecter = new EthRejecter();

        // Build order with NATIVE_TOKEN as output, recipient = EthRejecter
        IFullSettler.OrderData memory orderData = _createDefaultOrderData();
        orderData.outputToken = NATIVE_TOKEN;
        orderData.recipient = address(ethRejecter).toBytes32();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        mockRouter.setAmountInToReturn(SWAP_INPUT_AMOUNT);

        bytes memory fillerData = abi.encode(
            IFullSettler.SwapData({
                poolFee: POOL_FEE,
                inputToken: address(swapInputToken),
                inputAmount: SWAP_INPUT_AMOUNT,
                swapDeadline: uint32(block.timestamp + 60),
                refundAddress: solver
            })
        );

        vm.startPrank(solver);
        swapInputToken.approve(address(destinationSettler), SWAP_INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__TransferFailed.selector);
        destinationSettler.fill(orderId, originData, fillerData);
        vm.stopPrank();
    }

    // ============================================================================
    // -------------------------- Helper Functions ------------------------------
    // ============================================================================

    /// @notice Creates OrderData with default correct values (fillDeadline 1 day from now)
    /// @dev OrderData includes destinationSettler which is set to the destinationSettler contract address
    function _createDefaultOrderData() internal view returns (IFullSettler.OrderData memory) {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        return IFullSettler.OrderData({
            user: user,
            fillDeadline: fillDeadline,
            inputToken: address(0),
            inputAmount: INPUT_AMOUNT,
            outputToken: address(outputToken),
            outputAmount: OUTPUT_AMOUNT,
            originChainId: ORIGIN_CHAIN_ID,
            destinationChainId: DESTINATION_CHAIN_ID,
            recipient: recipient.toBytes32(),
            destinationSettler: address(destinationSettler).toBytes32(),
            subtensorData: "",
            refundTo: address(0),
            nonce: 0
        });
    }
}
