// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";

import {TaoFullSettler} from "../../src/contracts/bridge-specific-settlers/TaoFullSettler.sol";
import {OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {IStakingPrecompile, ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {SubtensorStakingLib} from "../../src/libraries/SubtensorStakingLib.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {SettlerCommonLib} from "../../src/libraries/SettlerCommonLib.sol";
import {EthRejecter} from "../../test/utils/EthRejecter.sol";
import {MockRouter} from "../../test/utils/MockRouter.sol";
import {MockStakingPrecompile} from "../../test/utils/MockStakingPrecompile.sol";
import {MockBalanceTransferPrecompile} from "../../test/utils/MockBalanceTransferPrecompile.sol";
import {
    ISubtensorBalanceTransfer,
    ISUBTENSOR_BALANCE_TRANSFER_ADDRESS
} from "../../src/interfaces/external/ISubtensorBalanceTransfer.sol";
import {MockWETH} from "../../test/utils/MockWETH.sol";

contract TaoFullSettlerTest is Test {
    using AddressToBytes32 for address;
    using SettlerCommonLib for IFullSettler.OrderData;

    // ============================================================================
    //                              State
    // ============================================================================

    TaoFullSettler public taoSettler;
    MockWETH public mockWeth;
    ERC20Mock public usdc;
    ERC20Mock public outputToken;
    ERC20Mock public inputToken;
    MockRouter public mockRouter;
    MockStakingPrecompile public mockStakingPrecompile;
    MockBalanceTransferPrecompile public mockBalanceTransferPrecompile;

    address constant BALANCE_TRANSFER_PRECOMPILE = ISUBTENSOR_BALANCE_TRANSFER_ADDRESS;

    address public admin = makeAddr("admin");
    address public solver = makeAddr("solver");
    address public user = makeAddr("user");
    address public recipient = makeAddr("recipient");

    address constant STAKING_PRECOMPILE = ISTAKING_ADDRESS;
    address constant NATIVE_TOKEN = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    bytes32 constant HOTKEY = bytes32(uint256(0x1111));
    /// @dev Mock Substrate AccountId32; used as `recipientColdkey` in SubtensorData tests and as the mocked
    ///      return of `addressMapping(address(taoSettler))` (used for stake destination fills and `getStake` checks).
    bytes32 constant RECIPIENT_COLDKEY = bytes32(uint256(0x2222));
    uint32 constant NETUID = 1;
    uint256 public constant SUBTENSOR_CHAIN_ID = 945;

    uint256 public constant OUTPUT_AMOUNT = 2000;
    /// @dev Native wei for stake destination fills; must be ≥1e9 so `receivedNativeAmount / 1e9` (RAO) is non-zero.
    ///      Includes +777 wei of remainder to exercise non-zero dust under 1 RAO.
    uint256 public constant STAKE_NATIVE_WEI = 2 * 1e9 + 777;
    /// @dev Expected `addStake` amount argument: RAO = native wei / 1e9.
    uint256 public constant STAKE_RAO_EXPECTED = STAKE_NATIVE_WEI / 1e9;
    uint256 public constant INPUT_AMOUNT = 1000;
    uint256 public constant SWAP_INPUT_AMOUNT = 1500;
    uint256 public constant STAKE_AMOUNT = 1800;

    uint256 public CHAIN_ID;
    uint256 public constant SETTLEMENT_CHAIN_ID = 5;
    uint256 public constant ORIGIN_CHAIN_ID = 1;
    uint256 public constant DEST_CHAIN_ID = 2;

    // ============================================================================
    //                              Setup
    // ============================================================================

    function setUp() public {
        CHAIN_ID = block.chainid;

        usdc = new ERC20Mock();
        outputToken = new ERC20Mock();
        inputToken = new ERC20Mock();
        mockWeth = new MockWETH();
        mockRouter = new MockRouter();
        mockStakingPrecompile = new MockStakingPrecompile();
        mockBalanceTransferPrecompile = new MockBalanceTransferPrecompile();

        // Install staking precompile mock code at the expected precompile address.
        vm.etch(STAKING_PRECOMPILE, address(mockStakingPrecompile).code);
        vm.deal(STAKING_PRECOMPILE, 1000 ether);
        vm.etch(BALANCE_TRANSFER_PRECOMPILE, address(mockBalanceTransferPrecompile).code);
        // Etched code has no constructor — initialize defaults (stakeCreditBps must be 10000 or addStake credits 0 alpha).
        MockStakingPrecompile(payable(STAKING_PRECOMPILE)).setStakeCreditBps(10_000);

        taoSettler = new TaoFullSettler(
            address(usdc),
            SETTLEMENT_CHAIN_ID,
            address(usdc),
            address(mockWeth),
            admin,
            makeAddr("rootSettler"),
            SUBTENSOR_CHAIN_ID,
            makeAddr("stargateAdapter"),
            30_110
        );

        vm.startPrank(admin);
        taoSettler.setRouter(address(mockRouter));
        taoSettler.grantRole(taoSettler.SOLVER_ROLE(), solver);
        vm.stopPrank();

        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(taoSettler)),
            abi.encode(RECIPIENT_COLDKEY)
        );

        // Fund MockWETH so withdraw() can send ETH back to the settler
        vm.deal(address(mockWeth), 10 ether);

        // Mint WTAO to MockRouter for exactOutputSingle (stake+swap path); cover stake output amounts (RAO-scale native).
        mockWeth.mint(address(mockRouter), STAKE_NATIVE_WEI * 10);

        // Mint output tokens for non-stake fills
        outputToken.mint(address(mockRouter), OUTPUT_AMOUNT * 10);
        outputToken.mint(solver, OUTPUT_AMOUNT * 10);

        // Mint input tokens for swap fills
        inputToken.mint(solver, SWAP_INPUT_AMOUNT * 10);
    }

    // ============================================================================
    // -------------------- receive() — rejected senders -------------------------
    // ============================================================================

    /// @dev Native from an arbitrary EOA must revert: `receive` only allows `i_WETH` and `address(this)`.
    function test_receive_reverts_native_from_random_address() public {
        address stranger = makeAddr("randomEthSender");
        vm.deal(stranger, 1 ether);

        vm.prank(stranger);
        (bool success, bytes memory returndata) = payable(address(taoSettler)).call{value: 1 wei}("");

        assertFalse(success);
        assertEq(bytes4(returndata), IFullSettler.FullSettler__InvalidCall.selector);
    }

    // ============================================================================
    // -------------------- Destination Fill — stake path ------------------------
    // ============================================================================

    /// @dev Solver sends native TAO. Contract stakes it on behalf of the recipient.
    function test_fill_stake_success_native_tao() public {
        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_RAO_EXPECTED);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, address(0));
        bytes32 orderId = orderData.orderIdentifier();

        vm.expectCall(STAKING_PRECOMPILE, _getStakeCalldata());
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.addStake.selector, HOTKEY, STAKE_RAO_EXPECTED, uint256(NETUID))
        );
        vm.expectCall(STAKING_PRECOMPILE, _getStakeCalldata());
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStake.selector,
                RECIPIENT_COLDKEY,
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                STAKE_RAO_EXPECTED
            )
        );

        vm.deal(solver, STAKE_NATIVE_WEI);
        vm.expectEmit(true, false, false, true);
        emit IFullSettler.IntentFilled(solver, orderData);

        vm.prank(solver);
        taoSettler.fill{value: STAKE_NATIVE_WEI}(orderId, abi.encode(orderData), "");
    }

    /// @dev V1 fill does not pre-check coldkey; the library guard must reject before addStake.
    function test_fill_stake_revert_zero_coldkey() public {
        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_RAO_EXPECTED);
        asd.recipientColdkey = bytes32(0);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, address(0));
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, STAKE_NATIVE_WEI);
        vm.expectCall(ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.addStake.selector), 0);
        vm.prank(solver);
        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__InvalidRecipient.selector);
        taoSettler.fill{value: STAKE_NATIVE_WEI}(orderId, abi.encode(orderData), "");
    }

    /// @dev msg.value == 0 and no fillerData: receivedNativeAmount == 0 → revert.
    function test_fill_stake_revert_zero_amount() public {
        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(OUTPUT_AMOUNT);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, address(0));
        bytes32 orderId = orderData.orderIdentifier();

        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        taoSettler.fill(orderId, abi.encode(orderData), "");
    }

    function test_fill_stake_revert_native_underpay_amount() public {
        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_RAO_EXPECTED);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, address(0));
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, OUTPUT_AMOUNT - 1);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        taoSettler.fill{value: OUTPUT_AMOUNT - 1}(orderId, abi.encode(orderData), "");
    }

    /// @dev Native wei strictly below 1e9 rounds down to 0 RAO → `require(stakeRao > 0)` in `_addStakeOnBehalf`.
    function test_fill_stake_revert_sub_rao_native_amount() public {
        uint256 weiBelowOneRao = 1e9 - 1;
        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(weiBelowOneRao);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, address(0));
        orderData.outputAmount = weiBelowOneRao;
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, weiBelowOneRao);
        vm.prank(solver);
        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__InvalidAmount.selector);
        taoSettler.fill{value: weiBelowOneRao}(orderId, abi.encode(orderData), "");
    }

    /// @dev msg.value > 0 AND fillerData present: only one source of TAO allowed → revert.
    function test_fill_stake_revert_native_and_filler_data() public {
        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(OUTPUT_AMOUNT);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, address(mockWeth));
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, 1);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        taoSettler.fill{value: 1}(orderId, abi.encode(orderData), _createSwapFillerData());
    }

    /// @dev addStake succeeds but measured alpha is below `subtensorData.amount` (e.g. chain credits no alpha).
    function test_fill_stake_revert_no_alpha_increase_after_addStake() public {
        MockStakingPrecompile(payable(STAKING_PRECOMPILE)).setStakeCreditBps(0);

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(OUTPUT_AMOUNT);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, address(0));
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, STAKE_NATIVE_WEI);
        vm.prank(solver);
        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__InvalidAmount.selector);
        taoSettler.fill{value: STAKE_NATIVE_WEI}(orderId, abi.encode(orderData), "");
    }

    /// @dev Solver provides ERC20 input, swapped to native TAO (NATIVE_TOKEN output), staked.
    function test_fill_stake_success_with_erc20_swap() public {
        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_RAO_EXPECTED);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, NATIVE_TOKEN);
        bytes32 orderId = orderData.orderIdentifier();

        mockRouter.setAmountInToReturn(SWAP_INPUT_AMOUNT);

        vm.expectCall(STAKING_PRECOMPILE, _getStakeCalldata());
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.addStake.selector, HOTKEY, STAKE_RAO_EXPECTED, uint256(NETUID))
        );
        vm.expectCall(STAKING_PRECOMPILE, _getStakeCalldata());
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStake.selector,
                RECIPIENT_COLDKEY,
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                STAKE_RAO_EXPECTED
            )
        );

        vm.startPrank(solver);
        inputToken.approve(address(taoSettler), SWAP_INPUT_AMOUNT);

        vm.expectEmit(true, false, false, true);
        emit IFullSettler.IntentFilled(solver, orderData);

        taoSettler.fill(orderId, abi.encode(orderData), _createSwapFillerData());
        vm.stopPrank();
    }

    /// @dev Stake + swap with `order.outputToken == NATIVE_TOKEN` must fill (audit: receive + single unwrap).
    function test_fill_stake_swap_native_output_order_succeeds_regression() public {
        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_RAO_EXPECTED);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, NATIVE_TOKEN);
        bytes32 orderId = orderData.orderIdentifier();

        mockRouter.setAmountInToReturn(SWAP_INPUT_AMOUNT);

        vm.startPrank(solver);
        inputToken.approve(address(taoSettler), SWAP_INPUT_AMOUNT);

        vm.expectEmit(true, false, false, true);
        emit IFullSettler.IntentFilled(solver, orderData);

        taoSettler.fill(orderId, abi.encode(orderData), _createSwapFillerData());
        vm.stopPrank();
    }

    /// @dev IntentFilled must report measured alpha in subtensorData.amount, not the order minimum.
    function test_fill_stake_success_event_includes_actual_alpha_above_minimum() public {
        uint256 minAlpha = STAKE_RAO_EXPECTED / 2;

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(minAlpha);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, address(0));
        bytes32 orderId = orderData.orderIdentifier();

        TaoFullSettler.SubtensorData memory expectedAsd = _createSubtensorData(STAKE_RAO_EXPECTED);
        IFullSettler.OrderData memory expectedOrderData = _createStakeOrderData(expectedAsd, address(0));

        vm.deal(solver, STAKE_NATIVE_WEI);
        vm.expectEmit(true, false, false, true);
        emit IFullSettler.IntentFilled(solver, expectedOrderData);

        vm.prank(solver);
        taoSettler.fill{value: STAKE_NATIVE_WEI}(orderId, abi.encode(orderData), "");
    }

    /// @dev transferStake must use measured alpha from getStake delta, not raw TAO (mock: 50% credit).
    function test_fill_stake_transfer_uses_measured_alpha_not_tao_amount() public {
        MockStakingPrecompile(payable(STAKING_PRECOMPILE)).setStakeCreditBps(5000);
        uint256 expectedAlpha = (STAKE_RAO_EXPECTED * 5000) / 10_000;

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(expectedAlpha);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, address(0));
        bytes32 orderId = orderData.orderIdentifier();

        vm.expectCall(STAKING_PRECOMPILE, _getStakeCalldata());
        vm.expectCall(
            STAKING_PRECOMPILE,
            abi.encodeWithSelector(IStakingPrecompile.addStake.selector, HOTKEY, STAKE_RAO_EXPECTED, uint256(NETUID))
        );
        vm.expectCall(STAKING_PRECOMPILE, _getStakeCalldata());
        vm.expectCall(
            STAKING_PRECOMPILE,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStake.selector,
                RECIPIENT_COLDKEY,
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                expectedAlpha
            )
        );

        vm.deal(solver, STAKE_NATIVE_WEI);
        vm.prank(solver);
        taoSettler.fill{value: STAKE_NATIVE_WEI}(orderId, abi.encode(orderData), "");
    }

    // ============================================================================
    // -------------------- Destination Fill — non-stake path --------------------
    // ============================================================================

    /// @dev Solver transfers ERC20 directly to recipient.
    function test_fill_non_stake_success_erc20() public {
        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.OrderData memory orderData = _createNonStakeOrderData(asd, address(outputToken));
        bytes32 orderId = orderData.orderIdentifier();

        vm.startPrank(solver);
        outputToken.approve(address(taoSettler), OUTPUT_AMOUNT);

        vm.expectEmit(true, false, false, true);
        emit IFullSettler.IntentFilled(solver, orderData);

        taoSettler.fill(orderId, abi.encode(orderData), "");
        vm.stopPrank();

        assertEq(outputToken.balanceOf(recipient), OUTPUT_AMOUNT);
        assertEq(outputToken.balanceOf(solver), OUTPUT_AMOUNT * 10 - OUTPUT_AMOUNT);
    }

    /// @dev Solver sends native TAO directly to recipient when output token is native.
    function test_fill_non_stake_success_native() public {
        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.OrderData memory orderData = _createNonStakeOrderData(asd, NATIVE_TOKEN);
        bytes32 orderId = orderData.orderIdentifier();

        uint256 recipientBalBefore = recipient.balance;

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        taoSettler.fill{value: OUTPUT_AMOUNT}(orderId, abi.encode(orderData), "");

        assertEq(recipient.balance, recipientBalBefore + OUTPUT_AMOUNT);
    }

    function test_non_native_output_cannot_be_filled_with_native_value() public {
        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.OrderData memory orderData = _createNonStakeOrderData(asd, address(outputToken));
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        taoSettler.fill{value: OUTPUT_AMOUNT}(orderId, abi.encode(orderData), "");
    }

    /// @dev msg.value != order.outputAmount → revert.
    function test_fill_non_stake_revert_native_wrong_amount() public {
        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.OrderData memory orderData = _createNonStakeOrderData(asd, NATIVE_TOKEN);
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        taoSettler.fill{value: OUTPUT_AMOUNT - 1}(orderId, abi.encode(orderData), "");
    }

    /// @dev If output token is WETH and solver pays native, contract wraps and transfers WETH.
    function test_fill_non_stake_success_native_to_weth_auto_wrap() public {
        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.OrderData memory orderData = _createNonStakeOrderData(asd, address(mockWeth));
        bytes32 orderId = orderData.orderIdentifier();

        uint256 recipientWethBefore = mockWeth.balanceOf(recipient);

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        taoSettler.fill{value: OUTPUT_AMOUNT}(orderId, abi.encode(orderData), "");

        assertEq(mockWeth.balanceOf(recipient), recipientWethBefore + OUTPUT_AMOUNT);
    }

    /// @dev If output token is native and solver pays WETH, contract unwraps and transfers native.
    function test_fill_non_stake_success_weth_to_native_auto_unwrap() public {
        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.OrderData memory orderData = _createNonStakeOrderData(asd, NATIVE_TOKEN);
        bytes32 orderId = orderData.orderIdentifier();

        uint256 recipientNativeBefore = recipient.balance;
        mockWeth.mint(solver, OUTPUT_AMOUNT);

        vm.startPrank(solver);
        mockWeth.approve(address(taoSettler), OUTPUT_AMOUNT);
        taoSettler.fill(orderId, abi.encode(orderData), "");
        vm.stopPrank();

        assertEq(recipient.balance, recipientNativeBefore + OUTPUT_AMOUNT);
    }

    /// @dev Solver provides ERC20 input, swapped to output token, sent to recipient.
    function test_fill_non_stake_success_with_swap() public {
        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.OrderData memory orderData = _createNonStakeOrderData(asd, address(outputToken));
        bytes32 orderId = orderData.orderIdentifier();

        mockRouter.setAmountInToReturn(SWAP_INPUT_AMOUNT);

        vm.startPrank(solver);
        inputToken.approve(address(taoSettler), SWAP_INPUT_AMOUNT);
        taoSettler.fill(orderId, abi.encode(orderData), _createSwapFillerData());
        vm.stopPrank();

        assertEq(outputToken.balanceOf(recipient), OUTPUT_AMOUNT);
    }

    /// @dev When a swap uses less than the maximum input, router approval should be fully cleared.
    function test_fill_non_stake_with_swap_clears_router_approval() public {
        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.OrderData memory orderData = _createNonStakeOrderData(asd, address(outputToken));
        bytes32 orderId = orderData.orderIdentifier();

        uint256 usedAmountIn = SWAP_INPUT_AMOUNT - 1;
        mockRouter.setAmountInToReturn(usedAmountIn);

        vm.startPrank(solver);
        inputToken.approve(address(taoSettler), SWAP_INPUT_AMOUNT);
        taoSettler.fill(orderId, abi.encode(orderData), _createSwapFillerData());
        vm.stopPrank();

        assertEq(inputToken.allowance(address(taoSettler), address(mockRouter)), 0);
    }

    /// @dev msg.value > 0 AND fillerData present in the non-stake path → revert.
    function test_fill_non_stake_revert_native_and_filler_data() public {
        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.OrderData memory orderData = _createNonStakeOrderData(asd, address(outputToken));
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, 1);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidAmount.selector);
        taoSettler.fill{value: 1}(orderId, abi.encode(orderData), _createSwapFillerData());
    }

    // ============================================================================
    // -------- H2: empty subtensorData must not brick fill (non-stake path) -----
    // ============================================================================

    /// @dev Orders opened with subtensorData "" (e.g. plain USDC origin) must fill like non-stake ERC20.
    function test_fill_empty_subtensorData_erc20_success() public {
        IFullSettler.OrderData memory orderData = _createOrderDataWithSubtensorData("", address(outputToken));
        bytes32 orderId = orderData.orderIdentifier();

        vm.startPrank(solver);
        outputToken.approve(address(taoSettler), OUTPUT_AMOUNT);
        vm.expectEmit(true, false, false, true);
        emit IFullSettler.IntentFilled(solver, orderData);
        taoSettler.fill(orderId, abi.encode(orderData), "");
        vm.stopPrank();

        assertEq(outputToken.balanceOf(recipient), OUTPUT_AMOUNT);
    }

    /// @dev Empty subtensorData + native output to recipient.
    function test_fill_empty_subtensorData_native_success() public {
        IFullSettler.OrderData memory orderData = _createOrderDataWithSubtensorData("", NATIVE_TOKEN);
        bytes32 orderId = orderData.orderIdentifier();
        uint256 recipientBalBefore = recipient.balance;

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        taoSettler.fill{value: OUTPUT_AMOUNT}(orderId, abi.encode(orderData), "");

        assertEq(recipient.balance, recipientBalBefore + OUTPUT_AMOUNT);
    }

    /// @dev Empty subtensorData + swap path (no staking precompile).
    function test_fill_empty_subtensorData_swap_success() public {
        IFullSettler.OrderData memory orderData = _createOrderDataWithSubtensorData("", address(outputToken));
        bytes32 orderId = orderData.orderIdentifier();
        mockRouter.setAmountInToReturn(SWAP_INPUT_AMOUNT);

        vm.startPrank(solver);
        inputToken.approve(address(taoSettler), SWAP_INPUT_AMOUNT);
        taoSettler.fill(orderId, abi.encode(orderData), _createSwapFillerData());
        vm.stopPrank();

        assertEq(outputToken.balanceOf(recipient), OUTPUT_AMOUNT);
    }

    /// @dev wstTao is a normal ERC-20 fill: exact transferFrom, no stake precompile.
    function test_fill_wstTao_empty_subtensorData_transfers_exact() public {
        ERC20Mock wstTao = new ERC20Mock();
        _fillWst(wstTao);
    }

    /// @dev wstAlpha is a normal ERC-20 fill: exact transferFrom, no stake precompile.
    function test_fill_wstAlpha_empty_subtensorData_transfers_exact() public {
        ERC20Mock wstAlpha = new ERC20Mock();
        _fillWst(wstAlpha);
    }

    function test_fill_wst_reverts_when_solver_underfunded() public {
        ERC20Mock wstTao = new ERC20Mock();
        wstTao.mint(solver, OUTPUT_AMOUNT - 1);
        IFullSettler.OrderData memory orderData = _createOrderDataWithSubtensorData("", address(wstTao));

        vm.startPrank(solver);
        wstTao.approve(address(taoSettler), OUTPUT_AMOUNT);
        vm.expectRevert();
        taoSettler.fill(orderData.orderIdentifier(), abi.encode(orderData), "");
        vm.stopPrank();

        assertEq(wstTao.balanceOf(recipient), 0);
        assertEq(wstTao.balanceOf(solver), OUTPUT_AMOUNT - 1);
    }

    // ============================================================================
    // -------------------- Origin Open — stake input path -----------------------
    // ============================================================================

    /// @dev User has subnet stake. Contract removes it, wraps TAO as WTAO, swaps WTAO → USDC.
    function test_open_stake_input_success() public {
        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        // Simulate staking precompile releasing TAO to settler during removeStake.
        MockStakingPrecompile(payable(STAKING_PRECOMPILE)).setRemoveStakeReleaseAmount(STAKE_AMOUNT);

        // MockRouter: WTAO in → USDC out
        mockRouter.setAmountOutToReturn(INPUT_AMOUNT);
        usdc.mint(address(mockRouter), INPUT_AMOUNT * 10);

        // Mock and expect precompile calls for stake removal
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStakeFrom.selector,
                user,
                address(taoSettler),
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                STAKE_AMOUNT
            )
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.removeStake.selector, HOTKEY, STAKE_AMOUNT, uint256(NETUID))
        );

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_AMOUNT);
        IFullSettler.InputOrderData memory inputOrderData = _createStakeInputOrderData(asd, STAKE_AMOUNT);
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        taoSettler.open(order);

        // USDC received from the WTAO→USDC swap is held by the settler
        assertEq(usdc.balanceOf(address(taoSettler)), INPUT_AMOUNT);

        // Order is recorded as Deposited
        IFullSettler.OrderData memory expectedOrderData =
            _buildExpectedOrderData(inputOrderData, destSettler, fillDeadline, INPUT_AMOUNT);
        assertEq(uint256(taoSettler.orderStatus(expectedOrderData.orderIdentifier())), 1);
    }

    function test_open_stake_input_revert_with_native_value() public {
        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        MockStakingPrecompile(payable(STAKING_PRECOMPILE)).setRemoveStakeReleaseAmount(STAKE_AMOUNT);

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_AMOUNT);
        IFullSettler.InputOrderData memory inputOrderData = _createStakeInputOrderData(asd, STAKE_AMOUNT);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 days));

        vm.deal(user, 1 ether);
        vm.prank(user);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        taoSettler.open{value: 1}(order);
    }

    /// @dev Reverts when quoted `inputAmountToSwapFrom` exceeds native available after unstake (WETH deposit).
    function test_open_stake_input_revert_insufficient_native_after_unstake() public {
        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        mockRouter.setAmountOutToReturn(INPUT_AMOUNT);
        usdc.mint(address(mockRouter), INPUT_AMOUNT * 10);

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_AMOUNT);
        IFullSettler.InputOrderData memory inputOrderData = _createStakeInputOrderData(asd, STAKE_AMOUNT + 1);
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__LowerThanExpectedTaoAfterUnstake.selector);
        taoSettler.open(order);
    }

    /// @dev Stake-input swap uses all TAO produced by unstaking, not just the quoted minimum.
    function test_open_stake_input_swaps_full_unstake_proceeds_not_quoted_minimum() public {
        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        MockStakingPrecompile(payable(STAKING_PRECOMPILE)).setRemoveStakeReleaseAmount(STAKE_AMOUNT);
        mockRouter.setAmountOutToReturn(INPUT_AMOUNT);
        usdc.mint(address(mockRouter), INPUT_AMOUNT * 10);

        uint256 quotedTao = STAKE_AMOUNT / 2;
        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_AMOUNT);
        IFullSettler.InputOrderData memory inputOrderData = _createStakeInputOrderData(asd, quotedTao);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 days));

        uint256 routerWethBefore = mockWeth.balanceOf(address(mockRouter));

        vm.prank(user);
        taoSettler.open(order);

        assertEq(mockWeth.balanceOf(address(mockRouter)) - routerWethBefore, STAKE_AMOUNT);
    }

    /// @dev Reverts when unstake releases less native than quoted minimum `inputAmountToSwapFrom`.
    function test_open_stake_input_revert_less_tao_than_quoted_after_unstake() public {
        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        uint256 actualTaoReceived = STAKE_AMOUNT - 1;
        MockStakingPrecompile(payable(STAKING_PRECOMPILE)).setRemoveStakeReleaseAmount(actualTaoReceived);

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_AMOUNT);
        IFullSettler.InputOrderData memory inputOrderData = _createStakeInputOrderData(asd, STAKE_AMOUNT);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 days));

        vm.prank(user);
        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__LowerThanExpectedTaoAfterUnstake.selector);
        taoSettler.open(order);
    }

    /// @dev Pre-existing native balance is excluded; only this unstake's proceeds are swapped.
    function test_open_stake_input_swaps_unstake_proceeds_leaving_preexisting_balance() public {
        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        uint256 preExistingBalance = 5 ether;
        uint256 releasedTao = STAKE_AMOUNT;
        uint256 quotedTao = STAKE_AMOUNT / 2;
        vm.deal(address(taoSettler), preExistingBalance);
        MockStakingPrecompile(payable(STAKING_PRECOMPILE)).setRemoveStakeReleaseAmount(releasedTao);
        mockRouter.setAmountOutToReturn(INPUT_AMOUNT);
        usdc.mint(address(mockRouter), INPUT_AMOUNT * 10);

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_AMOUNT);
        IFullSettler.InputOrderData memory inputOrderData = _createStakeInputOrderData(asd, quotedTao);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 days));

        uint256 routerWethBefore = mockWeth.balanceOf(address(mockRouter));

        vm.prank(user);
        taoSettler.open(order);

        assertEq(mockWeth.balanceOf(address(mockRouter)) - routerWethBefore, releasedTao);
        assertEq(address(taoSettler).balance, preExistingBalance);
    }

    /// @dev Stranded native from a prior order cannot be swept via a tiny unstake and inflated quote.
    function test_open_stake_input_revert_cannot_sweep_preexisting_balance() public {
        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        uint256 strandedBalance = 5 ether;
        vm.deal(address(taoSettler), strandedBalance);
        MockStakingPrecompile(payable(STAKING_PRECOMPILE)).setRemoveStakeReleaseAmount(1);

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_AMOUNT);
        IFullSettler.InputOrderData memory inputOrderData = _createStakeInputOrderData(asd, strandedBalance);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 days));

        vm.prank(user);
        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__LowerThanExpectedTaoAfterUnstake.selector);
        taoSettler.open(order);
    }

    /// @dev If unstake yields zero TAO, quoted wrap amount reverts.
    function test_open_stake_input_revert_if_no_tao_received() public {
        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        MockStakingPrecompile(payable(STAKING_PRECOMPILE)).setRemoveStakeReleaseAmount(0);

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_AMOUNT);
        IFullSettler.InputOrderData memory inputOrderData = _createStakeInputOrderData(asd, STAKE_AMOUNT);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 days));

        vm.prank(user);
        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__LowerThanExpectedTaoAfterUnstake.selector);
        taoSettler.open(order);
    }

    /// @dev M-09 regression: `transferStakeFrom` must use the caller EVM address as stake source. There is no
    ///      `stakerColdkey` on `InputOrderData` anymore; a different `vm.prank` must change the expected source.
    function test_open_stake_transferStakeFrom_source_is_always_msg_sender() public {
        address anotherUser = makeAddr("anotherUser");

        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        MockStakingPrecompile(payable(STAKING_PRECOMPILE)).setRemoveStakeReleaseAmount(STAKE_AMOUNT);
        mockRouter.setAmountOutToReturn(INPUT_AMOUNT);
        usdc.mint(address(mockRouter), INPUT_AMOUNT * 10);

        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStakeFrom.selector,
                anotherUser,
                address(taoSettler),
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                STAKE_AMOUNT
            )
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.removeStake.selector, HOTKEY, STAKE_AMOUNT, uint256(NETUID))
        );

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_AMOUNT);
        IFullSettler.InputOrderData memory inputOrderData =
            _createStakeInputOrderDataForUser(asd, STAKE_AMOUNT, anotherUser);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 days));

        vm.prank(anotherUser);
        taoSettler.open(order);

        assertEq(usdc.balanceOf(address(taoSettler)), INPUT_AMOUNT);
    }

    // ============================================================================
    // -------------------- Origin Open — non-stake input path -------------------
    // ============================================================================

    /// @dev isStake == false: falls through to the base _transferInputTokens (normal ERC20 transfer).
    function test_open_non_stake_falls_through_to_super() public {
        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        usdc.mint(user, INPUT_AMOUNT);

        IFullSettler.InputOrderData memory inputOrderData = _createNonStakeInputOrderData();
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 days));

        vm.startPrank(user);
        usdc.approve(address(taoSettler), INPUT_AMOUNT);
        taoSettler.open(order);
        vm.stopPrank();

        assertEq(usdc.balanceOf(address(taoSettler)), INPUT_AMOUNT);
        assertEq(usdc.balanceOf(user), 0);
    }

    /// @dev subtensorData present but isStake == false → revert with InvalidCall.
    function test_open_non_stake_with_subtensorData_reverts() public {
        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.InputOrderData memory inputOrderData = IFullSettler.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            inputAmountToSwapFrom: 0,
            poolFee: 0,
            swapDeadline: 0,
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: address(outputToken),
            outputAmount: OUTPUT_AMOUNT,
            destinationChainId: DEST_CHAIN_ID,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: abi.encode(asd),
            refundTo: user
        });
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 days));

        usdc.mint(user, INPUT_AMOUNT);
        vm.startPrank(user);
        usdc.approve(address(taoSettler), INPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        taoSettler.open(order);
        vm.stopPrank();
    }

    // ============================================================================
    // -------------------- Precompile failure paths -----------------------------
    // ============================================================================

    /// @dev addStake precompile call returns failure → assembly revert propagates.
    function test_fill_stake_revert_addStake_fails() public {
        vm.mockCallRevert(ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.addStake.selector), "");

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(OUTPUT_AMOUNT);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, address(0));
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, STAKE_NATIVE_WEI);
        vm.prank(solver);
        vm.expectRevert();
        taoSettler.fill{value: STAKE_NATIVE_WEI}(orderId, abi.encode(orderData), "");
    }

    /// @dev addStake succeeds but transferStake precompile call returns failure → revert.
    function test_fill_stake_revert_transferStake_fails() public {
        vm.mockCallRevert(ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.transferStake.selector), "");

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(OUTPUT_AMOUNT);
        IFullSettler.OrderData memory orderData = _createStakeOrderData(asd, address(0));
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, STAKE_NATIVE_WEI);
        vm.prank(solver);
        vm.expectRevert();
        taoSettler.fill{value: STAKE_NATIVE_WEI}(orderId, abi.encode(orderData), "");
    }

    /// @dev transferStakeFrom precompile call returns failure → assembly revert propagates.
    function test_open_stake_revert_transferStakeFrom_fails() public {
        vm.mockCallRevert(ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.transferStakeFrom.selector), "");

        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_AMOUNT);
        IFullSettler.InputOrderData memory inputOrderData = _createStakeInputOrderData(asd, STAKE_AMOUNT);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 days));

        vm.prank(user);
        vm.expectRevert();
        taoSettler.open(order);
    }

    /// @dev transferStakeFrom succeeds but removeStake precompile call returns failure → revert.
    function test_open_stake_revert_removeStake_fails() public {
        vm.mockCall(ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.transferStakeFrom.selector), "");
        vm.mockCallRevert(ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.removeStake.selector), "");

        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_AMOUNT);
        IFullSettler.InputOrderData memory inputOrderData = _createStakeInputOrderData(asd, STAKE_AMOUNT);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 days));

        vm.prank(user);
        vm.expectRevert();
        taoSettler.open(order);
    }

    /// @dev Native ETH transfer to a rejecting recipient → assembly revert propagates.
    function test_fill_non_stake_revert_native_transfer_fails() public {
        EthRejecter rejectRecipient = new EthRejecter();

        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.OrderData memory orderData = IFullSettler.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 days),
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: address(outputToken),
            outputAmount: OUTPUT_AMOUNT,
            originChainId: ORIGIN_CHAIN_ID,
            destinationChainId: CHAIN_ID,
            recipient: address(rejectRecipient).toBytes32(),
            destinationSettler: address(taoSettler).toBytes32(),
            subtensorData: abi.encode(asd),
            refundTo: address(0),
            nonce: 1
        });
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        vm.expectRevert();
        taoSettler.fill{value: OUTPUT_AMOUNT}(orderId, abi.encode(orderData), "");
    }

    /// @dev Covers TaoFullSettler._executeFill `msg.value > 0` native payout path failure.
    function test_fill_non_stake_native_output_with_native_value_transfer_failed_reverts() public {
        EthRejecter rejectRecipient = new EthRejecter();

        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.OrderData memory orderData = _createNonStakeOrderData(asd, NATIVE_TOKEN);
        orderData.recipient = address(rejectRecipient).toBytes32();
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__TransferFailed.selector);
        taoSettler.fill{value: OUTPUT_AMOUNT}(orderId, abi.encode(orderData), "");
    }

    /// @dev Covers TaoFullSettler._executeFill unwrap path failure when recipient rejects ETH.
    function test_fill_non_stake_native_output_with_weth_auto_unwrap_transfer_failed_reverts() public {
        EthRejecter rejectRecipient = new EthRejecter();

        TaoFullSettler.SubtensorData memory asd = _createEmptySubtensorDataData();
        IFullSettler.OrderData memory orderData = _createNonStakeOrderData(asd, NATIVE_TOKEN);
        orderData.recipient = address(rejectRecipient).toBytes32();
        bytes32 orderId = orderData.orderIdentifier();

        mockWeth.mint(solver, OUTPUT_AMOUNT);

        vm.startPrank(solver);
        mockWeth.approve(address(taoSettler), OUTPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__TransferFailed.selector);
        taoSettler.fill(orderId, abi.encode(orderData), "");
        vm.stopPrank();
    }

    // ============================================================================
    // -------------------- TransferTao fill paths -----------------------------
    // ============================================================================

    function test_fill_transfer_tao_native_success() public {
        TaoFullSettler.SubtensorData memory sd = _createTransferTaoSubtensorData(RECIPIENT_COLDKEY);
        IFullSettler.OrderData memory orderData = _createTransferTaoOrderData(sd);
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        taoSettler.fill{value: OUTPUT_AMOUNT}(orderId, abi.encode(orderData), "");

        assertEq(
            MockBalanceTransferPrecompile(payable(BALANCE_TRANSFER_PRECOMPILE)).lastDestination(), RECIPIENT_COLDKEY
        );
        assertEq(MockBalanceTransferPrecompile(payable(BALANCE_TRANSFER_PRECOMPILE)).lastValue(), OUTPUT_AMOUNT);
    }

    function test_fill_transfer_tao_zero_recipient_succeeds() public {
        TaoFullSettler.SubtensorData memory sd = _createTransferTaoSubtensorData(RECIPIENT_COLDKEY);
        IFullSettler.OrderData memory orderData = _createTransferTaoOrderData(sd);
        orderData.recipient = bytes32(0);
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        taoSettler.fill{value: OUTPUT_AMOUNT}(orderId, abi.encode(orderData), "");

        assertEq(
            MockBalanceTransferPrecompile(payable(BALANCE_TRANSFER_PRECOMPILE)).lastDestination(), RECIPIENT_COLDKEY
        );
        assertEq(MockBalanceTransferPrecompile(payable(BALANCE_TRANSFER_PRECOMPILE)).lastValue(), OUTPUT_AMOUNT);
    }

    function test_fill_transfer_tao_zero_coldkey_reverts() public {
        TaoFullSettler.SubtensorData memory sd = _createTransferTaoSubtensorData(bytes32(0));
        IFullSettler.OrderData memory orderData = _createTransferTaoOrderData(sd);
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidRecipient.selector);
        taoSettler.fill{value: OUTPUT_AMOUNT}(orderId, abi.encode(orderData), "");
    }

    function test_fill_transfer_tao_wrong_output_token_reverts() public {
        TaoFullSettler.SubtensorData memory sd = _createTransferTaoSubtensorData(RECIPIENT_COLDKEY);
        IFullSettler.OrderData memory orderData = _createTransferTaoOrderData(sd);
        orderData.outputToken = address(outputToken);
        bytes32 orderId = orderData.orderIdentifier();

        outputToken.mint(solver, OUTPUT_AMOUNT);
        vm.startPrank(solver);
        outputToken.approve(address(taoSettler), OUTPUT_AMOUNT);
        vm.expectRevert(IFullSettler.FullSettler__InvalidCall.selector);
        taoSettler.fill(orderId, abi.encode(orderData), "");
        vm.stopPrank();
    }

    function test_fill_transfer_tao_precompile_failure_reverts() public {
        vm.mockCallRevert(
            BALANCE_TRANSFER_PRECOMPILE, abi.encodeWithSelector(ISubtensorBalanceTransfer.transfer.selector), ""
        );

        TaoFullSettler.SubtensorData memory sd = _createTransferTaoSubtensorData(RECIPIENT_COLDKEY);
        IFullSettler.OrderData memory orderData = _createTransferTaoOrderData(sd);
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        vm.expectRevert();
        taoSettler.fill{value: OUTPUT_AMOUNT}(orderId, abi.encode(orderData), "");
    }

    function test_fill_evm_output_zero_recipient_reverts() public {
        IFullSettler.OrderData memory orderData =
            _createNonStakeOrderData(_createEmptySubtensorDataData(), NATIVE_TOKEN);
        orderData.recipient = bytes32(0);
        bytes32 orderId = orderData.orderIdentifier();

        vm.deal(solver, OUTPUT_AMOUNT);
        vm.prank(solver);
        vm.expectRevert(IFullSettler.FullSettler__InvalidRecipient.selector);
        taoSettler.fill{value: OUTPUT_AMOUNT}(orderId, abi.encode(orderData), "");
    }

    function test_open_transfer_tao_metadata_on_origin_succeeds() public {
        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(SUBTENSOR_CHAIN_ID, destSettler);

        TaoFullSettler.SubtensorData memory sd = _createTransferTaoSubtensorData(RECIPIENT_COLDKEY);
        IFullSettler.InputOrderData memory inputOrderData = IFullSettler.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            inputAmountToSwapFrom: 0,
            poolFee: 0,
            swapDeadline: 0,
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: NATIVE_TOKEN,
            outputAmount: OUTPUT_AMOUNT,
            destinationChainId: SUBTENSOR_CHAIN_ID,
            recipient: bytes32(0),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: abi.encode(sd),
            refundTo: user
        });
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, uint32(block.timestamp + 1 days));

        usdc.mint(user, INPUT_AMOUNT);
        vm.startPrank(user);
        usdc.approve(address(taoSettler), INPUT_AMOUNT);
        taoSettler.open(order);
        vm.stopPrank();

        assertEq(usdc.balanceOf(address(taoSettler)), INPUT_AMOUNT);
    }

    // ============================================================================
    // -------------------- Refund — USDC to order.user --------------------------
    // ============================================================================

    /// @dev `recipientColdkey` is the stake owner. The USDC refund still pays `order.user`.
    function test_refund_alpha_stake_pays_evm_user() public {
        bytes32 destSettler = bytes32(uint256(0xdeadbeef));
        vm.prank(admin);
        taoSettler.setDestinationSettler(DEST_CHAIN_ID, destSettler);

        MockStakingPrecompile(payable(STAKING_PRECOMPILE)).setRemoveStakeReleaseAmount(STAKE_AMOUNT);
        mockRouter.setAmountOutToReturn(INPUT_AMOUNT);
        usdc.mint(address(mockRouter), INPUT_AMOUNT * 10);

        TaoFullSettler.SubtensorData memory asd = _createSubtensorData(STAKE_AMOUNT);
        IFullSettler.InputOrderData memory inputOrderData = _createStakeInputOrderData(asd, STAKE_AMOUNT);
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        OnchainCrossChainOrder memory order = _createOnchainOrder(inputOrderData, fillDeadline);

        vm.prank(user);
        taoSettler.open(order);

        IFullSettler.OrderData memory orderData =
            _buildExpectedOrderData(inputOrderData, destSettler, fillDeadline, INPUT_AMOUNT);

        vm.warp(fillDeadline);
        uint256 userUsdcBefore = usdc.balanceOf(user);

        vm.prank(admin);
        taoSettler.refund(orderData);

        assertEq(usdc.balanceOf(user), userUsdcBefore + INPUT_AMOUNT);
        assertEq(MockBalanceTransferPrecompile(payable(BALANCE_TRANSFER_PRECOMPILE)).lastValue(), 0);
        assertEq(
            uint256(taoSettler.orderStatus(orderData.orderIdentifier())), uint256(IFullSettler.OrderStatus.Refunded)
        );
    }

    // ============================================================================
    // ----------------------------- Helper Functions -----------------------------
    // ============================================================================

    function _createTransferTaoOrderData(
        TaoFullSettler.SubtensorData memory sd
    ) internal view returns (IFullSettler.OrderData memory) {
        return IFullSettler.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 days),
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: NATIVE_TOKEN,
            outputAmount: OUTPUT_AMOUNT,
            originChainId: ORIGIN_CHAIN_ID,
            destinationChainId: CHAIN_ID,
            recipient: recipient.toBytes32(),
            destinationSettler: address(taoSettler).toBytes32(),
            subtensorData: abi.encode(sd),
            refundTo: address(0),
            nonce: 1
        });
    }

    /// @param subtensorAmount For destination fills: minimum alpha out (`subtensorData.amount`). For origin stake-input: alpha to remove.
    function _createSubtensorData(
        uint256 subtensorAmount
    ) internal pure returns (TaoFullSettler.SubtensorData memory) {
        return TaoFullSettler.SubtensorData({
            operationType: TaoFullSettler.SubtensorOperation.AlphaStake,
            netuid: NETUID,
            delegatorHotkey: HOTKEY,
            recipientColdkey: RECIPIENT_COLDKEY,
            amount: subtensorAmount
        });
    }

    function _createEmptySubtensorDataData() internal pure returns (TaoFullSettler.SubtensorData memory) {
        return TaoFullSettler.SubtensorData({
            operationType: TaoFullSettler.SubtensorOperation.None,
            netuid: NETUID,
            delegatorHotkey: HOTKEY,
            recipientColdkey: RECIPIENT_COLDKEY,
            amount: 0
        });
    }

    function _createTransferTaoSubtensorData(
        bytes32 recipientColdkey
    ) internal pure returns (TaoFullSettler.SubtensorData memory) {
        return TaoFullSettler.SubtensorData({
            operationType: TaoFullSettler.SubtensorOperation.TransferTao,
            netuid: 0,
            delegatorHotkey: bytes32(0),
            recipientColdkey: recipientColdkey,
            amount: 0
        });
    }

    /// @dev OrderData for destination fill tests (stake path). outputToken is configurable
    ///      because stake+native uses address(0), stake+swap uses address(mockWeth).
    function _createStakeOrderData(
        TaoFullSettler.SubtensorData memory asd,
        address _outputToken
    ) internal view returns (IFullSettler.OrderData memory) {
        return IFullSettler.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 days),
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: _outputToken,
            outputAmount: STAKE_NATIVE_WEI,
            originChainId: ORIGIN_CHAIN_ID,
            destinationChainId: CHAIN_ID,
            recipient: recipient.toBytes32(),
            destinationSettler: address(taoSettler).toBytes32(),
            subtensorData: abi.encode(asd),
            refundTo: address(0),
            nonce: 1
        });
    }

    /// @dev OrderData for destination fill tests (non-stake path).
    function _createNonStakeOrderData(
        TaoFullSettler.SubtensorData memory asd,
        address _outputToken
    ) internal view returns (IFullSettler.OrderData memory) {
        return IFullSettler.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 days),
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: _outputToken,
            outputAmount: OUTPUT_AMOUNT,
            originChainId: ORIGIN_CHAIN_ID,
            destinationChainId: CHAIN_ID,
            recipient: recipient.toBytes32(),
            destinationSettler: address(taoSettler).toBytes32(),
            subtensorData: abi.encode(asd),
            refundTo: address(0),
            nonce: 1
        });
    }

    /// @dev OrderData with arbitrary subtensorData bytes (e.g. "" for H2).
    function _createOrderDataWithSubtensorData(
        bytes memory subtensorData_,
        address _outputToken
    ) internal view returns (IFullSettler.OrderData memory) {
        return IFullSettler.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 days),
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: _outputToken,
            outputAmount: OUTPUT_AMOUNT,
            originChainId: ORIGIN_CHAIN_ID,
            destinationChainId: CHAIN_ID,
            recipient: recipient.toBytes32(),
            destinationSettler: address(taoSettler).toBytes32(),
            subtensorData: subtensorData_,
            refundTo: address(0),
            nonce: 1
        });
    }

    function _fillWst(
        ERC20Mock wst
    ) internal {
        wst.mint(solver, OUTPUT_AMOUNT);
        IFullSettler.OrderData memory orderData = _createOrderDataWithSubtensorData("", address(wst));

        vm.expectCall(STAKING_PRECOMPILE, bytes(""), 0);

        vm.startPrank(solver);
        wst.approve(address(taoSettler), OUTPUT_AMOUNT);
        taoSettler.fill(orderData.orderIdentifier(), abi.encode(orderData), "");
        vm.stopPrank();

        assertEq(wst.balanceOf(recipient), OUTPUT_AMOUNT);
        assertEq(wst.balanceOf(solver), 0);
    }

    function _createSwapFillerData() internal view returns (bytes memory) {
        return abi.encode(
            IFullSettler.SwapData({
                poolFee: 3000,
                inputToken: address(inputToken),
                inputAmount: SWAP_INPUT_AMOUNT,
                swapDeadline: uint32(block.timestamp + 60),
                refundAddress: solver
            })
        );
    }

    /// @dev InputOrderData for origin open tests — stake path.
    function _createStakeInputOrderData(
        TaoFullSettler.SubtensorData memory asd,
        uint256 stakeAmount
    ) internal view returns (IFullSettler.InputOrderData memory) {
        return _createStakeInputOrderDataForUser(asd, stakeAmount, user);
    }

    function _createStakeInputOrderDataForUser(
        TaoFullSettler.SubtensorData memory asd,
        uint256 stakeAmount,
        address orderUser
    ) internal view returns (IFullSettler.InputOrderData memory) {
        return IFullSettler.InputOrderData({
            user: orderUser,
            inputTokenToSwapFrom: address(0),
            // For stake-input orders, inputAmountToSwapFrom is the minimum TAO we expect from unstaking.
            // The swap uses the full measured unstake proceeds when that exceeds the minimum.
            inputAmountToSwapFrom: stakeAmount,
            poolFee: 3000,
            swapDeadline: uint32(block.timestamp + 60),
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: NATIVE_TOKEN,
            outputAmount: OUTPUT_AMOUNT,
            destinationChainId: DEST_CHAIN_ID,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: abi.encode(asd),
            refundTo: orderUser
        });
    }

    /// @dev InputOrderData for origin open tests — non-stake path (direct ERC20 transfer).
    function _createNonStakeInputOrderData() internal view returns (IFullSettler.InputOrderData memory) {
        return IFullSettler.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            inputAmountToSwapFrom: 0,
            poolFee: 0,
            swapDeadline: 0,
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: address(outputToken),
            outputAmount: OUTPUT_AMOUNT,
            destinationChainId: DEST_CHAIN_ID,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: user
        });
    }

    function _createOnchainOrder(
        IFullSettler.InputOrderData memory inputOrderData,
        uint32 fillDeadline
    ) internal view returns (OnchainCrossChainOrder memory) {
        return OnchainCrossChainOrder({
            fillDeadline: fillDeadline,
            orderDataType: taoSettler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(inputOrderData)
        });
    }

    /// @dev Builds the OrderData that open() records on-chain, for orderId assertion.
    ///      actualInputAmount is the USDC amount after the swap (may differ from inputAmount
    ///      if the router returns more than the minimum).
    function _buildExpectedOrderData(
        IFullSettler.InputOrderData memory inp,
        bytes32 destSettler,
        uint32 fillDeadline,
        uint256 actualInputAmount
    ) internal view returns (IFullSettler.OrderData memory) {
        return IFullSettler.OrderData({
            user: inp.user,
            fillDeadline: fillDeadline,
            inputToken: inp.inputToken,
            inputAmount: actualInputAmount,
            outputToken: inp.outputToken,
            outputAmount: inp.outputAmount,
            originChainId: block.chainid,
            destinationChainId: inp.destinationChainId,
            recipient: inp.recipient,
            destinationSettler: destSettler,
            subtensorData: inp.subtensorData,
            refundTo: inp.refundTo,
            nonce: 1
        });
    }

    // -------------------- Precompile mock helpers ----------------------------

    function _getStakeCalldata() internal pure returns (bytes memory) {
        // Must match `addressMapping(address(taoSettler))` (mocked as RECIPIENT_COLDKEY in setUp).
        return abi.encodeWithSelector(IStakingPrecompile.getStake.selector, HOTKEY, RECIPIENT_COLDKEY, uint256(NETUID));
    }
}
