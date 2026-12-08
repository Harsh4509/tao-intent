// SPDX-License-Identifier: MIT
pragma solidity ^0.8.16;

import {Test} from "forge-std/Test.sol";
import {Vm} from "forge-std/Vm.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

// Internal Contracts

import {
    IOriginSettler,
    GaslessCrossChainOrder,
    OnchainCrossChainOrder,
    ResolvedCrossChainOrder,
    Output,
    FillInstruction
} from "../../src/interfaces/external/ERC7683.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {SettlerCommonLib} from "../../src/libraries/SettlerCommonLib.sol";
import {MockBridgeSettler} from "../../test/mocks/MockBridgeSettler.sol";
import {MockUSDC} from "../../test/mocks/MockUSDC.sol";
import {MockRouter} from "../../test/utils/MockRouter.sol";
import {MockWETH} from "../../test/utils/MockWETH.sol";
import {ReentrantERC20} from "../../test/utils/ReentrantERC20.sol";
import {TestableOriginSettler} from "../../test/utils/TestableOriginSettler.sol";
import {TaoFullSettler} from "../../src/contracts/bridge-specific-settlers/TaoFullSettler.sol";
import {ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";

contract OriginSettlerTest is Test {
    using AddressToBytes32 for address;
    using AddressToBytes32 for bytes32;
    using SettlerCommonLib for IFullSettler.OrderData;

    MockBridgeSettler public originSettler;
    ERC20Mock public inputToken;
    ERC20Mock public swapInputToken;
    MockRouter public mockRouter;
    address public settlementChainUsdc = makeAddr("settlementChainUsdc");
    address public weth;
    uint256 public ORIGIN_CHAIN_ID;
    uint256 public constant DESTINATION_CHAIN_ID = 2;
    uint256 public constant SETTLEMENT_CHAIN_ID = 5;
    uint256 public constant SUBTENSOR_CHAIN_ID = 945;
    bytes32 public constant DESTINATION_SETTLER = 0x1234567890123456789012345678901234567890123456789012345678901234;

    address public user = makeAddr("user");
    address public admin = makeAddr("admin");
    address public recipient = makeAddr("recipient");
    address public rootSettler = makeAddr("rootSettler");

    uint256 public constant INPUT_AMOUNT = 1000;
    uint256 public constant SWAP_INPUT_AMOUNT = 500;
    uint256 public constant OUTPUT_AMOUNT = 2000;
    address constant NATIVE_TOKEN = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    function setUp() public {
        ORIGIN_CHAIN_ID = block.chainid;

        weth = address(new MockWETH());

        inputToken = new ERC20Mock();
        swapInputToken = new ERC20Mock();

        // Mock router
        mockRouter = new MockRouter();
        mockRouter.setAmountOutToReturn(INPUT_AMOUNT);
        inputToken.mint(address(mockRouter), INPUT_AMOUNT * 10);

        originSettler = new MockBridgeSettler(
            address(inputToken),
            SETTLEMENT_CHAIN_ID,
            address(settlementChainUsdc),
            weth,
            admin,
            rootSettler,
            SUBTENSOR_CHAIN_ID
        );

        // Set configuration as admin
        vm.startPrank(admin);
        originSettler.setDestinationSettler(DESTINATION_CHAIN_ID, DESTINATION_SETTLER);
        originSettler.setRouter(address(mockRouter));
        vm.stopPrank();

        // Mint tokens to user
        inputToken.mint(user, INPUT_AMOUNT * 10);
        swapInputToken.mint(user, SWAP_INPUT_AMOUNT * 10);
    }

    // ============================================================================
    // -------------------------- Setter Functions ------------------------------
    // ============================================================================

    function test_set_destination_settler() public {
        bytes32 newDestinationSettler = 0x5678901234567890123456789012345678901234567890123456789012345678;

        vm.prank(admin);
        originSettler.setDestinationSettler(DESTINATION_CHAIN_ID, newDestinationSettler);
        assertEq(originSettler.chainToDestinationSettler(DESTINATION_CHAIN_ID), newDestinationSettler);
    }

    function test_set_destination_settler_unauthorized() public {
        bytes32 newDestinationSettler = 0x5678901234567890123456789012345678901234567890123456789012345678;

        vm.prank(user);
        vm.expectRevert();
        originSettler.setDestinationSettler(DESTINATION_CHAIN_ID, newDestinationSettler);
    }

    function test_set_router() public {
        address newRouter = makeAddr("newRouter");

        vm.prank(admin);
        originSettler.setRouter(newRouter);
        assertEq(originSettler.router(), newRouter);
    }

    function test_set_router_unauthorized() public {
        address newRouter = makeAddr("newRouter");

        vm.prank(user);
        vm.expectRevert();
        originSettler.setRouter(newRouter);
    }

    function test_set_protocol_fee_bps() public {
        uint16 newProtocolFeeBps = 100; // 1%

        vm.prank(admin);
        originSettler.setProtocolFeeBps(newProtocolFeeBps);
        assertEq(originSettler.protocolFeeBps(), newProtocolFeeBps);
    }

    function test_set_protocol_fee_bps_unauthorized() public {
        uint16 newProtocolFeeBps = 100;

        vm.prank(user);
        vm.expectRevert();
        originSettler.setProtocolFeeBps(newProtocolFeeBps);
    }

    function test_set_protocol_fee_bps_exceeds_max() public {
        uint16 invalidProtocolFeeBps = 10_001; // > 100%

        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__InvalidConfig.selector);
        originSettler.setProtocolFeeBps(invalidProtocolFeeBps);
    }

    function test_get_protocol_fee_bps() public view {
        assertEq(originSettler.protocolFeeBps(), 0);
    }

    function test_get_balance_in_fees() public view {
        assertEq(originSettler.balanceInFees(), 0);
    }

    // ============================================================================
    // -------------------------- Constructor Validation --------------------------
    // ============================================================================

    function test_constructor_revert_zero_usdc_address() public {
        vm.expectRevert(IFullSettler.FullSettler__InvalidConfig.selector);
        new MockBridgeSettler(
            address(0), SETTLEMENT_CHAIN_ID, address(settlementChainUsdc), weth, admin, rootSettler, SUBTENSOR_CHAIN_ID
        );
    }

    function test_constructor_revert_zero_settlement_chain_usdc_address() public {
        vm.expectRevert(IFullSettler.FullSettler__InvalidConfig.selector);
        new MockBridgeSettler(
            address(inputToken), SETTLEMENT_CHAIN_ID, address(0), weth, admin, rootSettler, SUBTENSOR_CHAIN_ID
        );
    }

    function test_constructor_revert_settlement_chain_id_is_zero() public {
        vm.expectRevert(IFullSettler.FullSettler__InvalidConfig.selector);
        new MockBridgeSettler(
            address(inputToken), 0, address(settlementChainUsdc), weth, admin, rootSettler, SUBTENSOR_CHAIN_ID
        );
    }

    function test_constructor_revert_zero_weth_address() public {
        vm.expectRevert(IFullSettler.FullSettler__InvalidConfig.selector);
        new MockBridgeSettler(
            address(inputToken),
            SETTLEMENT_CHAIN_ID,
            address(settlementChainUsdc),
            address(0),
            admin,
            rootSettler,
            SUBTENSOR_CHAIN_ID
        );
    }

    function test_constructor_revert_zero_root_settler_address() public {
        vm.expectRevert(IFullSettler.FullSettler__InvalidConfig.selector);
        new MockBridgeSettler(
            address(inputToken),
            SETTLEMENT_CHAIN_ID,
            address(settlementChainUsdc),
            weth,
            admin,
            address(0),
            SUBTENSOR_CHAIN_ID
        );
    }

    function test_constructor_revert_zero_subtensor_chain_id() public {
        vm.expectRevert(IFullSettler.FullSettler__InvalidConfig.selector);
        new MockBridgeSettler(
            address(inputToken), SETTLEMENT_CHAIN_ID, address(settlementChainUsdc), weth, admin, rootSettler, 0
        );
    }

    function test_constructor_revert_zero_default_admin_address() public {
        vm.expectRevert(IFullSettler.FullSettler__InvalidConfig.selector);
        new MockBridgeSettler(
            address(inputToken), SETTLEMENT_CHAIN_ID, address(settlementChainUsdc), weth, address(0), rootSettler, 0
        );
    }

    // ============================================================================
    // -------------------------- Getter Functions ------------------------------
    // ============================================================================

    function test_getter_usdc_address() public view {
        assertEq(originSettler.i_usdcAddress(), address(inputToken));
    }

    function test_getter_root_settler_address() public view {
        assertEq(originSettler.i_rootSettlerAddress(), rootSettler);
    }

    function test_getter_router() public view {
        assertEq(originSettler.router(), address(mockRouter));
    }

    function test_getter_settlement_chain_id() public view {
        assertEq(originSettler.i_settlementChainId(), SETTLEMENT_CHAIN_ID);
    }

    function test_getter_settlement_chain_usdc_address() public view {
        assertEq(originSettler.i_settlementChainUsdcAddress(), address(settlementChainUsdc));
    }

    function test_getter_chain_to_destination_settler() public view {
        assertEq(originSettler.chainToDestinationSettler(DESTINATION_CHAIN_ID), DESTINATION_SETTLER);
    }

    function test_getter_order_status() public view {
        bytes32 nonExistentOrderId = keccak256("non-existent");
        assertEq(uint256(originSettler.orderStatus(nonExistentOrderId)), 0); // OrderStatus.None = 0
    }

    // ============================================================================
    // ----------------------------- Open Method Tests ---------------------------
    // ============================================================================

    function test_open_success() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        // Create InputOrderData for the order
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        // Create OrderData with destinationSettler for orderId calculation
        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        bytes32 orderId = orderData.orderIdentifier();

        // Build expected ResolvedCrossChainOrder
        Output[] memory expectedMaxSpent = new Output[](1);
        expectedMaxSpent[0] = Output({
            token: address(settlementChainUsdc).toBytes32(),
            amount: OUTPUT_AMOUNT,
            recipient: recipient.toBytes32(),
            chainId: DESTINATION_CHAIN_ID
        });

        Output[] memory expectedMinReceived = new Output[](1);
        expectedMinReceived[0] = Output({
            token: address(settlementChainUsdc).toBytes32(),
            amount: INPUT_AMOUNT,
            recipient: bytes32(0),
            chainId: SETTLEMENT_CHAIN_ID
        });

        FillInstruction[] memory expectedFillInstructions = new FillInstruction[](1);
        expectedFillInstructions[0] = FillInstruction({
            destinationChainId: uint64(DESTINATION_CHAIN_ID),
            destinationSettler: DESTINATION_SETTLER,
            originData: abi.encode(orderData)
        });

        ResolvedCrossChainOrder memory expectedResolvedOrder = ResolvedCrossChainOrder({
            user: user,
            originChainId: ORIGIN_CHAIN_ID,
            openDeadline: type(uint32).max,
            fillDeadline: fillDeadline,
            orderId: orderId,
            maxSpent: expectedMaxSpent,
            minReceived: expectedMinReceived,
            fillInstructions: expectedFillInstructions
        });

        // Approve tokens and open order
        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);

        // Expect the Open event
        vm.expectEmit(true, false, false, true);
        emit IOriginSettler.Open(orderId, expectedResolvedOrder);

        // Open order
        originSettler.open(order);
        vm.stopPrank();

        // Verify order status
        assertEq(uint256(originSettler.orderStatus(orderId)), 1); // OrderStatus.Deposited = 1
        assertEq(inputToken.balanceOf(address(originSettler)), INPUT_AMOUNT);
    }

    /// @notice Documents the desired behavior that a user should be able to
    ///         open the same logical order twice (e.g. repeat the same swap)
    ///         without the second call reverting, by assigning unique orderIds
    ///         internally (e.g. via a global nonce). This test currently fails
    ///         because the implementation derives orderId solely from order data.
    function test_open_allows_repeated_identical_orders_with_distinct_ids() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        // Build a valid order that the user wants to repeat identically.
        OnchainCrossChainOrder memory order = _createValidOrder(fillDeadline);

        // First open: should succeed and escrow INPUT_AMOUNT.
        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        originSettler.open(order);
        vm.stopPrank();

        assertEq(originSettler.balanceEscrowed(), INPUT_AMOUNT);

        // Second open of the *same* order: in the desired design this should
        // also succeed, creating a new orderId internally and doubling escrow.
        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        originSettler.open(order);
        vm.stopPrank();

        // With unique orderIds both opens would be tracked and escrow doubled.
        assertEq(originSettler.balanceEscrowed(), INPUT_AMOUNT * 2);
    }

    function test_open_revert_not_supported_input_token_to_swap_from() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        address swapToken = makeAddr("swapToken");

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputTokenToSwapFrom = swapToken; // Non-zero address

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        originSettler.open(order);
    }

    function test_open_revert_not_supported_input_amount_to_swap_from() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputAmountToSwapFrom = 100; // Non-zero amount

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        originSettler.open(order);
    }

    function test_open_success_stake_subtensorData_non_native_non_wrapped_output_token_when_not_subtensor_destination()
        public
    {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.subtensorData = _createSubtensorData();
        inputOrderData.outputToken = address(settlementChainUsdc);

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_revert_invalid_subtensor_operation_type() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        vm.prank(admin);
        originSettler.setDestinationSettler(SUBTENSOR_CHAIN_ID, DESTINATION_SETTLER);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.destinationChainId = SUBTENSOR_CHAIN_ID;
        inputOrderData.outputToken = NATIVE_TOKEN;
        inputOrderData.subtensorData = abi.encode(uint256(3));

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_revert_transfer_tao_subtensor_data_too_short() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        vm.prank(admin);
        originSettler.setDestinationSettler(SUBTENSOR_CHAIN_ID, DESTINATION_SETTLER);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.destinationChainId = SUBTENSOR_CHAIN_ID;
        inputOrderData.outputToken = NATIVE_TOKEN;
        inputOrderData.subtensorData = abi.encode(uint256(2));

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_revert_transfer_tao_zero_coldkey() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        vm.prank(admin);
        originSettler.setDestinationSettler(SUBTENSOR_CHAIN_ID, DESTINATION_SETTLER);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.destinationChainId = SUBTENSOR_CHAIN_ID;
        inputOrderData.outputToken = NATIVE_TOKEN;
        inputOrderData.subtensorData = abi.encode(
            TaoFullSettler.SubtensorData({
                operationType: TaoFullSettler.SubtensorOperation.TransferTao,
                netuid: 0,
                delegatorHotkey: bytes32(0),
                recipientColdkey: bytes32(0),
                amount: 0
            })
        );

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__InvalidRecipient.selector);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_revert_stake_subtensorData_non_native_non_wrapped_output_token_for_subtensor_destination()
        public
    {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        vm.prank(admin);
        originSettler.setDestinationSettler(SUBTENSOR_CHAIN_ID, DESTINATION_SETTLER);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.destinationChainId = SUBTENSOR_CHAIN_ID;
        inputOrderData.subtensorData = _createSubtensorData();
        inputOrderData.outputToken = address(settlementChainUsdc);

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_success_stake_subtensorData_with_native_output_token() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        vm.prank(admin);
        originSettler.setDestinationSettler(SUBTENSOR_CHAIN_ID, DESTINATION_SETTLER);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.destinationChainId = SUBTENSOR_CHAIN_ID;
        inputOrderData.subtensorData = _createSubtensorData();
        inputOrderData.outputToken = NATIVE_TOKEN;

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_success_stake_subtensorData_with_wrapped_output_token() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        vm.prank(admin);
        originSettler.setDestinationSettler(SUBTENSOR_CHAIN_ID, DESTINATION_SETTLER);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.destinationChainId = SUBTENSOR_CHAIN_ID;
        inputOrderData.subtensorData = _createSubtensorData();
        inputOrderData.outputToken = weth;

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        originSettler.open(order);
        vm.stopPrank();
    }

    /// @dev wst is a normal ERC-20 output. Empty `subtensorData` must not force a stake op.
    function test_open_wstTao_empty_subtensorData_escrows_usdc() public {
        _openWstOutput(address(new ERC20Mock()), "");
    }

    function test_open_wstAlpha_empty_subtensorData_escrows_usdc() public {
        _openWstOutput(address(new ERC20Mock()), "");
    }

    /// @dev `operationType == None` (first word 0) must not require native or wrapped output.
    function test_open_wst_none_operationType_allows_erc20_output() public {
        _openWstOutput(address(new ERC20Mock()), abi.encode(uint256(0)));
    }

    // ============================================================================
    // ------------------------- Open with swap Tests -----------------------------
    // ============================================================================

    function test_open_success_with_swap_x() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        uint256 expectedFee = (INPUT_AMOUNT * PROTOCOL_FEE_BPS) / 10_000;
        uint256 amountAfterFee = INPUT_AMOUNT - expectedFee;

        vm.prank(admin);
        originSettler.setProtocolFeeBps(PROTOCOL_FEE_BPS);

        IFullSettler.InputOrderData memory inputOrderData = _createSwapInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        bytes32 orderId = _calculateOrderIdAfterFee(inputOrderData, fillDeadline, amountAfterFee);

        _openOrderWithSwap(order, SWAP_INPUT_AMOUNT);

        assertEq(uint256(originSettler.orderStatus(orderId)), 1);
        assertEq(swapInputToken.balanceOf(address(originSettler)), 0);
        assertEq(inputToken.balanceOf(address(originSettler)), INPUT_AMOUNT);
        assertEq(swapInputToken.balanceOf(address(mockRouter)), SWAP_INPUT_AMOUNT);
    }

    function test_open_success_with_swap_returns_more_than_minimum() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        uint256 extraOut = 100;
        uint256 amountOut = INPUT_AMOUNT + extraOut;

        mockRouter.setAmountOutToReturn(amountOut);
        inputToken.mint(address(mockRouter), amountOut * 2);

        IFullSettler.InputOrderData memory inputOrderData = _createSwapInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        inputOrderData.inputAmount = amountOut;
        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        bytes32 orderId = orderData.orderIdentifier();

        _openOrderWithSwap(order, INPUT_AMOUNT);

        assertEq(uint256(originSettler.orderStatus(orderId)), 1);
        assertEq(inputToken.balanceOf(address(originSettler)), amountOut);
        assertEq(swapInputToken.balanceOf(address(mockRouter)), SWAP_INPUT_AMOUNT);
    }

    function test_open_revert_swap_router_not_set() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        vm.prank(admin);
        originSettler.setRouter(address(0));

        IFullSettler.InputOrderData memory inputOrderData = _createSwapInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        swapInputToken.approve(address(originSettler), INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__SwapRouterNotSet.selector);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_revert_swap_deadline_passed() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createSwapInputOrderData();
        inputOrderData.swapDeadline = uint32(block.timestamp - 1);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        swapInputToken.approve(address(originSettler), SWAP_INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__TimestampPassed.selector);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_revert_swap_insufficient_output() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        mockRouter.setAmountOutToReturn(INPUT_AMOUNT - 1);
        inputToken.mint(address(mockRouter), INPUT_AMOUNT);

        IFullSettler.InputOrderData memory inputOrderData = _createSwapInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        swapInputToken.approve(address(originSettler), INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__SwapAmountTooLow.selector);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_revert_invalid_order_data_type() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();

        OnchainCrossChainOrder memory order = OnchainCrossChainOrder({
            fillDeadline: fillDeadline,
            orderDataType: bytes32(uint256(123)), // Wrong typehash
            orderData: abi.encode(inputOrderData)
        });

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidOrderDataType.selector);
        originSettler.open(order);
    }

    struct LegacyInputOrderData {
        address user;
        address inputTokenToSwapFrom;
        uint24 poolFee;
        uint256 inputAmountToSwapFrom;
        uint32 swapDeadline;
        address inputToken;
        uint256 inputAmount;
        address outputToken;
        uint256 outputAmount;
        uint256 destinationChainId;
        bytes32 recipient;
        uint16 maxProtocolFeeBps;
        bytes subtensorData;
    }

    function test_open_revert_previous_input_order_layout() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory current = _createDefaultInputOrderData();
        LegacyInputOrderData memory legacy = LegacyInputOrderData({
            user: current.user,
            inputTokenToSwapFrom: current.inputTokenToSwapFrom,
            poolFee: current.poolFee,
            inputAmountToSwapFrom: current.inputAmountToSwapFrom,
            swapDeadline: current.swapDeadline,
            inputToken: current.inputToken,
            inputAmount: current.inputAmount,
            outputToken: current.outputToken,
            outputAmount: current.outputAmount,
            destinationChainId: current.destinationChainId,
            recipient: current.recipient,
            maxProtocolFeeBps: current.maxProtocolFeeBps,
            subtensorData: new bytes(160)
        });

        IFullSettler.InputOrderData memory decoded = abi.decode(abi.encode(legacy), (IFullSettler.InputOrderData));
        assertEq(decoded.refundTo, address(160));
        assertEq(decoded.user, user);
        assertEq(decoded.subtensorData.length, 160);

        OnchainCrossChainOrder memory order = OnchainCrossChainOrder({
            fillDeadline: fillDeadline,
            orderDataType: originSettler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(legacy)
        });

        vm.expectRevert(IFullSettler.FullSettler__InvalidOrderDataType.selector);
        originSettler.resolve(order);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidOrderDataType.selector);
        originSettler.open(order);
    }

    function test_open_canonical_encoding_with_subtensor_data() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.subtensorData = new bytes(160);

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_revert_invalid_order_user() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        address wrongUser = address(0x999);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.user = wrongUser; // Different from msg.sender

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidOrderUser.selector);
        originSettler.open(order);
    }

    function test_open_revert_timestamp_passed() public {
        uint32 fillDeadline = uint32(block.timestamp - 1); // Already passed

        OnchainCrossChainOrder memory order = _createValidOrder(fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__TimestampPassed.selector);
        originSettler.open(order);
    }

    function test_open_revert_fill_deadline_more_than_one_day() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days + 1);

        OnchainCrossChainOrder memory order = _createValidOrder(fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__FillDeadlineTooFar.selector);
        originSettler.open(order);
    }

    function test_open_succeeds_fill_deadline_exactly_one_day() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        OnchainCrossChainOrder memory order = _createValidOrder(fillDeadline);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_resolve_revert_fill_deadline_more_than_one_day() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days + 1);
        OnchainCrossChainOrder memory order = _createValidOrder(fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__FillDeadlineTooFar.selector);
        originSettler.resolve(order);
    }

    function test_open_zero_recipient_succeeds() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.recipient = bytes32(0);

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_revert_refundTo_zero() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.refundTo = address(0);

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidRefundTo.selector);
        originSettler.open(order);
    }

    function test_open_revert_refundTo_settler() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.refundTo = address(originSettler);

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidRefundTo.selector);
        originSettler.open(order);
    }

    function test_open_revert_non_canonical_partial_zero_recipient() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        // Create a bytes32 where leftmost 12 bytes are non-zero but rightmost 20 bytes are zero
        // This is: 0x1234567890123456789012000000000000000000000000000000000000000000
        bytes32 invalidRecipient = bytes32(uint256(0x1234567890123456789012) << 160);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.recipient = invalidRecipient; // Rightmost 20 bytes are zero

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__NonCanonicalRecipient.selector);
        originSettler.open(order);
    }

    function test_open_revert_non_canonical_recipient() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        // Same lower 20-byte address payload as `recipient`, but with non-zero high 12 bytes.
        bytes32 nonCanonicalRecipient = bytes32((uint256(0x1234) << 240) | uint256(uint160(recipient)));

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.recipient = nonCanonicalRecipient;

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__NonCanonicalRecipient.selector);
        originSettler.open(order);
    }

    function test_open_revert_destination_settler_not_set() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        // Use a destination chain that has no settler configured (setUp only sets DESTINATION_CHAIN_ID)
        uint256 chainWithoutSettler = 999;
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.destinationChainId = chainWithoutSettler;

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__DestinationSettlerNotSet.selector);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_revert_invalid_input_token() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputToken = address(0); // Zero address

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidInputToken.selector);
        originSettler.open(order);
    }

    function test_open_revert_invalid_input_amount() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputAmount = 0; // Zero amount

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        originSettler.open(order);
    }

    function test_open_revert_insufficient_allowance() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        OnchainCrossChainOrder memory order = _createValidOrder(fillDeadline);

        // Don't approve tokens or approve insufficient amount
        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT - 1);

        vm.expectRevert(); // ERC20InsufficientAllowance
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_open_revert_insufficient_balance() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        // Approve tokens but user doesn't have enough balance
        address poorUser = address(0x888);
        vm.prank(poorUser);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.user = poorUser;

        OnchainCrossChainOrder memory poorOrder = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(poorUser);
        vm.expectRevert(); // ERC20InsufficientBalance
        originSettler.open(poorOrder);
    }

    // Malicious token reenters open() during transferFrom; reentrant call reverts with ReentrancyGuardReentrantCall
    function test_open_revert_reentrancy_detected() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        // Create malicious token with a placeholder target (updated after settler is deployed)
        ReentrantERC20 maliciousToken = new ReentrantERC20(address(0));
        address wethPlaceholder = makeAddr("wethPlaceholder");

        // Deploy testable settler with the malicious token as its USDC address
        TestableOriginSettler testableSettler = new TestableOriginSettler(
            address(maliciousToken),
            SETTLEMENT_CHAIN_ID,
            address(settlementChainUsdc),
            wethPlaceholder,
            address(this),
            rootSettler,
            SUBTENSOR_CHAIN_ID
        );

        // Point the malicious token at the deployed settler
        maliciousToken.setTargetContract(address(testableSettler));
        testableSettler.setDestinationSettler(DESTINATION_CHAIN_ID, DESTINATION_SETTLER);
        maliciousToken.mint(user, INPUT_AMOUNT);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputToken = address(maliciousToken); // must equal i_usdcAddress

        OnchainCrossChainOrder memory order = OnchainCrossChainOrder({
            fillDeadline: fillDeadline,
            orderDataType: testableSettler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(inputOrderData)
        });

        maliciousToken.setOrder(order);

        vm.startPrank(user);
        maliciousToken.approve(address(testableSettler), INPUT_AMOUNT);
        vm.expectRevert(ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        testableSettler.open(order);
        vm.stopPrank();
    }

    // ============================================================================
    // ------------------------- Protocol Fee Tests ------------------------------
    // ============================================================================

    uint16 public constant PROTOCOL_FEE_BPS = 30; // 0.3%

    function test_open_revert_protocol_fee_exceeds_maxProtocolFeeBps() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        vm.prank(admin);
        originSettler.setProtocolFeeBps(100);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.maxProtocolFeeBps = 99;

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__ProtocolFeeExceedsMax.selector);
        originSettler.open(order);
        vm.stopPrank();
    }

    function test_resolve_revert_protocol_fee_exceeds_maxProtocolFeeBps() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        vm.prank(admin);
        originSettler.setProtocolFeeBps(100);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.maxProtocolFeeBps = 99;

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.expectRevert(IFullSettler.FullSettler__ProtocolFeeExceedsMax.selector);
        originSettler.resolve(order);
    }

    function test_resolve_protocol_fee_at_maxProtocolFeeBps() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        vm.prank(admin);
        originSettler.setProtocolFeeBps(100);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.maxProtocolFeeBps = 100;

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        uint256 expectedFee = (INPUT_AMOUNT * 100) / 10_000;
        uint256 amountAfterFee = INPUT_AMOUNT - expectedFee;

        ResolvedCrossChainOrder memory resolved = originSettler.resolve(order);

        assertEq(resolved.minReceived[0].amount, amountAfterFee);
        assertEq(resolved.fillDeadline, fillDeadline);
    }

    function test_open_protocol_fee_at_maxProtocolFeeBps() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        vm.prank(admin);
        originSettler.setProtocolFeeBps(100);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.maxProtocolFeeBps = 100;

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        uint256 expectedFee = (INPUT_AMOUNT * 100) / 10_000;
        uint256 amountAfterFee = INPUT_AMOUNT - expectedFee;
        bytes32 orderId = _calculateOrderIdAfterFee(inputOrderData, fillDeadline, amountAfterFee);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        originSettler.open(order);
        vm.stopPrank();

        assertEq(uint256(originSettler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Deposited));
        assertEq(originSettler.orderFee(orderId), expectedFee);
    }

    function test_open_with_protocol_fee_collects_fees() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        uint256 expectedFee = (INPUT_AMOUNT * PROTOCOL_FEE_BPS) / 10_000;
        uint256 amountAfterFee = INPUT_AMOUNT - expectedFee;

        vm.prank(admin);
        originSettler.setProtocolFeeBps(PROTOCOL_FEE_BPS);

        IFullSettler.InputOrderData memory inputOrderData = _createSwapInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        _openOrderWithSwap(order, INPUT_AMOUNT);

        bytes32 orderId = _calculateOrderIdAfterFee(inputOrderData, fillDeadline, amountAfterFee);

        // Verify fees were collected
        assertEq(originSettler.balanceInFees(), expectedFee);
        // Verify the contract received the full swap amount (fee is tracked separately in balanceInFees)
        assertEq(inputToken.balanceOf(address(originSettler)), INPUT_AMOUNT);
        assertEq(uint256(originSettler.orderStatus(orderId)), 1);
    }

    function test_open_with_protocol_fee_no_swap() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        uint256 expectedFee = (INPUT_AMOUNT * PROTOCOL_FEE_BPS) / 10_000;
        uint256 amountAfterFee = INPUT_AMOUNT - expectedFee;

        vm.prank(admin);
        originSettler.setProtocolFeeBps(PROTOCOL_FEE_BPS);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        _openOrderWithDirectTransfer(order, INPUT_AMOUNT);

        bytes32 orderId = _calculateOrderIdAfterFee(inputOrderData, fillDeadline, amountAfterFee);

        // Verify fees were collected
        // Verify the contract received the full input amount (fee is tracked separately in balanceInFees)
        assertEq(originSettler.balanceInFees(), expectedFee);
        assertEq(inputToken.balanceOf(address(originSettler)), INPUT_AMOUNT);
        assertEq(uint256(originSettler.orderStatus(orderId)), 1);
    }

    function test_open_with_protocol_fee_multiple_orders() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        uint256 orderCount = 3;
        uint256 expectedFeePerOrder = (INPUT_AMOUNT * PROTOCOL_FEE_BPS) / 10_000;
        uint256 totalExpectedFees = expectedFeePerOrder * orderCount;

        vm.prank(admin);
        originSettler.setProtocolFeeBps(PROTOCOL_FEE_BPS);

        vm.startPrank(user);
        swapInputToken.approve(address(originSettler), INPUT_AMOUNT * orderCount);

        for (uint256 i = 0; i < orderCount; i++) {
            IFullSettler.InputOrderData memory inputOrderData = _createSwapInputOrderData();
            uint32 uniqueFillDeadline = uint32(fillDeadline - i);
            OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uniqueFillDeadline);
            originSettler.open(order);
        }
        vm.stopPrank();

        // Verify fees accumulated across all orders
        assertEq(originSettler.balanceInFees(), totalExpectedFees);
        // Verify total balance is correct (all orders received INPUT_AMOUNT each, fees tracked separately)
        assertEq(inputToken.balanceOf(address(originSettler)), INPUT_AMOUNT * orderCount);
    }

    /// @dev With protocol fees, resolve() applies the same net `inputAmount` as open(). FullSettler.resolve keeps
    ///      `OrderData.nonce == 0` for the preview `orderId`; open() assigns `orderNonce` first, so on-chain orderId
    ///      and `originData` differ only by nonce — abi.encode of the full ResolvedCrossChainOrder is not expected to match.
    function test_resolve_matches_open_when_protocol_fee_applies() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        // Enable protocol fee so _collectInputTokens mutates inputAmount before open() hashes it.
        vm.prank(admin);
        originSettler.setProtocolFeeBps(PROTOCOL_FEE_BPS);

        // Build order once and use it for both resolve() and open().
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        uint256 amountAfterFee = INPUT_AMOUNT - (INPUT_AMOUNT * PROTOCOL_FEE_BPS) / 10_000;
        ResolvedCrossChainOrder memory resolvedViaResolve = originSettler.resolve(order);

        // ResolvedCrossChainOrder as emitted by Open event during open()
        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        vm.recordLogs();
        originSettler.open(order);
        vm.stopPrank();

        Vm.Log[] memory entries = vm.getRecordedLogs();
        Vm.Log memory openLog = entries[entries.length - 1];
        bytes32 orderIdFromOpen = openLog.topics[1];
        ResolvedCrossChainOrder memory resolvedViaOpen = abi.decode(openLog.data, (ResolvedCrossChainOrder));

        assertEq(orderIdFromOpen, _calculateOrderIdAfterFee(inputOrderData, fillDeadline, amountAfterFee));
        assertEq(resolvedViaResolve.minReceived[0].amount, amountAfterFee);
        assertEq(resolvedViaOpen.minReceived[0].amount, amountAfterFee);
        assertEq(resolvedViaResolve.fillDeadline, resolvedViaOpen.fillDeadline);
        assertEq(
            resolvedViaResolve.fillInstructions[0].destinationSettler,
            resolvedViaOpen.fillInstructions[0].destinationSettler
        );
    }

    // ============================================================================
    // ------------------------- sendFundsToSettlementChain Tests -----------------
    // ============================================================================

    function test_sendFundsToSettlementChain_reverts_if_insufficient_escrowed_balance() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        uint256 orderAmount = INPUT_AMOUNT;
        uint256 sendAmount = orderAmount + 1; // More than escrowed

        // Open an order to create some escrowed balance
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        _openOrderWithDirectTransfer(order, orderAmount);

        // Verify balanceEscrowed is set
        assertEq(originSettler.balanceEscrowed(), orderAmount);

        // Try to send more than escrowed
        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__InsufficientEscrowedBalance.selector);
        originSettler.sendFundsToSettlementChain(1, sendAmount, 0);
    }

    function test_sendFundsToSettlementChain_reverts_if_no_escrowed_balance() public {
        // No orders opened, so balanceEscrowed should be 0
        assertEq(originSettler.balanceEscrowed(), 0);

        // Try to send funds when nothing is escrowed
        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__InsufficientEscrowedBalance.selector);
        originSettler.sendFundsToSettlementChain(1, INPUT_AMOUNT, 0);
    }

    function test_sendFundsToSettlementChain_reverts_if_insufficient_fee_balance() public {
        uint256 feeAmount = 1;
        assertEq(originSettler.balanceInFees(), 0);

        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        originSettler.sendFundsToSettlementChain(1, 0, feeAmount);
    }

    function test_sendFundsToSettlementChain_succeeds_with_exact_escrowed_balance() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        uint256 orderAmount = INPUT_AMOUNT;

        // Open an order to create escrowed balance
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        _openOrderWithDirectTransfer(order, orderAmount);

        uint256 balanceEscrowedBefore = originSettler.balanceEscrowed();
        uint256 settlerBalanceBefore = inputToken.balanceOf(address(originSettler));
        uint256 rootSettlerBalanceBefore = inputToken.balanceOf(rootSettler);

        assertEq(balanceEscrowedBefore, orderAmount);

        // Send exact amount escrowed - should succeed
        vm.prank(admin);
        originSettler.sendFundsToSettlementChain(1, orderAmount, 0);

        // Verify balanceEscrowed decreased
        assertEq(originSettler.balanceEscrowed(), 0);
        // Verify tokens were transferred (MockBridgeSettler transfers to rootSettler)
        assertEq(inputToken.balanceOf(address(originSettler)), settlerBalanceBefore - orderAmount);
        assertEq(inputToken.balanceOf(rootSettler), rootSettlerBalanceBefore + orderAmount);
    }

    // ============================================================================
    // ------------------------- Resolve Tests -------------------------------
    // ============================================================================

    function test_resolve_success() public view {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        orderData.nonce = 0;
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        ResolvedCrossChainOrder memory resolvedOrder = originSettler.resolve(order);
        assertEq(resolvedOrder.user, user);
        assertEq(resolvedOrder.originChainId, block.chainid);
        assertEq(resolvedOrder.fillDeadline, fillDeadline);

        assertEq(resolvedOrder.orderId, orderData.orderIdentifier());
        assertEq(resolvedOrder.maxSpent[0].token, address(settlementChainUsdc).toBytes32());
        assertEq(resolvedOrder.maxSpent[0].amount, OUTPUT_AMOUNT);
        assertEq(resolvedOrder.maxSpent[0].recipient, recipient.toBytes32());
        assertEq(resolvedOrder.maxSpent[0].chainId, DESTINATION_CHAIN_ID);
        assertEq(resolvedOrder.minReceived[0].token, address(settlementChainUsdc).toBytes32());
        assertEq(resolvedOrder.minReceived[0].amount, INPUT_AMOUNT);
        assertEq(resolvedOrder.minReceived[0].recipient, bytes32(0));
        assertEq(resolvedOrder.fillInstructions[0].destinationChainId, DESTINATION_CHAIN_ID);
        assertEq(resolvedOrder.fillInstructions[0].destinationSettler, DESTINATION_SETTLER);
        assertEq(resolvedOrder.fillInstructions[0].originData, abi.encode(orderData));
    }

    function test_resolve_native_output_maps_to_zero_bytes32() public view {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.outputToken = NATIVE_TOKEN;

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        ResolvedCrossChainOrder memory resolvedOrder = originSettler.resolve(order);

        assertEq(resolvedOrder.maxSpent[0].token, bytes32(0));
        assertEq(resolvedOrder.maxSpent[0].amount, OUTPUT_AMOUNT);
        assertEq(resolvedOrder.maxSpent[0].recipient, recipient.toBytes32());
        assertEq(resolvedOrder.maxSpent[0].chainId, DESTINATION_CHAIN_ID);
    }

    function test_resolve_validation_revert_invalid_amount() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputAmount = 0;

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        originSettler.open(order);
    }

    function test_resolve_validation_revert_invalid_input_token() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputToken = address(0);

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidInputToken.selector);
        originSettler.open(order);
    }

    function test_resolve_validation_revert_timestamp_passed() public {
        uint32 fillDeadline = uint32(block.timestamp - 1);

        OnchainCrossChainOrder memory order = _createValidOrder(fillDeadline);

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__TimestampPassed.selector);
        originSettler.open(order);
    }

    function test_resolve_validation_zero_recipient_succeeds() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.recipient = bytes32(0);

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        originSettler.resolve(order);
    }

    // ============================================================================
    // ------------------------- Unsupported Methods Tests -----------------------
    // ============================================================================

    function test_openFor_revert_not_supported() public {
        uint32 openDeadline = uint32(block.timestamp + 1 hours);
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        GaslessCrossChainOrder memory order = GaslessCrossChainOrder({
            originSettler: address(originSettler),
            user: user,
            nonce: 0,
            originChainId: ORIGIN_CHAIN_ID,
            openDeadline: openDeadline,
            fillDeadline: fillDeadline,
            orderDataType: bytes32(0),
            orderData: bytes("")
        });
        bytes memory signature = bytes("");
        bytes memory originFillerData = bytes("");

        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__NotSupported.selector);
        originSettler.openFor(order, signature, originFillerData);
    }

    function test_resolveFor_revert_not_supported() public {
        GaslessCrossChainOrder memory order = GaslessCrossChainOrder({
            originSettler: address(originSettler),
            user: user,
            nonce: 0,
            originChainId: ORIGIN_CHAIN_ID,
            openDeadline: uint32(block.timestamp + 1 hours),
            fillDeadline: uint32(block.timestamp + 1 days),
            orderDataType: bytes32(0),
            orderData: bytes("")
        });

        vm.expectRevert(IFullSettler.FullSettler__NotSupported.selector);
        originSettler.resolveFor(order, bytes(""));
    }

    // ============================================================================
    // ----------------------------- Other Tests ------------------------------
    // ============================================================================

    function test_order_identifier_is_as_expected() public view {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        bytes32 orderId = orderData.orderIdentifier();
        // orderIdentifier hashes OrderData (raw memory layout); abi.encode(OrderData) matches that layout
        assertEq(orderId, keccak256(abi.encode(orderData)));
    }

    // ============================================================================
    // ---------------------- Native Token Input Tests ---------------------------
    // ============================================================================

    function test_open_native_token_input_success() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputTokenToSwapFrom = NATIVE_TOKEN;
        inputOrderData.inputAmountToSwapFrom = SWAP_INPUT_AMOUNT;
        inputOrderData.swapDeadline = uint32(block.timestamp + 1 hours);

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(user, SWAP_INPUT_AMOUNT);
        vm.prank(user);
        originSettler.open{value: SWAP_INPUT_AMOUNT}(order);

        assertEq(uint256(originSettler.orderStatus(orderId)), 1); // OrderStatus.Deposited
        assertEq(inputToken.balanceOf(address(originSettler)), INPUT_AMOUNT);
    }

    function test_open_native_token_input_revert_wrong_value() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputTokenToSwapFrom = NATIVE_TOKEN;
        inputOrderData.inputAmountToSwapFrom = SWAP_INPUT_AMOUNT;
        inputOrderData.swapDeadline = uint32(block.timestamp + 1 hours);

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.deal(user, SWAP_INPUT_AMOUNT);
        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        originSettler.open{value: SWAP_INPUT_AMOUNT - 1}(order); // wrong msg.value
    }

    function test_open_erc20_swap_revert_with_native_value() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        IFullSettler.InputOrderData memory inputOrderData = _createSwapInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.deal(user, 1);
        vm.startPrank(user);
        swapInputToken.approve(address(originSettler), SWAP_INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        originSettler.open{value: 1}(order); // msg.value must be 0 for ERC20 swap path
        vm.stopPrank();
    }

    function test_open_direct_erc20_revert_with_native_value() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        OnchainCrossChainOrder memory order = _createValidOrder(fillDeadline);

        vm.deal(user, 1);
        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        originSettler.open{value: 1}(order); // msg.value must be 0 for direct ERC20 path
        vm.stopPrank();
    }

    // ============================================================================
    // ---------------------------- Refund Tests --------------------------------
    // ============================================================================

    function test_refund_success() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        _openOrderWithDirectTransfer(order, INPUT_AMOUNT);

        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        bytes32 orderId = orderData.orderIdentifier();

        vm.warp(fillDeadline);

        uint256 userBalanceBefore = inputToken.balanceOf(user);
        uint256 escrowedBefore = originSettler.balanceEscrowed();

        vm.expectEmit(true, true, true, true);
        emit IFullSettler.Refunded(orderId, user, user, INPUT_AMOUNT);

        vm.prank(admin);
        originSettler.refund(orderData);

        assertEq(inputToken.balanceOf(user), userBalanceBefore + INPUT_AMOUNT);
        assertEq(originSettler.balanceEscrowed(), escrowedBefore - INPUT_AMOUNT);
        assertEq(uint256(originSettler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Refunded));
    }

    function test_refund_refundTo_pays_that_address() public {
        address refundRecipient = makeAddr("refundRecipient");
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.refundTo = refundRecipient;
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        _openOrderWithDirectTransfer(order, INPUT_AMOUNT);

        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        bytes32 orderId = orderData.orderIdentifier();

        vm.warp(fillDeadline);

        uint256 userBalanceBefore = inputToken.balanceOf(user);
        uint256 recipientBalanceBefore = inputToken.balanceOf(refundRecipient);

        vm.expectEmit(true, true, true, true);
        emit IFullSettler.Refunded(orderId, user, refundRecipient, INPUT_AMOUNT);

        vm.prank(admin);
        originSettler.refund(orderData);

        assertEq(inputToken.balanceOf(user), userBalanceBefore);
        assertEq(inputToken.balanceOf(refundRecipient), recipientBalanceBefore + INPUT_AMOUNT);
        assertEq(uint256(originSettler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Refunded));
    }

    function test_refund_blacklisted_refundTo_pays_user() public {
        address refundRecipient = makeAddr("refundRecipient");
        (MockBridgeSettler settler, MockUSDC usdc, IFullSettler.OrderData memory orderData, bytes32 orderId) =
            _openBlacklistOrder(refundRecipient);

        usdc.setBlacklisted(refundRecipient, true);
        vm.warp(orderData.fillDeadline);

        uint256 userBefore = usdc.balanceOf(user);
        uint256 recipientBefore = usdc.balanceOf(refundRecipient);

        vm.expectEmit(true, true, true, true);
        emit IFullSettler.Refunded(orderId, user, user, INPUT_AMOUNT);

        vm.prank(admin);
        settler.refund(orderData);

        assertEq(usdc.balanceOf(user), userBefore + INPUT_AMOUNT);
        assertEq(usdc.balanceOf(refundRecipient), recipientBefore);
        assertEq(uint256(settler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Refunded));
    }

    function test_refund_usdc_not_blacklisted_pays_refundTo() public {
        address refundRecipient = makeAddr("refundRecipient");
        (MockBridgeSettler settler, MockUSDC usdc, IFullSettler.OrderData memory orderData, bytes32 orderId) =
            _openBlacklistOrder(refundRecipient);

        vm.warp(orderData.fillDeadline);

        uint256 userBefore = usdc.balanceOf(user);
        uint256 recipientBefore = usdc.balanceOf(refundRecipient);

        vm.expectEmit(true, true, true, true);
        emit IFullSettler.Refunded(orderId, user, refundRecipient, INPUT_AMOUNT);

        vm.prank(admin);
        settler.refund(orderData);

        assertEq(usdc.balanceOf(user), userBefore);
        assertEq(usdc.balanceOf(refundRecipient), recipientBefore + INPUT_AMOUNT);
        assertEq(uint256(settler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Refunded));
    }

    function test_refund_empty_blacklist_return_pays_refundTo() public {
        _refundWithBlacklistProbeKind(1);
    }

    function test_refund_noncanonical_blacklist_return_pays_refundTo() public {
        _refundWithBlacklistProbeKind(2);
    }

    function test_refund_reverting_blacklist_probe_pays_refundTo() public {
        _refundWithBlacklistProbeKind(3);
    }

    function test_refund_blacklisted_refundTo_and_user_reverts() public {
        address refundRecipient = makeAddr("refundRecipient");
        (MockBridgeSettler settler, MockUSDC usdc, IFullSettler.OrderData memory orderData, bytes32 orderId) =
            _openBlacklistOrder(refundRecipient);

        usdc.setBlacklisted(refundRecipient, true);
        usdc.setBlacklisted(user, true);
        vm.warp(orderData.fillDeadline);

        uint256 settlerBefore = usdc.balanceOf(address(settler));

        vm.prank(admin);
        vm.expectRevert(MockUSDC.MockUSDC__Blacklisted.selector);
        settler.refund(orderData);

        assertEq(usdc.balanceOf(address(settler)), settlerBefore);
        assertEq(uint256(settler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Deposited));
    }

    function test_refund_wrong_refundTo_reverts_invalid_order_status() public {
        address refundRecipient = makeAddr("refundRecipient");
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.refundTo = refundRecipient;
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        _openOrderWithDirectTransfer(order, INPUT_AMOUNT);

        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        orderData.refundTo = makeAddr("other");

        vm.warp(fillDeadline);

        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__InvalidOrderStatus.selector);
        originSettler.refund(orderData);
    }

    function test_refund_returns_usdc_when_opened_with_swap() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createSwapInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        uint256 userSwapTokenBefore = swapInputToken.balanceOf(user);

        _openOrderWithSwap(order, SWAP_INPUT_AMOUNT);

        // Confirm the swap token was actually consumed during open()
        assertEq(swapInputToken.balanceOf(user), userSwapTokenBefore - SWAP_INPUT_AMOUNT);

        // OrderData.inputToken is always USDC (inputToken), not the swap token
        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        bytes32 orderId = orderData.orderIdentifier();

        vm.warp(fillDeadline);

        uint256 userUsdcBefore = inputToken.balanceOf(user);

        vm.prank(admin);
        originSettler.refund(orderData);

        // Refund is in USDC (inputToken), regardless of what the user originally swapped from
        assertEq(inputToken.balanceOf(user), userUsdcBefore + INPUT_AMOUNT);
        // Swap token balance is still reduced — refund does not return the original swap token
        assertEq(swapInputToken.balanceOf(user), userSwapTokenBefore - SWAP_INPUT_AMOUNT);
        assertEq(uint256(originSettler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Refunded));
    }

    function test_refund_reverts_before_deadline() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        _openOrderWithDirectTransfer(order, INPUT_AMOUNT);

        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);

        vm.warp(fillDeadline - 1);

        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__DeadlineNotPassed.selector);
        originSettler.refund(orderData);
    }

    function test_refund_reverts_if_not_admin() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        _openOrderWithDirectTransfer(order, INPUT_AMOUNT);

        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);

        vm.warp(fillDeadline);

        vm.prank(user);
        vm.expectRevert();
        originSettler.refund(orderData);
    }

    function test_refund_reverts_if_already_refunded() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        _openOrderWithDirectTransfer(order, INPUT_AMOUNT);

        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);

        vm.warp(fillDeadline);

        vm.startPrank(admin);
        originSettler.refund(orderData);

        vm.expectRevert(IFullSettler.FullSettler__InvalidOrderStatus.selector);
        originSettler.refund(orderData);
        vm.stopPrank();
    }

    function test_refund_reverts_if_order_not_deposited() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();

        // Build OrderData for an order that was never opened (orderStatus = None)
        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);

        vm.warp(fillDeadline);

        vm.prank(admin);
        vm.expectRevert(IFullSettler.FullSettler__InvalidOrderStatus.selector);
        originSettler.refund(orderData);
    }

    function test_refund_refundTo_with_protocol_fee_pays_gross_to_recipient() public {
        address refundRecipient = makeAddr("refundRecipient");
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        uint256 expectedFee = (INPUT_AMOUNT * PROTOCOL_FEE_BPS) / 10_000;
        uint256 amountAfterFee = INPUT_AMOUNT - expectedFee;

        vm.prank(admin);
        originSettler.setProtocolFeeBps(PROTOCOL_FEE_BPS);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.refundTo = refundRecipient;
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        _openOrderWithDirectTransfer(order, INPUT_AMOUNT);

        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        orderData.inputAmount = amountAfterFee;
        bytes32 orderId = orderData.orderIdentifier();

        vm.warp(fillDeadline);

        uint256 userBalanceBefore = inputToken.balanceOf(user);
        uint256 recipientBalanceBefore = inputToken.balanceOf(refundRecipient);
        uint256 escrowedBefore = originSettler.balanceEscrowed();
        uint256 feeBalanceBefore = originSettler.balanceInFees();

        vm.expectEmit(true, true, true, true);
        emit IFullSettler.Refunded(orderId, user, refundRecipient, INPUT_AMOUNT);

        vm.prank(admin);
        originSettler.refund(orderData);

        assertEq(inputToken.balanceOf(user), userBalanceBefore);
        assertEq(inputToken.balanceOf(refundRecipient), recipientBalanceBefore + INPUT_AMOUNT);
        assertEq(originSettler.balanceEscrowed(), escrowedBefore - amountAfterFee);
        assertEq(originSettler.balanceInFees(), feeBalanceBefore - expectedFee);
        assertEq(originSettler.orderFee(orderId), 0);
        assertEq(uint256(originSettler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Refunded));
    }

    function test_refund_with_protocol_fee_returns_gross_and_reduces_fee_balance() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        uint256 expectedFee = (INPUT_AMOUNT * PROTOCOL_FEE_BPS) / 10_000;
        uint256 amountAfterFee = INPUT_AMOUNT - expectedFee;

        vm.prank(admin);
        originSettler.setProtocolFeeBps(PROTOCOL_FEE_BPS);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);
        _openOrderWithDirectTransfer(order, INPUT_AMOUNT);

        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        orderData.inputAmount = amountAfterFee;
        bytes32 orderId = orderData.orderIdentifier();

        vm.warp(fillDeadline);

        uint256 userBalanceBefore = inputToken.balanceOf(user);
        uint256 escrowedBefore = originSettler.balanceEscrowed();
        uint256 feeBalanceBefore = originSettler.balanceInFees();

        vm.expectEmit(true, true, true, true);
        emit IFullSettler.Refunded(orderId, user, user, INPUT_AMOUNT);

        vm.prank(admin);
        originSettler.refund(orderData);

        assertEq(inputToken.balanceOf(user), userBalanceBefore + INPUT_AMOUNT);
        assertEq(originSettler.balanceEscrowed(), escrowedBefore - amountAfterFee);
        assertEq(originSettler.balanceInFees(), feeBalanceBefore - expectedFee);
        assertEq(originSettler.orderFee(orderId), 0);
        assertEq(uint256(originSettler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Refunded));
    }

    function test_refund_with_protocol_fee_decrements_only_refunded_order_fee() public {
        uint32 fillDeadline1 = uint32(block.timestamp + 12 hours);
        uint32 fillDeadline2 = uint32(block.timestamp + 1 days);
        uint256 expectedFee = (INPUT_AMOUNT * PROTOCOL_FEE_BPS) / 10_000;
        uint256 amountAfterFee = INPUT_AMOUNT - expectedFee;

        vm.prank(admin);
        originSettler.setProtocolFeeBps(PROTOCOL_FEE_BPS);

        IFullSettler.InputOrderData memory inputOrderData1 = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order1 = _createOnchainOrder(inputOrderData1, fillDeadline1);
        _openOrderWithDirectTransfer(order1, INPUT_AMOUNT);

        IFullSettler.InputOrderData memory inputOrderData2 = _createDefaultInputOrderData();
        OnchainCrossChainOrder memory order2 = _createOnchainOrder(inputOrderData2, fillDeadline2);
        _openOrderWithDirectTransfer(order2, INPUT_AMOUNT);

        IFullSettler.OrderData memory orderData1 =
            _createOrderDataFromInput(inputOrderData1, DESTINATION_SETTLER, fillDeadline1);
        orderData1.inputAmount = amountAfterFee;
        orderData1.nonce = 1;
        bytes32 orderId1 = orderData1.orderIdentifier();

        IFullSettler.OrderData memory orderData2 =
            _createOrderDataFromInput(inputOrderData2, DESTINATION_SETTLER, fillDeadline2);
        orderData2.inputAmount = amountAfterFee;
        orderData2.nonce = 2;
        bytes32 orderId2 = orderData2.orderIdentifier();

        assertEq(originSettler.balanceInFees(), expectedFee * 2);
        assertEq(originSettler.orderFee(orderId1), expectedFee);
        assertEq(originSettler.orderFee(orderId2), expectedFee);

        vm.warp(fillDeadline1);
        vm.prank(admin);
        originSettler.refund(orderData1);

        assertEq(originSettler.balanceInFees(), expectedFee);
        assertEq(originSettler.orderFee(orderId1), 0);
        assertEq(originSettler.orderFee(orderId2), expectedFee);
    }

    // ============================================================================
    // -------------------------- Helper Functions ------------------------------
    // ============================================================================

    // Helper function to create InputOrderData with default correct values
    function _createDefaultInputOrderData() internal view returns (IFullSettler.InputOrderData memory) {
        return IFullSettler.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            inputAmountToSwapFrom: 0,
            poolFee: 0,
            swapDeadline: 0,
            inputToken: address(inputToken),
            inputAmount: INPUT_AMOUNT,
            outputToken: address(settlementChainUsdc),
            outputAmount: OUTPUT_AMOUNT,
            destinationChainId: DESTINATION_CHAIN_ID,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: user
        });
    }

    // Helper function to create OrderData from InputOrderData (for orderId calculation)
    function _createOrderDataFromInput(
        IFullSettler.InputOrderData memory inputOrderData,
        bytes32 destinationSettler,
        uint32 fillDeadline
    ) internal view returns (IFullSettler.OrderData memory) {
        return IFullSettler.OrderData({
            user: inputOrderData.user,
            fillDeadline: fillDeadline,
            inputToken: inputOrderData.inputToken,
            inputAmount: inputOrderData.inputAmount,
            outputToken: inputOrderData.outputToken,
            outputAmount: inputOrderData.outputAmount,
            originChainId: block.chainid,
            destinationChainId: inputOrderData.destinationChainId,
            recipient: inputOrderData.recipient,
            destinationSettler: destinationSettler,
            subtensorData: inputOrderData.subtensorData,
            refundTo: inputOrderData.refundTo,
            nonce: 1
        });
    }

    // Helper function to create OnchainCrossChainOrder from InputOrderData
    function _createOnchainOrder(
        IFullSettler.InputOrderData memory inputOrderData,
        uint32 fillDeadline
    ) internal view returns (OnchainCrossChainOrder memory) {
        return OnchainCrossChainOrder({
            fillDeadline: fillDeadline,
            orderDataType: originSettler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(inputOrderData)
        });
    }

    // Helper function to create a valid order
    function _createValidOrder(
        uint32 fillDeadline
    ) internal view returns (OnchainCrossChainOrder memory) {
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        return _createOnchainOrder(inputOrderData, fillDeadline);
    }

    // Helper function to create InputOrderData configured for swap
    function _createSwapInputOrderData() internal view returns (IFullSettler.InputOrderData memory) {
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputTokenToSwapFrom = address(swapInputToken);
        inputOrderData.inputAmountToSwapFrom = SWAP_INPUT_AMOUNT;
        inputOrderData.swapDeadline = uint32(block.timestamp + 60);
        inputOrderData.inputToken = address(inputToken);
        inputOrderData.inputAmount = INPUT_AMOUNT;
        return inputOrderData;
    }

    function _openWstOutput(
        address wst,
        bytes memory subtensorData
    ) internal {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        vm.prank(admin);
        originSettler.setDestinationSettler(SUBTENSOR_CHAIN_ID, DESTINATION_SETTLER);

        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.destinationChainId = SUBTENSOR_CHAIN_ID;
        inputOrderData.outputToken = wst;
        inputOrderData.subtensorData = subtensorData;

        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        uint256 userBefore = inputToken.balanceOf(user);
        uint256 settlerBefore = inputToken.balanceOf(address(originSettler));

        vm.expectCall(ISTAKING_ADDRESS, bytes(""), 0);

        vm.startPrank(user);
        inputToken.approve(address(originSettler), INPUT_AMOUNT);
        originSettler.open(order);
        vm.stopPrank();

        assertEq(inputToken.balanceOf(address(originSettler)), settlerBefore + INPUT_AMOUNT);
        assertEq(inputToken.balanceOf(user), userBefore - INPUT_AMOUNT);
    }

    function _createSubtensorData() internal pure returns (bytes memory) {
        return abi.encode(
            TaoFullSettler.SubtensorData({
                operationType: TaoFullSettler.SubtensorOperation.AlphaStake,
                netuid: 1,
                delegatorHotkey: bytes32(uint256(0x1111)),
                recipientColdkey: bytes32(uint256(0x2222)),
                amount: 0
            })
        );
    }

    // Helper function to open order with swap (approves and opens)
    function _openOrderWithSwap(
        OnchainCrossChainOrder memory order,
        uint256 amount
    ) internal {
        vm.startPrank(user);
        swapInputToken.approve(address(originSettler), amount);
        originSettler.open(order);
        vm.stopPrank();
    }

    // Helper function to open order with direct transfer (approves and opens)
    function _openBlacklistOrder(
        address refundRecipient
    )
        internal
        returns (MockBridgeSettler settler, MockUSDC usdc, IFullSettler.OrderData memory orderData, bytes32 orderId)
    {
        usdc = new MockUSDC();
        settler = new MockBridgeSettler(
            address(usdc), SETTLEMENT_CHAIN_ID, settlementChainUsdc, weth, admin, rootSettler, SUBTENSOR_CHAIN_ID
        );
        vm.prank(admin);
        settler.setDestinationSettler(DESTINATION_CHAIN_ID, DESTINATION_SETTLER);
        usdc.mint(user, INPUT_AMOUNT);

        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        IFullSettler.InputOrderData memory inputOrderData = _createDefaultInputOrderData();
        inputOrderData.inputToken = address(usdc);
        inputOrderData.refundTo = refundRecipient;
        OnchainCrossChainOrder memory order = OnchainCrossChainOrder({
            fillDeadline: fillDeadline,
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(inputOrderData)
        });

        vm.startPrank(user);
        usdc.approve(address(settler), INPUT_AMOUNT);
        settler.open(order);
        vm.stopPrank();

        orderData = _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        orderId = orderData.orderIdentifier();
    }

    function _refundWithBlacklistProbeKind(
        uint8 kind
    ) internal {
        address refundRecipient = makeAddr("refundRecipient");
        (MockBridgeSettler settler, MockUSDC usdc, IFullSettler.OrderData memory orderData, bytes32 orderId) =
            _openBlacklistOrder(refundRecipient);
        usdc.setBlacklistProbeKind(kind);
        vm.warp(orderData.fillDeadline);

        vm.expectEmit(true, true, true, true);
        emit IFullSettler.Refunded(orderId, user, refundRecipient, INPUT_AMOUNT);

        vm.prank(admin);
        settler.refund(orderData);

        assertEq(usdc.balanceOf(refundRecipient), INPUT_AMOUNT);
        assertEq(uint256(settler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Refunded));
    }

    function _openOrderWithDirectTransfer(
        OnchainCrossChainOrder memory order,
        uint256 amount
    ) internal {
        vm.startPrank(user);
        inputToken.approve(address(originSettler), amount);
        originSettler.open(order);
        vm.stopPrank();
    }

    // Helper function to calculate orderId with modified inputAmount (after fee deduction)
    function _calculateOrderIdAfterFee(
        IFullSettler.InputOrderData memory inputOrderData,
        uint32 fillDeadline,
        uint256 amountAfterFee
    ) internal view returns (bytes32) {
        IFullSettler.OrderData memory orderData =
            _createOrderDataFromInput(inputOrderData, DESTINATION_SETTLER, fillDeadline);
        orderData.inputAmount = amountAfterFee;
        return orderData.orderIdentifier();
    }
}
