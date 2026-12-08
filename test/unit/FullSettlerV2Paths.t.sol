// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import {FullSettlerV2} from "../../src/contracts/FullSettlerV2.sol";
import {TaoFullSettlerV2} from "../../src/contracts/bridge-specific-settlers/TaoFullSettlerV2.sol";
import {TaoGammaMintHelper} from "../../src/contracts/TaoGammaMintHelper.sol";
import {
    GaslessCrossChainOrder,
    OnchainCrossChainOrder,
    ResolvedCrossChainOrder
} from "../../src/interfaces/external/ERC7683.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {IStakingPrecompile, ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {ISUBTENSOR_BALANCE_TRANSFER_ADDRESS} from "../../src/interfaces/external/ISubtensorBalanceTransfer.sol";
import {IFullSettlerV2} from "../../src/interfaces/IFullSettlerV2.sol";
import {SendParam, MessagingFee, OFTReceipt} from "@layerzerolabs/lz-evm-oapp-v2/contracts/oft/interfaces/IOFT.sol";
import {MessagingReceipt} from "@layerzerolabs/lz-evm-protocol-v2/contracts/interfaces/ILayerZeroEndpointV2.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";
import {StargatePoolMock} from "../mocks/StargatePoolMock.sol";
import {MockBalanceTransferPrecompile} from "../utils/MockBalanceTransferPrecompile.sol";
import {MockRouter} from "../utils/MockRouter.sol";
import {MockStakingPrecompile} from "../utils/MockStakingPrecompile.sol";
import {MockWETH} from "../utils/MockWETH.sol";
import {NeuronEtch} from "../utils/NeuronEtch.sol";

contract FullSettlerV2PathsTest is Test {
    using AddressToBytes32 for address;

    uint256 internal constant AMOUNT = 1000e6;
    uint256 internal constant SWAP_IN = 2000e6;
    uint32 internal constant DST_EID = 30_110;
    uint256 internal constant SUBTENSOR = 964;

    FullSettlerV2 internal settler;
    MockUSDC internal usdc;
    ERC20Mock internal outputToken;
    ERC20Mock internal inputToken;
    MockWETH internal weth;
    MockRouter internal router;
    StargatePoolMock internal stargate;

    address internal admin = makeAddr("admin");
    address internal user = makeAddr("user");
    address internal solver = makeAddr("solver");
    address internal recipient = makeAddr("recipient");
    address internal payTo = makeAddr("payTo");
    address internal root = makeAddr("root");
    bytes32 internal orderType;
    uint256 internal otherChain;

    function setUp() public {
        usdc = new MockUSDC();
        outputToken = new ERC20Mock();
        inputToken = new ERC20Mock();
        weth = new MockWETH();
        router = new MockRouter();
        stargate = new StargatePoolMock(address(usdc), true);
        stargate.setNativeFee(1);

        settler = new FullSettlerV2(
            address(usdc), 8453, address(usdc), address(weth), admin, root, SUBTENSOR, address(stargate), DST_EID
        );
        orderType = settler.ONCHAIN_ORDER_DATA_TYPEHASH();

        otherChain = block.chainid + 1;
        vm.startPrank(admin);
        settler.setDestinationSettler(block.chainid, address(settler).toBytes32());
        settler.setDestinationSettler(otherChain, bytes32(uint256(1)));
        settler.setRouter(address(router));
        settler.grantRole(settler.SOLVER_ROLE(), solver);
        vm.stopPrank();

        usdc.mint(user, AMOUNT * 20);
        usdc.mint(address(router), AMOUNT * 20);
        outputToken.mint(solver, AMOUNT * 20);
        outputToken.mint(address(router), AMOUNT * 20);
        inputToken.mint(user, SWAP_IN * 20);
        inputToken.mint(solver, SWAP_IN * 20);
        vm.deal(address(weth), 100 ether);
        weth.mint(address(router), 100 ether);
        weth.mint(solver, 100 ether);

        vm.prank(user);
        usdc.approve(address(settler), type(uint256).max);
        vm.prank(user);
        inputToken.approve(address(settler), type(uint256).max);
        vm.prank(solver);
        outputToken.approve(address(settler), type(uint256).max);
        vm.prank(solver);
        inputToken.approve(address(settler), type(uint256).max);
        vm.prank(solver);
        weth.approve(address(settler), type(uint256).max);
    }

    function test_constructor_reverts_on_zero_config() public {
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new FullSettlerV2(
            address(0), 8453, address(usdc), address(weth), admin, root, SUBTENSOR, address(stargate), DST_EID
        );
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new FullSettlerV2(
            address(usdc), 8453, address(0), address(weth), admin, root, SUBTENSOR, address(stargate), DST_EID
        );
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new FullSettlerV2(
            address(usdc), 0, address(usdc), address(weth), admin, root, SUBTENSOR, address(stargate), DST_EID
        );
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new FullSettlerV2(
            address(usdc), 8453, address(usdc), address(0), admin, root, SUBTENSOR, address(stargate), DST_EID
        );
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new FullSettlerV2(
            address(usdc), 8453, address(usdc), address(weth), address(0), root, SUBTENSOR, address(stargate), DST_EID
        );
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new FullSettlerV2(
            address(usdc), 8453, address(usdc), address(weth), admin, address(0), SUBTENSOR, address(stargate), DST_EID
        );
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new FullSettlerV2(address(usdc), 8453, address(usdc), address(weth), admin, root, 0, address(stargate), DST_EID);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new FullSettlerV2(
            address(usdc), 8453, address(usdc), address(weth), admin, root, SUBTENSOR, address(0), DST_EID
        );
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new FullSettlerV2(
            address(usdc), 8453, address(usdc), address(weth), admin, root, SUBTENSOR, address(stargate), 0
        );
    }

    function test_admin_setters_and_pause() public {
        vm.startPrank(admin);
        settler.setDestinationSettler(99, bytes32(uint256(0x99)));
        settler.setProtocolFeeBps(25);
        settler.setRouter(address(router));
        settler.setLzComposeGasLimit(150_000);
        settler.pause();
        settler.unpause();
        vm.stopPrank();

        assertEq(settler.chainToDestinationSettler(99), bytes32(uint256(0x99)));
        assertEq(settler.protocolFeeBps(), 25);
        assertEq(settler.lzComposeGasLimit(), 150_000);
        assertFalse(settler.paused());
    }

    function test_admin_setters_revert_for_bad_values_and_unauthorized() public {
        vm.startPrank(user);
        vm.expectRevert();
        settler.setDestinationSettler(1, bytes32(uint256(1)));
        vm.expectRevert();
        settler.setProtocolFeeBps(1);
        vm.expectRevert();
        settler.setRouter(address(router));
        vm.expectRevert();
        settler.setLzComposeGasLimit(1);
        vm.expectRevert();
        settler.pause();
        vm.expectRevert();
        settler.unpause();
        vm.stopPrank();

        vm.startPrank(admin);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        settler.setProtocolFeeBps(10_001);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        settler.setLzComposeGasLimit(0);
        vm.stopPrank();
    }

    function test_openFor_and_resolveFor_reject_a_blank_order() public {
        GaslessCrossChainOrder memory blank;
        vm.expectRevert(abi.encodeWithSelector(ECDSA.ECDSAInvalidSignatureLength.selector, 0));
        settler.openFor(blank, "", "");
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        settler.resolveFor(blank, "");
    }

    function test_receive_reverts_unless_sender_is_weth() public {
        vm.deal(user, 1);
        vm.prank(user);
        (bool ok,) = address(settler).call{value: 1}("");
        assertFalse(ok);
    }

    function test_open_reverts_for_invalid_orders() public {
        IFullSettlerV2.InputOrderData memory input = _input();
        input.user = solver;
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidOrderUser.selector);
        _open(input);

        OnchainCrossChainOrder memory wrongType = _envelope(input);
        wrongType.orderDataType = bytes32(uint256(1));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidOrderDataType.selector);
        vm.prank(user);
        settler.open(wrongType);

        OnchainCrossChainOrder memory trailing = _envelope(input);
        trailing.orderData = bytes.concat(trailing.orderData, hex"00");
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidOrderDataType.selector);
        vm.prank(user);
        settler.open(trailing);

        input = _input();
        input.destinationChainId = 999;
        vm.expectRevert(IFullSettlerV2.FullSettler__DestinationSettlerNotSet.selector);
        _open(input);

        input = _input();
        input.inputAmount = 0;
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        _open(input);

        input = _input();
        input.inputToken = address(outputToken);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidInputToken.selector);
        _open(input);

        input = _input();
        input.refundTo = address(0);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidRefundTo.selector);
        _open(input);

        input = _input();
        input.refundTo = address(settler);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidRefundTo.selector);
        _open(input);

        vm.expectRevert(IFullSettlerV2.FullSettler__TimestampPassed.selector);
        _openAt(_input(), uint32(block.timestamp));

        uint32 tooFar = uint32(block.timestamp + settler.MAX_FILL_DEADLINE_DURATION() + 1);
        vm.expectRevert(IFullSettlerV2.FullSettler__FillDeadlineTooFar.selector);
        _openAt(_input(), tooFar);

        input = _input();
        input.recipient = bytes32(uint256(uint160(recipient)) | (uint256(1) << 160));
        vm.expectRevert(IFullSettlerV2.FullSettler__NonCanonicalRecipient.selector);
        _open(input);

        input = _input();
        input.deliveryBeneficiary = bytes32(uint256(1));
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidDelivery.selector);
        _open(input);

        vm.prank(admin);
        settler.setProtocolFeeBps(100);
        input = _input();
        input.maxProtocolFeeBps = 99;
        vm.expectRevert(IFullSettlerV2.FullSettler__ProtocolFeeExceedsMax.selector);
        _open(input);
    }

    function test_open_direct_reverts_for_value_or_stray_swap_amount() public {
        vm.deal(user, 1);
        vm.prank(user);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        settler.open{value: 1}(_envelope(_input()));

        IFullSettlerV2.InputOrderData memory input = _input();
        input.inputAmountToSwapFrom = 1;
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _open(input);

        input = _input();
        input.inputTokenToSwapFrom = address(inputToken);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _open(input);
    }

    function test_open_accepts_zero_recipient_and_a_finite_fee_cap() public {
        vm.prank(admin);
        settler.setProtocolFeeBps(50);
        IFullSettlerV2.InputOrderData memory input = _input();
        input.recipient = bytes32(0);
        input.maxProtocolFeeBps = 50;
        _open(input);
        assertEq(settler.balanceEscrowed(), AMOUNT - (AMOUNT * 50) / 10_000);
    }

    function test_open_with_protocol_fee_then_resolve_shows_the_net_amount() public {
        vm.prank(admin);
        settler.setProtocolFeeBps(100);
        _open(_input());
        assertEq(settler.balanceInFees(), (AMOUNT * 100) / 10_000);
        assertEq(settler.balanceEscrowed(), AMOUNT - settler.balanceInFees());

        ResolvedCrossChainOrder memory resolved = settler.resolve(_envelope(_input()));
        assertEq(resolved.minReceived[0].amount, AMOUNT - (AMOUNT * 100) / 10_000);
    }

    function test_open_swaps_an_erc20_into_usdc() public {
        router.setAmountOutToReturn(AMOUNT);
        IFullSettlerV2.InputOrderData memory input = _input();
        input.inputTokenToSwapFrom = address(inputToken);
        input.inputAmountToSwapFrom = SWAP_IN;
        input.swapDeadline = _deadline();
        input.poolFee = 500;
        _open(input);
        assertEq(settler.balanceEscrowed(), AMOUNT);
    }

    function test_open_swaps_native_into_usdc_and_reverts_on_a_bad_swap() public {
        router.setAmountOutToReturn(AMOUNT);
        IFullSettlerV2.InputOrderData memory input = _input();
        input.inputTokenToSwapFrom = settler.NATIVE_TOKEN();
        input.inputAmountToSwapFrom = 1 ether;
        input.swapDeadline = _deadline();
        vm.deal(user, 1 ether);
        vm.prank(user);
        settler.open{value: 1 ether}(_envelope(input));
        assertEq(settler.balanceEscrowed(), AMOUNT);

        vm.deal(user, 1 ether);
        vm.prank(user);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        settler.open{value: 1}(_envelope(input));

        vm.prank(admin);
        settler.setRouter(address(0));
        vm.deal(user, 1 ether);
        vm.prank(user);
        vm.expectRevert(IFullSettlerV2.FullSettler__SwapRouterNotSet.selector);
        settler.open{value: 1 ether}(_envelope(input));

        vm.prank(admin);
        settler.setRouter(address(router));
        input.swapDeadline = 0;
        vm.deal(user, 1 ether);
        vm.prank(user);
        vm.expectRevert(IFullSettlerV2.FullSettler__TimestampPassed.selector);
        settler.open{value: 1 ether}(_envelope(input));

        input.swapDeadline = _deadline();
        router.setAmountOutToReturn(AMOUNT - 1);
        vm.deal(user, 1 ether);
        vm.prank(user);
        vm.expectRevert(IFullSettlerV2.FullSettler__SwapAmountTooLow.selector);
        settler.open{value: 1 ether}(_envelope(input));
    }

    /// @dev amountIn 0 is SwapRouter02's "swap the router balance" flag. The mock would
    ///      pull nothing and still pay `amountOutToReturn` into escrow.
    function test_open_reverts_on_a_zero_native_swap_amount() public {
        router.setAmountOutToReturn(AMOUNT);
        IFullSettlerV2.InputOrderData memory input = _input();
        input.inputTokenToSwapFrom = settler.NATIVE_TOKEN();
        input.inputAmountToSwapFrom = 0;
        input.swapDeadline = _deadline();
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _open(input);
        assertEq(settler.balanceEscrowed(), 0);
    }

    function test_open_validates_subtensor_metadata_only_on_subtensor() public {
        vm.prank(admin);
        settler.setDestinationSettler(SUBTENSOR, address(settler).toBytes32());

        IFullSettlerV2.InputOrderData memory input = _input();
        input.subtensorData = hex"01";
        _open(input);

        input.destinationChainId = SUBTENSOR;
        input.subtensorData = "";
        _open(input);

        input.outputToken = settler.NATIVE_TOKEN();
        input.subtensorData = abi.encode(uint256(1), uint256(1), bytes32(uint256(0x11)), bytes32(0), uint256(1));
        input.destinationChainId = block.chainid + 1;
        _open(input);
    }

    function test_open_rejects_a_partial_subtensor_payload() public {
        vm.prank(admin);
        settler.setDestinationSettler(SUBTENSOR, address(settler).toBytes32());

        IFullSettlerV2.InputOrderData memory input = _input();
        input.destinationChainId = SUBTENSOR;
        input.outputToken = settler.NATIVE_TOKEN();

        bytes[4] memory shortPayloads;
        shortPayloads[0] = hex"01";
        shortPayloads[1] = abi.encode(uint256(0));
        shortPayloads[2] = abi.encode(uint256(3));
        shortPayloads[3] = abi.encode(uint256(1), uint256(1), bytes32(uint256(0x11)), bytes32(uint256(0x22)));
        for (uint256 i; i < shortPayloads.length; ++i) {
            input.subtensorData = shortPayloads[i];
            vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
            _open(input);
        }

        input.outputToken = address(weth);
        input.subtensorData = abi.encode(uint256(1));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _open(input);

        input.subtensorData = abi.encode(uint256(0), uint256(0), bytes32(0), bytes32(0), uint256(0));
        _open(input);
    }

    function test_open_alpha_stake_requires_a_native_output_and_a_uint16_netuid() public {
        vm.prank(admin);
        settler.setDestinationSettler(SUBTENSOR, address(settler).toBytes32());

        IFullSettlerV2.InputOrderData memory input = _input();
        input.destinationChainId = SUBTENSOR;

        input.subtensorData = abi.encode(uint256(1), uint256(1), bytes32(uint256(0x11)), bytes32(uint256(0x22)), 1);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _open(input);

        input.outputToken = address(weth);
        _open(input);

        input.subtensorData = abi.encode(uint256(1), uint256(1), bytes32(uint256(0x11)), bytes32(0), uint256(1));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidRecipient.selector);
        _open(input);

        input.outputToken = settler.NATIVE_TOKEN();
        input.subtensorData =
            abi.encode(uint256(1), uint256(1), bytes32(uint256(0x11)), bytes32(uint256(0x22)), uint256(1));
        _open(input);

        input.subtensorData = abi.encode(
            uint256(1), uint256(type(uint16).max), bytes32(uint256(0x11)), bytes32(uint256(0x22)), uint256(1)
        );
        _open(input);

        input.subtensorData = abi.encode(
            uint256(1), uint256(type(uint16).max) + 1, bytes32(uint256(0x11)), bytes32(uint256(0x22)), uint256(1)
        );
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _open(input);
    }

    function test_open_transfer_tao_requires_a_native_output() public {
        vm.prank(admin);
        settler.setDestinationSettler(SUBTENSOR, address(settler).toBytes32());

        IFullSettlerV2.InputOrderData memory input = _input();
        input.destinationChainId = SUBTENSOR;
        input.subtensorData = abi.encode(uint256(2), uint256(1), bytes32(uint256(0x11)), bytes32(uint256(0x22)), 1);

        input.outputToken = address(weth);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _open(input);

        input.outputToken = address(outputToken);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _open(input);

        input.outputToken = settler.NATIVE_TOKEN();
        input.subtensorData = abi.encode(uint256(2), uint256(1), bytes32(uint256(0x11)), bytes32(0), uint256(1));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidRecipient.selector);
        _open(input);

        input.subtensorData =
            abi.encode(uint256(2), uint256(1), bytes32(uint256(0x11)), bytes32(uint256(0x22)), uint256(1));
        _open(input);
    }

    function test_open_rejects_netuid_above_uint32_for_none_and_transfer_tao() public {
        vm.prank(admin);
        settler.setDestinationSettler(SUBTENSOR, address(settler).toBytes32());

        IFullSettlerV2.InputOrderData memory input = _input();
        input.destinationChainId = SUBTENSOR;
        input.outputToken = settler.NATIVE_TOKEN();
        uint256 tooWide = uint256(type(uint32).max) + 1;

        input.subtensorData = abi.encode(uint256(0), tooWide, bytes32(0), bytes32(0), uint256(0));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _open(input);

        input.subtensorData =
            abi.encode(uint256(2), tooWide, bytes32(uint256(0x11)), bytes32(uint256(0x22)), uint256(1));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _open(input);

        input.subtensorData = abi.encode(uint256(0), uint256(type(uint32).max), bytes32(0), bytes32(0), uint256(0));
        _open(input);
    }

    function test_fill_reverts_for_invalid_orders_and_a_second_fill() public {
        vm.expectRevert();
        vm.prank(user);
        settler.fill(bytes32(0), "", _pay(payTo));

        (IFullSettlerV2.OrderData memory order, bytes32 orderId) =
            _dest(address(outputToken), AMOUNT, recipient.toBytes32());
        order.destinationSettler = bytes32(uint256(1));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _fill(order, keccak256(abi.encode(order)));

        (order, orderId) = _dest(address(outputToken), AMOUNT, recipient.toBytes32());
        order.destinationChainId = block.chainid + 1;
        vm.expectRevert(abi.encodeWithSelector(IFullSettlerV2.FullSettler__WrongChain.selector, block.chainid + 1));
        _fill(order, keccak256(abi.encode(order)));

        (order, orderId) = _dest(address(outputToken), AMOUNT, recipient.toBytes32());
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidOrderId.selector);
        _fill(order, bytes32(uint256(orderId) ^ 1));

        (order, orderId) = _dest(address(outputToken), AMOUNT, recipient.toBytes32());
        order.fillDeadline = uint32(block.timestamp);
        vm.expectRevert(IFullSettlerV2.FullSettler__TimestampPassed.selector);
        _fill(order, keccak256(abi.encode(order)));

        (order, orderId) = _dest(address(outputToken), 0, recipient.toBytes32());
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        _fill(order, keccak256(abi.encode(order)));

        (order, orderId) = _dest(address(outputToken), AMOUNT, bytes32(0));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidRecipient.selector);
        _fill(order, keccak256(abi.encode(order)));

        (order, orderId) = _dest(address(outputToken), AMOUNT, recipient.toBytes32());
        _fill(order, orderId);
        vm.expectRevert(IFullSettlerV2.FullSettler__FillAlreadyExecuted.selector);
        _fill(order, orderId);
    }

    function test_fill_rejects_a_non_canonical_payTo_and_fills_native_and_weth_outputs() public {
        (IFullSettlerV2.OrderData memory order, bytes32 orderId) =
            _dest(address(outputToken), AMOUNT, recipient.toBytes32());
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidPayTo.selector);
        vm.prank(solver);
        settler.fill(orderId, abi.encode(order), _dirtyPayTo(bytes32(type(uint256).max)));

        (order, orderId) = _dest(address(outputToken), AMOUNT, recipient.toBytes32());
        order.deliveryBeneficiary = bytes32(uint256(1));
        order.deliveryEid = 1;
        order.nonce = 9;
        orderId = keccak256(abi.encode(order));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        vm.prank(solver);
        settler.fill(orderId, abi.encode(order), _pay(payTo));

        (order, orderId) = _dest(settler.NATIVE_TOKEN(), 1 ether, recipient.toBytes32());
        vm.deal(solver, 1 ether);
        vm.prank(solver);
        settler.fill{value: 1 ether}(orderId, abi.encode(order), _pay(payTo));
        assertEq(recipient.balance, 1 ether);

        order.nonce = 1;
        orderId = keccak256(abi.encode(order));
        vm.deal(solver, 2 ether);
        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        settler.fill{value: 2 ether}(orderId, abi.encode(order), _pay(payTo));

        (order, orderId) = _dest(address(outputToken), AMOUNT, recipient.toBytes32());
        order.nonce = 2;
        orderId = keccak256(abi.encode(order));
        vm.deal(solver, AMOUNT);
        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        settler.fill{value: AMOUNT}(orderId, abi.encode(order), _pay(payTo));

        (order, orderId) = _dest(address(weth), 1 ether, recipient.toBytes32());
        vm.deal(solver, 1 ether);
        vm.prank(solver);
        settler.fill{value: 1 ether}(orderId, abi.encode(order), _pay(payTo));
        assertEq(weth.balanceOf(recipient), 1 ether);

        (order, orderId) = _dest(settler.NATIVE_TOKEN(), 1 ether, recipient.toBytes32());
        order.nonce = 3;
        orderId = keccak256(abi.encode(order));
        vm.prank(solver);
        settler.fill(orderId, abi.encode(order), _pay(payTo));
        assertEq(recipient.balance, 2 ether);
    }

    function test_fill_reverts_on_short_filler_data() public {
        (IFullSettlerV2.OrderData memory order, bytes32 orderId) =
            _dest(address(outputToken), AMOUNT, recipient.toBytes32());
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidPayTo.selector);
        vm.prank(solver);
        settler.fill(orderId, abi.encode(order), hex"11");
    }

    function test_fill_reverts_when_the_native_recipient_rejects() public {
        FullSettlerV2EthRejecter rejecter = new FullSettlerV2EthRejecter();
        bytes32 rejecterBytes = address(rejecter).toBytes32();

        (IFullSettlerV2.OrderData memory order, bytes32 orderId) = _dest(settler.NATIVE_TOKEN(), 1 ether, rejecterBytes);
        vm.deal(solver, 1 ether);
        vm.expectRevert(IFullSettlerV2.FullSettler__TransferFailed.selector);
        vm.prank(solver);
        settler.fill{value: 1 ether}(orderId, abi.encode(order), _pay(payTo));

        order.nonce = 1;
        orderId = keccak256(abi.encode(order));
        vm.expectRevert(IFullSettlerV2.FullSettler__TransferFailed.selector);
        vm.prank(solver);
        settler.fill(orderId, abi.encode(order), _pay(payTo));

        order.nonce = 2;
        orderId = keccak256(abi.encode(order));
        router.setAmountInToReturn(SWAP_IN);
        vm.expectRevert(IFullSettlerV2.FullSettler__TransferFailed.selector);
        vm.prank(solver);
        settler.fill(orderId, abi.encode(order), _swapFiller(payTo, solver, _deadline()));
    }

    function test_refund_reverts_when_this_settler_recorded_the_fill() public {
        (IFullSettlerV2.OrderData memory order, bytes32 orderId) =
            _dest(address(outputToken), AMOUNT, recipient.toBytes32());
        _fill(order, orderId);
        // Open cannot deposit a same-chain order, so the filled status is set directly.
        vm.store(address(settler), keccak256(abi.encode(orderId, uint256(2))), bytes32(uint256(1)));
        vm.warp(order.fillDeadline);
        vm.expectRevert(IFullSettlerV2.FullSettler__FillAlreadyExecuted.selector);
        vm.prank(admin);
        settler.refund(order);
    }

    function test_same_chain_escrow_is_collected_and_refunded_off_the_bridge() public {
        FullSettlerV2SameChainHarness harness = new FullSettlerV2SameChainHarness(
            address(usdc), 8453, address(usdc), address(weth), admin, root, SUBTENSOR, address(stargate), DST_EID
        );
        vm.prank(admin);
        harness.setProtocolFeeBps(100);

        IFullSettlerV2.InputOrderData memory input = _input();
        input.destinationChainId = block.chainid;
        vm.prank(user);
        usdc.approve(address(harness), AMOUNT);
        vm.prank(user);
        uint256 fee = harness.collect(input);
        uint256 net = AMOUNT - fee;
        assertEq(fee, (AMOUNT * 100) / 10_000);
        assertEq(harness.balanceSameChain(address(usdc)), net);
        assertEq(harness.pendingSameChainFees(address(usdc)), fee);
        assertEq(harness.balanceSameChainFees(address(usdc)), 0);
        assertEq(harness.balanceEscrowed(), 0);

        IFullSettlerV2.OrderData memory order = _stored(0, user, net);
        order.originChainId = block.chainid;
        order.destinationChainId = block.chainid;
        bytes32 orderId = keccak256(abi.encode(order));
        harness.markDeposited(orderId, fee);

        vm.warp(order.fillDeadline);
        uint256 userBefore = usdc.balanceOf(user);
        vm.prank(admin);
        harness.refund(order);
        assertEq(harness.balanceSameChain(address(usdc)), 0);
        assertEq(harness.pendingSameChainFees(address(usdc)), 0);
        assertEq(harness.balanceSameChainFees(address(usdc)), 0);
        assertEq(usdc.balanceOf(user), userBefore + AMOUNT);
    }

    function test_fill_swaps_and_refunds_unused_input() public {
        router.setAmountInToReturn(SWAP_IN / 2);
        (IFullSettlerV2.OrderData memory order, bytes32 orderId) =
            _dest(address(outputToken), AMOUNT, recipient.toBytes32());
        address refundAddress = makeAddr("swapRefund");
        uint256 refundBefore = inputToken.balanceOf(refundAddress);
        vm.prank(solver);
        settler.fill(orderId, abi.encode(order), _swapFiller(payTo, refundAddress, _deadline()));
        assertEq(outputToken.balanceOf(recipient), AMOUNT);
        assertEq(inputToken.balanceOf(refundAddress), refundBefore + SWAP_IN / 2);

        (order, orderId) = _dest(settler.NATIVE_TOKEN(), 1 ether, recipient.toBytes32());
        uint256 nativeBefore = recipient.balance;
        vm.prank(solver);
        settler.fill(orderId, abi.encode(order), _swapFiller(payTo, refundAddress, _deadline()));
        assertEq(recipient.balance, nativeBefore + 1 ether);
    }

    function test_fill_swap_reverts_for_bad_swap_data() public {
        (IFullSettlerV2.OrderData memory order, bytes32 orderId) =
            _dest(address(outputToken), AMOUNT, recipient.toBytes32());
        bytes memory valued = abi.encode(IFullSettlerV2.FillData({payTo: payTo, swapData: hex"01"}));
        vm.deal(solver, 1);
        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        settler.fill{value: 1}(orderId, abi.encode(order), valued);

        IFullSettlerV2.SwapData memory swap = _swap(makeAddr("swapRefund"), _deadline());
        swap.inputToken = address(0);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidSwapData.selector);
        _fillSwap(order, orderId, swap);

        swap = _swap(makeAddr("swapRefund"), _deadline());
        swap.inputAmount = 0;
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidSwapData.selector);
        _fillSwap(order, orderId, swap);

        vm.expectRevert(IFullSettlerV2.FullSettler__TimestampPassed.selector);
        _fillSwap(order, orderId, _swap(makeAddr("swapRefund"), 0));

        vm.prank(admin);
        settler.setRouter(address(0));
        vm.expectRevert(IFullSettlerV2.FullSettler__SwapRouterNotSet.selector);
        _fillSwap(order, orderId, _swap(makeAddr("swapRefund"), _deadline()));

        vm.prank(admin);
        settler.setRouter(address(router));
        router.setAmountInToReturn(SWAP_IN);
        router.setAmountOutDelivered(AMOUNT - 1);
        vm.expectRevert(
            abi.encodeWithSelector(IFullSettlerV2.FullSettler__InvalidSwapWethOutput.selector, AMOUNT - 1, AMOUNT)
        );
        _fillSwap(order, orderId, _swap(makeAddr("swapRefund"), _deadline()));
    }

    function test_refund_pays_refundTo_user_or_reverts() public {
        address refundTo = makeAddr("refundTo");
        IFullSettlerV2.InputOrderData memory input = _input();
        input.refundTo = refundTo;
        _open(input);
        IFullSettlerV2.OrderData memory order = _stored(1, refundTo, AMOUNT);

        vm.expectRevert(IFullSettlerV2.FullSettler__DeadlineNotPassed.selector);
        vm.prank(admin);
        settler.refund(order);

        vm.expectRevert();
        vm.prank(user);
        settler.refund(order);

        vm.warp(block.timestamp + 2 hours);
        vm.prank(admin);
        settler.refund(order);
        assertEq(usdc.balanceOf(refundTo), AMOUNT);

        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidOrderStatus.selector);
        vm.prank(admin);
        settler.refund(order);

        IFullSettlerV2.OrderData memory missing = _stored(0, user, AMOUNT);
        missing.fillDeadline = uint32(block.timestamp);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidOrderStatus.selector);
        vm.prank(admin);
        settler.refund(missing);
    }

    function test_refund_blacklisted_refundTo_pays_the_user() public {
        address refundTo = makeAddr("refundTo");
        vm.prank(admin);
        settler.setProtocolFeeBps(100);
        IFullSettlerV2.InputOrderData memory input = _input();
        input.refundTo = refundTo;
        _open(input);
        IFullSettlerV2.OrderData memory order = _stored(1, refundTo, AMOUNT - (AMOUNT * 100) / 10_000);

        usdc.setBlacklisted(refundTo, true);
        vm.warp(order.fillDeadline);
        uint256 userBefore = usdc.balanceOf(user);
        vm.prank(admin);
        settler.refund(order);
        assertEq(usdc.balanceOf(user), userBefore + AMOUNT);
        assertEq(settler.balanceInFees(), 0);
    }

    function test_refund_ignores_a_blacklist_probe_that_is_not_a_bool() public {
        address refundTo = makeAddr("refundTo");
        IFullSettlerV2.InputOrderData memory input = _input();
        input.refundTo = refundTo;
        _open(input);
        IFullSettlerV2.OrderData memory order = _stored(1, refundTo, AMOUNT);
        vm.warp(order.fillDeadline);

        usdc.setBlacklistProbeKind(1);
        vm.prank(admin);
        settler.refund(order);
        assertEq(usdc.balanceOf(refundTo), AMOUNT);

        input = _input();
        input.refundTo = refundTo;
        _open(input);
        order = _stored(2, refundTo, AMOUNT);
        usdc.setBlacklistProbeKind(2);
        vm.warp(order.fillDeadline);
        vm.prank(admin);
        settler.refund(order);

        input = _input();
        input.refundTo = refundTo;
        _open(input);
        order = _stored(3, refundTo, AMOUNT);
        usdc.setBlacklistProbeKind(3);
        vm.warp(order.fillDeadline);
        vm.prank(admin);
        settler.refund(order);
        assertEq(usdc.balanceOf(refundTo), AMOUNT * 3);
    }

    function test_sendFunds_bridges_escrow_and_refunds_surplus_native() public {
        _open(_crossInput());
        vm.deal(admin, 1 ether);
        uint256 before = admin.balance;
        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: 2}(7, AMOUNT, 0);
        assertEq(settler.balanceEscrowed(), 0);
        assertEq(usdc.balanceOf(address(stargate)), AMOUNT);
        assertEq(usdc.allowance(address(settler), address(stargate)), 0);
        assertEq(admin.balance, before - 1);
        assertEq(stargate.getLastSendParam().amountLD, AMOUNT);
        assertEq(stargate.getLastSendParam().to, root.toBytes32());
    }

    function test_sendFunds_reverts_for_amount_balance_fee_and_role() public {
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        vm.prank(admin);
        settler.sendFundsToSettlementChain(1, 0, 0);

        vm.expectRevert(IFullSettlerV2.FullSettler__InsufficientEscrowedBalance.selector);
        vm.prank(admin);
        settler.sendFundsToSettlementChain(1, 1, 0);

        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        vm.prank(admin);
        settler.sendFundsToSettlementChain(1, 0, 1);

        vm.expectRevert();
        vm.prank(user);
        settler.sendFundsToSettlementChain(1, 1, 0);

        _open(_crossInput());
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InsufficientNativeFee.selector);
        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: 0}(1, AMOUNT, 0);

        FullSettlerV2FeeRejecter rejecter = new FullSettlerV2FeeRejecter();
        bytes32 bridger = settler.BRIDGER_ROLE();
        vm.prank(admin);
        settler.grantRole(bridger, address(rejecter));
        vm.deal(address(rejecter), 2);
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__RefundFailed.selector);
        rejecter.send{value: 2}(settler, AMOUNT);
    }

    function _input() internal view returns (IFullSettlerV2.InputOrderData memory input) {
        input = IFullSettlerV2.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            poolFee: 0,
            inputAmountToSwapFrom: 0,
            swapDeadline: 0,
            inputToken: address(usdc),
            inputAmount: AMOUNT,
            outputToken: address(outputToken),
            outputAmount: AMOUNT,
            destinationChainId: block.chainid + 1,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: user,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
    }

    function _crossInput() internal view returns (IFullSettlerV2.InputOrderData memory input) {
        input = _input();
        input.destinationChainId = otherChain;
    }

    function _deadline() internal view returns (uint32) {
        return uint32(block.timestamp + 1 hours);
    }

    function _envelope(
        IFullSettlerV2.InputOrderData memory input
    ) internal view returns (OnchainCrossChainOrder memory) {
        return _envelopeAt(input, _deadline());
    }

    function _envelopeAt(
        IFullSettlerV2.InputOrderData memory input,
        uint32 deadline
    ) internal view returns (OnchainCrossChainOrder memory) {
        return OnchainCrossChainOrder({fillDeadline: deadline, orderDataType: orderType, orderData: abi.encode(input)});
    }

    function _open(
        IFullSettlerV2.InputOrderData memory input
    ) internal {
        _openAt(input, _deadline());
    }

    function _openAt(
        IFullSettlerV2.InputOrderData memory input,
        uint32 deadline
    ) internal {
        OnchainCrossChainOrder memory order = _envelopeAt(input, deadline);
        vm.prank(user);
        settler.open(order);
    }

    function _stored(
        uint256 nonce,
        address refundTo,
        uint256 inputAmount
    ) internal view returns (IFullSettlerV2.OrderData memory) {
        return IFullSettlerV2.OrderData({
            user: user,
            fillDeadline: _deadline(),
            inputToken: address(usdc),
            inputAmount: inputAmount,
            outputToken: address(outputToken),
            outputAmount: AMOUNT,
            originChainId: block.chainid,
            destinationChainId: block.chainid + 1,
            recipient: recipient.toBytes32(),
            destinationSettler: bytes32(uint256(1)),
            subtensorData: "",
            nonce: nonce,
            refundTo: refundTo,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
    }

    function _dest(
        address output,
        uint256 amount,
        bytes32 recipient_
    ) internal view returns (IFullSettlerV2.OrderData memory order, bytes32 orderId) {
        order = IFullSettlerV2.OrderData({
            user: user,
            fillDeadline: _deadline(),
            inputToken: address(usdc),
            inputAmount: AMOUNT,
            outputToken: output,
            outputAmount: amount,
            originChainId: block.chainid,
            destinationChainId: block.chainid,
            recipient: recipient_,
            destinationSettler: address(settler).toBytes32(),
            subtensorData: "",
            nonce: 0,
            refundTo: user,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
        orderId = keccak256(abi.encode(order));
    }

    function _pay(
        address payTo_
    ) internal pure returns (bytes memory) {
        return abi.encode(IFullSettlerV2.FillData({payTo: payTo_, swapData: ""}));
    }

    function _dirtyPayTo(
        bytes32 word
    ) internal pure returns (bytes memory filler) {
        filler = _pay(address(0));
        assembly {
            mstore(add(filler, 0x40), word)
        }
    }

    function _swap(
        address refundAddress,
        uint32 swapDeadline
    ) internal view returns (IFullSettlerV2.SwapData memory) {
        return IFullSettlerV2.SwapData({
            poolFee: 500,
            inputToken: address(inputToken),
            inputAmount: SWAP_IN,
            swapDeadline: swapDeadline,
            refundAddress: refundAddress
        });
    }

    function _swapFiller(
        address payTo_,
        address refundAddress,
        uint32 swapDeadline
    ) internal view returns (bytes memory) {
        return
            abi.encode(
                IFullSettlerV2.FillData({payTo: payTo_, swapData: abi.encode(_swap(refundAddress, swapDeadline))})
            );
    }

    function _fill(
        IFullSettlerV2.OrderData memory order,
        bytes32 orderId
    ) internal {
        vm.prank(solver);
        settler.fill(orderId, abi.encode(order), _pay(payTo));
    }

    function _fillSwap(
        IFullSettlerV2.OrderData memory order,
        bytes32 orderId,
        IFullSettlerV2.SwapData memory swap
    ) internal {
        vm.prank(solver);
        settler.fill(
            orderId, abi.encode(order), abi.encode(IFullSettlerV2.FillData({payTo: payTo, swapData: abi.encode(swap)}))
        );
    }
}

contract TaoFullSettlerV2PathsTest is Test {
    using AddressToBytes32 for address;

    uint256 internal constant AMOUNT = 1000e6;
    uint256 internal constant SWAP_IN = 2000e6;
    uint256 internal constant STAKE_WEI = 2e9;
    uint256 internal constant WST_WEI = 5e9;
    uint32 internal constant DST_EID = 30_110;

    TaoFullSettlerV2 internal tao;
    MockUSDC internal usdc;
    ERC20Mock internal outputToken;
    ERC20Mock internal inputToken;
    MockWETH internal weth;
    MockRouter internal router;
    MockWstVault internal wstTao;
    MockWstVault internal wstAlpha;
    MockWstRegistry internal wstRegistry;
    address internal admin = makeAddr("admin");
    address internal user = makeAddr("user");
    address internal solver = makeAddr("solver");
    address internal recipient = makeAddr("recipient");
    address internal payTo = makeAddr("payTo");
    bytes32 internal hotkey = bytes32(uint256(0x1111));
    bytes32 internal coldkey = bytes32(uint256(0x2222));
    bytes32 internal orderType;

    function setUp() public {
        usdc = new MockUSDC();
        outputToken = new ERC20Mock();
        inputToken = new ERC20Mock();
        weth = new MockWETH();
        router = new MockRouter();
        StargatePoolMock stargate = new StargatePoolMock(address(usdc), true);

        vm.etch(ISTAKING_ADDRESS, address(new MockStakingPrecompile()).code);
        vm.etch(ISUBTENSOR_BALANCE_TRANSFER_ADDRESS, address(new MockBalanceTransferPrecompile()).code);
        vm.deal(ISTAKING_ADDRESS, 100 ether);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setStakeCreditBps(10_000);

        wstTao = new MockWstVault();
        wstAlpha = new MockWstVault();
        wstAlpha.setAlpha(1);
        wstRegistry = new MockWstRegistry();
        wstRegistry.setVault(1, address(wstAlpha));
        wstTao.setTaoOut(1 ether);
        wstAlpha.setTaoOut(1 ether);
        vm.deal(address(wstTao), 10 ether);
        vm.deal(address(wstAlpha), 10 ether);
        NeuronEtch.etch();

        TaoGammaMintHelper gammaHelper = new TaoGammaMintHelper(admin);
        tao = new TaoFullSettlerV2(
            address(usdc),
            8453,
            address(usdc),
            address(weth),
            admin,
            makeAddr("root"),
            964,
            address(stargate),
            DST_EID,
            TaoFullSettlerV2.TaoDeps({
                wstTao: address(wstTao), wstAlphaRegistry: address(wstRegistry), gammaHelper: address(gammaHelper)
            })
        );
        orderType = tao.ONCHAIN_ORDER_DATA_TYPEHASH();
        vm.startPrank(admin);
        gammaHelper.setSettler(address(tao));
        tao.setDestinationSettler(block.chainid, address(tao).toBytes32());
        tao.setDestinationSettler(block.chainid + 1, bytes32(uint256(1)));
        tao.setRouter(address(router));
        tao.grantRole(tao.SOLVER_ROLE(), solver);
        vm.stopPrank();

        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(tao)),
            abi.encode(coldkey)
        );

        usdc.mint(user, AMOUNT * 10);
        usdc.mint(address(router), AMOUNT * 10);
        outputToken.mint(solver, AMOUNT * 10);
        outputToken.mint(address(router), AMOUNT * 10);
        inputToken.mint(solver, SWAP_IN * 10);
        weth.mint(address(router), 100 ether);
        vm.deal(address(weth), 100 ether);

        vm.prank(user);
        usdc.approve(address(tao), type(uint256).max);
        vm.prank(solver);
        outputToken.approve(address(tao), type(uint256).max);
        vm.prank(solver);
        inputToken.approve(address(tao), type(uint256).max);
    }

    function test_receive_reverts_from_a_stranger() public {
        vm.deal(user, 1);
        vm.prank(user);
        (bool ok,) = address(tao).call{value: 1}("");
        assertFalse(ok);
    }

    function test_constructor_reverts_for_zero_vault_config() public {
        address gammaHelper = address(new TaoGammaMintHelper(admin));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new TaoFullSettlerV2(
            address(usdc),
            8453,
            address(usdc),
            address(weth),
            admin,
            makeAddr("root"),
            964,
            address(weth),
            DST_EID,
            TaoFullSettlerV2.TaoDeps({
                wstTao: address(0), wstAlphaRegistry: address(wstRegistry), gammaHelper: gammaHelper
            })
        );
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new TaoFullSettlerV2(
            address(usdc),
            8453,
            address(usdc),
            address(weth),
            admin,
            makeAddr("root"),
            964,
            address(weth),
            DST_EID,
            TaoFullSettlerV2.TaoDeps({wstTao: address(wstTao), wstAlphaRegistry: address(0), gammaHelper: gammaHelper})
        );
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new TaoFullSettlerV2(
            address(usdc),
            8453,
            address(usdc),
            address(weth),
            admin,
            makeAddr("root"),
            964,
            address(weth),
            DST_EID,
            TaoFullSettlerV2.TaoDeps({
                wstTao: address(wstTao), wstAlphaRegistry: address(wstRegistry), gammaHelper: address(0)
            })
        );
    }

    function test_open_wstTao_redeems_to_usdc_and_fill_skips_the_vault() public {
        _openWst(wstTao, block.chainid + 1);
        assertEq(wstTao.calls(), 1);
        assertEq(wstTao.lastUnits(), WST_WEI / 1e9);
        assertEq(wstTao.lastMinStake(), 0);
        assertEq(wstTao.lastMinTao(), 0);
        assertEq(weth.balanceOf(address(router)), 100 ether + 1 ether);
        assertEq(wstTao.balanceOf(address(router)), 0);
        assertEq(tao.balanceEscrowed(), AMOUNT);

        IFullSettlerV2.OrderData memory order = _output(address(outputToken), AMOUNT, "");
        vm.prank(solver);
        tao.fill(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));
        assertEq(wstTao.calls(), 1);
    }

    function test_open_wstAlpha_redeems_to_tao_then_usdc() public {
        _openWst(wstAlpha, block.chainid + 1);
        assertEq(wstAlpha.calls(), 1);
        assertEq(wstAlpha.lastUnits(), WST_WEI / 1e9);
        assertEq(wstAlpha.lastMinTao(), 0);
        assertEq(wstTao.calls(), 0);
        assertEq(weth.balanceOf(address(router)), 100 ether + 1 ether);
        assertEq(wstAlpha.balanceOf(address(router)), 0);
        assertEq(tao.balanceEscrowed(), AMOUNT);
    }

    function test_open_same_chain_wst_reverts_and_escrow_of_the_vault_reverts() public {
        _fund(wstTao);
        vm.expectRevert(abi.encodeWithSelector(IFullSettlerV2.FullSettler__WrongChain.selector, block.chainid));
        _open(_wstInput(wstTao, block.chainid));
        assertEq(wstTao.calls(), 0);

        IFullSettlerV2.InputOrderData memory escrow = _input("");
        escrow.inputToken = address(wstTao);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidInputToken.selector);
        _open(escrow);
        assertEq(wstTao.calls(), 0);
    }

    function test_open_reverts_when_the_vault_reverts_or_is_recovering() public {
        uint256 destination = block.chainid + 1;
        vm.prank(admin);
        tao.setDestinationSettler(destination, bytes32(uint256(1)));

        wstTao.setRevertOnRedeem(true);
        _fund(wstTao);
        vm.expectRevert(bytes("redeem"));
        _open(_wstInput(wstTao, destination));
        assertEq(wstTao.calls(), 0);
        assertEq(tao.balanceEscrowed(), 0);

        wstAlpha.setRecovery(true);
        _fund(wstAlpha);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _open(_wstInput(wstAlpha, destination));
        assertEq(wstAlpha.calls(), 0);
    }

    function test_open_wst_rejects_a_partial_unit_zero_and_attached_value() public {
        uint256 destination = block.chainid + 1;
        vm.prank(admin);
        tao.setDestinationSettler(destination, bytes32(uint256(1)));
        router.setAmountOutToReturn(AMOUNT);
        wstTao.mint(user, WST_WEI + 1);
        vm.prank(user);
        wstTao.approve(address(tao), WST_WEI + 1);

        IFullSettlerV2.InputOrderData memory input = _wstInput(wstTao, destination);
        input.inputAmountToSwapFrom = WST_WEI + 1;
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        _open(input);
        assertEq(wstTao.calls(), 0);
        assertEq(tao.balanceEscrowed(), 0);

        input.inputAmountToSwapFrom = 0;
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        _open(input);
        assertEq(wstTao.calls(), 0);
        assertEq(tao.balanceEscrowed(), 0);

        input.inputAmountToSwapFrom = WST_WEI;
        vm.deal(user, 1);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        vm.prank(user);
        tao.open{value: 1}(_envelope(input));
        assertEq(wstTao.calls(), 0);
        assertEq(tao.balanceEscrowed(), 0);
    }

    function test_open_wst_with_subtensor_data_still_redeems() public {
        uint256 destination = block.chainid + 1;
        vm.prank(admin);
        tao.setDestinationSettler(destination, bytes32(uint256(1)));
        router.setAmountOutToReturn(AMOUNT);

        IFullSettlerV2.InputOrderData memory input = _wstInput(wstTao, destination);
        input.subtensorData = abi.encode(_subtensor(TaoFullSettlerV2.SubtensorOperation.TransferTao, 0, coldkey));
        _fund(wstTao);
        _open(input);
        assertEq(wstTao.calls(), 1);
        assertEq(wstTao.balanceOf(address(router)), 0);
        assertEq(tao.balanceEscrowed(), AMOUNT);

        input = _wstInput(wstAlpha, destination);
        input.subtensorData = abi.encode(_subtensor(TaoFullSettlerV2.SubtensorOperation.AlphaStake, 1 ether, coldkey));
        _fund(wstAlpha);
        _open(input);
        assertEq(wstAlpha.calls(), 1);
        assertEq(wstAlpha.balanceOf(address(router)), 0);
    }

    function test_open_plain_token_still_swaps() public {
        router.setAmountOutToReturn(AMOUNT);
        inputToken.mint(user, SWAP_IN);
        vm.prank(user);
        inputToken.approve(address(tao), SWAP_IN);
        uint256 destination = block.chainid + 1;
        vm.prank(admin);
        tao.setDestinationSettler(destination, bytes32(uint256(1)));

        IFullSettlerV2.InputOrderData memory input = _input("");
        input.inputTokenToSwapFrom = address(inputToken);
        input.inputAmountToSwapFrom = SWAP_IN;
        input.swapDeadline = uint32(block.timestamp + 1 hours);
        input.poolFee = 500;
        input.destinationChainId = destination;
        _open(input);
        assertEq(tao.balanceEscrowed(), AMOUNT);
        assertEq(wstTao.calls(), 0);
        assertEq(wstAlpha.calls(), 0);
    }

    function test_fill_wst_oft_sends_to_the_beneficiary_and_returns_dust() public {
        _assertOftSend(wstTao);
        _assertOftSend(wstAlpha);
    }

    function test_fill_oft_reverts_for_a_rejected_send_then_can_be_filled() public {
        uint32 eid = 30_101;
        uint256 amount = 2e12 + 500;
        wstTao.setNativeFee(1000);
        wstTao.setPeer(eid, bytes32(uint256(1)));
        wstTao.setRevertOnSend(true);
        wstTao.mint(solver, amount);
        vm.prank(solver);
        wstTao.approve(address(tao), amount);
        IFullSettlerV2.OrderData memory order = _oftOrder(address(wstTao), amount, eid);
        vm.deal(solver, 1000);
        vm.expectRevert(bytes("send"));
        vm.prank(solver);
        tao.fill{value: 1000}(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));
        assertEq(wstTao.sendCalls(), 0);

        wstTao.setRevertOnSend(false);
        vm.prank(solver);
        tao.fill{value: 1000}(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));
        assertEq(wstTao.sendCalls(), 1);
    }

    function test_fill_oft_reverts_for_a_non_vault_or_a_missing_peer() public {
        uint32 eid = 30_101;
        IFullSettlerV2.OrderData memory order = _oftOrder(address(outputToken), AMOUNT, eid);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        vm.prank(solver);
        tao.fill(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));

        order = _oftOrder(address(wstTao), 2e12, eid);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        vm.prank(solver);
        tao.fill(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));
        assertEq(wstTao.sendCalls(), 0);
    }

    function test_fill_oft_reverts_for_swap_data_dust_only_a_short_fee_and_a_rejected_refund() public {
        uint32 eid = 30_101;
        wstTao.setPeer(eid, bytes32(uint256(1)));
        wstTao.setNativeFee(1000);

        IFullSettlerV2.OrderData memory order = _oftOrder(address(wstTao), 2e12, eid);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        vm.prank(solver);
        tao.fill(keccak256(abi.encode(order)), abi.encode(order), _swapPay());

        order = _oftOrder(address(wstTao), 500, eid);
        wstTao.mint(solver, 500);
        vm.prank(solver);
        wstTao.approve(address(tao), 500);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        vm.prank(solver);
        tao.fill(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));

        order = _oftOrder(address(wstTao), 2e12, eid);
        wstTao.mint(solver, 2e12);
        vm.prank(solver);
        wstTao.approve(address(tao), 2e12);
        vm.deal(solver, 999);
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InsufficientNativeFee.selector);
        vm.prank(solver);
        tao.fill{value: 999}(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));

        FullSettlerV2EthRejecter rejecter = new FullSettlerV2EthRejecter();
        bytes32 solverRole = tao.SOLVER_ROLE();
        vm.prank(admin);
        tao.grantRole(solverRole, address(rejecter));
        wstTao.mint(address(rejecter), 2e12 + 1);
        vm.prank(address(rejecter));
        wstTao.approve(address(tao), 2e12 + 1);
        order = _oftOrder(address(wstTao), 2e12 + 1, eid);
        vm.deal(address(rejecter), 1007);
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__RefundFailed.selector);
        vm.prank(address(rejecter));
        tao.fill{value: 1007}(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));
    }

    function test_open_none_operation_reverts_and_transfer_tao_pulls_usdc() public {
        IFullSettlerV2.InputOrderData memory input = _input("");
        input.subtensorData = abi.encode(_subtensor(TaoFullSettlerV2.SubtensorOperation.None, 0, bytes32(0)));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        _open(input);

        input.subtensorData = abi.encode(_subtensor(TaoFullSettlerV2.SubtensorOperation.TransferTao, 0, coldkey));
        _open(input);
        assertEq(tao.balanceEscrowed(), AMOUNT);
    }

    function test_open_alpha_unstakes_and_swaps_and_reverts_with_value() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(1 ether);
        router.setAmountOutToReturn(AMOUNT);
        IFullSettlerV2.InputOrderData memory input = _input("");
        input.subtensorData = abi.encode(_subtensor(TaoFullSettlerV2.SubtensorOperation.AlphaStake, 1 ether, coldkey));
        input.inputAmountToSwapFrom = 1 ether;
        input.swapDeadline = uint32(block.timestamp + 1 hours);
        input.poolFee = 500;
        _open(input);
        assertEq(tao.balanceEscrowed(), AMOUNT);

        vm.deal(user, 1);
        vm.prank(user);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        tao.open{value: 1}(_envelope(input));
    }

    function test_fill_alpha_stake_reverts_for_a_zero_coldkey() public {
        IFullSettlerV2.OrderData memory order = _output(
            tao.NATIVE_TOKEN(),
            STAKE_WEI,
            abi.encode(_subtensor(TaoFullSettlerV2.SubtensorOperation.AlphaStake, 1, bytes32(0)))
        );
        vm.deal(solver, STAKE_WEI);
        vm.expectCall(ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.addStake.selector), 0);
        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidRecipient.selector);
        tao.fill{value: STAKE_WEI}(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));
    }

    function test_fill_alpha_native_and_swap_and_transfer_tao() public {
        IFullSettlerV2.OrderData memory order = _output(tao.NATIVE_TOKEN(), STAKE_WEI, _stake(1));
        vm.deal(solver, STAKE_WEI);
        vm.prank(solver);
        tao.fill{value: STAKE_WEI}(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));
        assertEq(MockStakingPrecompile(payable(ISTAKING_ADDRESS)).addStakeCalls(), 1);

        order = _output(tao.NATIVE_TOKEN(), STAKE_WEI, _stake(1));
        order.nonce = 1;
        vm.deal(solver, 1);
        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        tao.fill{value: 1}(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));

        order = _output(tao.NATIVE_TOKEN(), STAKE_WEI, _stake(1));
        order.nonce = 5;
        vm.deal(solver, 1);
        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        tao.fill{value: 1}(
            keccak256(abi.encode(order)),
            abi.encode(order),
            abi.encode(IFullSettlerV2.FillData({payTo: payTo, swapData: hex"01"}))
        );

        router.setAmountInToReturn(SWAP_IN);
        order = _output(tao.NATIVE_TOKEN(), STAKE_WEI, _stake(1));
        order.nonce = 2;
        vm.prank(solver);
        tao.fill(keccak256(abi.encode(order)), abi.encode(order), _swapPay());
        assertEq(MockStakingPrecompile(payable(ISTAKING_ADDRESS)).addStakeCalls(), 2);

        order = _output(
            tao.NATIVE_TOKEN(),
            1 ether,
            abi.encode(_subtensor(TaoFullSettlerV2.SubtensorOperation.TransferTao, 0, coldkey))
        );
        vm.deal(solver, 1 ether);
        vm.prank(solver);
        tao.fill{value: 1 ether}(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));
        assertEq(MockBalanceTransferPrecompile(payable(ISUBTENSOR_BALANCE_TRANSFER_ADDRESS)).lastValue(), 1 ether);
        assertEq(MockBalanceTransferPrecompile(payable(ISUBTENSOR_BALANCE_TRANSFER_ADDRESS)).lastDestination(), coldkey);

        order = _output(
            address(outputToken),
            AMOUNT,
            abi.encode(_subtensor(TaoFullSettlerV2.SubtensorOperation.TransferTao, 0, coldkey))
        );
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        vm.prank(solver);
        tao.fill(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));

        order = _output(
            tao.NATIVE_TOKEN(),
            1 ether,
            abi.encode(_subtensor(TaoFullSettlerV2.SubtensorOperation.TransferTao, 0, bytes32(0)))
        );
        vm.deal(solver, 1 ether);
        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidRecipient.selector);
        tao.fill{value: 1 ether}(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));

        order = _output(
            address(outputToken),
            AMOUNT,
            abi.encode(_subtensor(TaoFullSettlerV2.SubtensorOperation.None, 0, bytes32(0)))
        );
        vm.prank(solver);
        tao.fill(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));
        assertEq(outputToken.balanceOf(recipient), AMOUNT);
    }

    function test_openFor_pulls_wst_from_the_user() public {
        uint256 key = 0xA11CE;
        address signer = vm.addr(key);
        address relayer = makeAddr("relayer");
        router.setAmountOutToReturn(AMOUNT);
        wstTao.mint(signer, WST_WEI);
        vm.prank(signer);
        wstTao.approve(address(tao), WST_WEI);

        IFullSettlerV2.InputOrderData memory input = _wstInput(wstTao, block.chainid + 1);
        input.user = signer;
        input.refundTo = signer;
        GaslessCrossChainOrder memory order = _gasless(signer, 0, abi.encode(input));

        vm.prank(relayer);
        tao.openFor(order, _sign(order, key), "");
        assertEq(wstTao.balanceOf(signer), 0);
        assertEq(wstTao.balanceOf(relayer), 0);
        assertEq(wstTao.calls(), 1);
    }

    function test_openFor_reverts_for_an_alpha_stake_input() public {
        uint256 key = 0xA11CE;
        address signer = vm.addr(key);
        usdc.mint(signer, AMOUNT);
        vm.prank(signer);
        usdc.approve(address(tao), AMOUNT);

        IFullSettlerV2.InputOrderData memory input = _input("");
        input.user = signer;
        input.refundTo = signer;
        input.subtensorData = abi.encode(uint256(1), bytes32(0), bytes32(0), uint256(0));
        GaslessCrossChainOrder memory order = _gasless(signer, 0, abi.encode(input));

        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        vm.prank(makeAddr("relayer"));
        tao.openFor(order, _sign(order, key), "");
        assertEq(tao.userNonce(signer), 0);
    }

    function _gasless(
        address signer,
        uint256 nonce,
        bytes memory orderData
    ) internal view returns (GaslessCrossChainOrder memory) {
        return GaslessCrossChainOrder({
            originSettler: address(tao),
            user: signer,
            nonce: nonce,
            originChainId: block.chainid,
            openDeadline: uint32(block.timestamp + 1 hours),
            fillDeadline: uint32(block.timestamp + 1 hours),
            orderDataType: orderType,
            orderData: orderData
        });
    }

    function _sign(
        GaslessCrossChainOrder memory order,
        uint256 key
    ) internal view returns (bytes memory) {
        bytes32 structHash = keccak256(
            abi.encode(
                keccak256(
                    "GaslessCrossChainOrder(address originSettler,address user,uint256 nonce,uint256 originChainId,uint32 openDeadline,uint32 fillDeadline,bytes32 orderDataType,bytes orderData)"
                ),
                order.originSettler,
                order.user,
                order.nonce,
                order.originChainId,
                order.openDeadline,
                order.fillDeadline,
                order.orderDataType,
                keccak256(order.orderData)
            )
        );
        bytes32 domain = keccak256(
            abi.encode(
                keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)"),
                keccak256("FullSettlerV2"),
                keccak256("1"),
                block.chainid,
                address(tao)
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, MessageHashUtils.toTypedDataHash(domain, structHash));
        return abi.encodePacked(r, s, v);
    }

    function _openWst(
        MockWstVault vault,
        uint256 destination
    ) internal {
        router.setAmountOutToReturn(AMOUNT);
        vm.prank(admin);
        tao.setDestinationSettler(destination, bytes32(uint256(1)));
        _fund(vault);
        _open(_wstInput(vault, destination));
    }

    function _fund(
        MockWstVault vault
    ) internal {
        vault.mint(user, WST_WEI);
        vm.prank(user);
        vault.approve(address(tao), WST_WEI);
    }

    function _wstInput(
        MockWstVault vault,
        uint256 destination
    ) internal view returns (IFullSettlerV2.InputOrderData memory input) {
        input = _input("");
        input.inputTokenToSwapFrom = address(vault);
        input.inputAmountToSwapFrom = WST_WEI;
        input.swapDeadline = uint32(block.timestamp + 1 hours);
        input.poolFee = 500;
        input.destinationChainId = destination;
    }

    function _oftOrder(
        address vault,
        uint256 amount,
        uint32 eid
    ) internal returns (IFullSettlerV2.OrderData memory order) {
        order = _output(vault, amount, "");
        order.deliveryBeneficiary = bytes32(uint256(uint160(makeAddr("beneficiary"))));
        order.deliveryEid = eid;
        order.originChainId = block.chainid + 1;
    }

    function _assertOftSend(
        MockWstVault vault
    ) internal {
        uint32 eid = 30_101;
        uint256 amount = 2e12 + 500;
        vault.setPeer(eid, bytes32(uint256(1)));
        vault.setNativeFee(1000);
        vault.mint(solver, amount);
        vault.mint(address(tao), 1);
        vm.prank(solver);
        vault.approve(address(tao), amount);
        IFullSettlerV2.OrderData memory order = _oftOrder(address(vault), amount, eid);

        vm.deal(solver, 1007);
        vm.prank(solver);
        tao.fill{value: 1007}(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));

        assertEq(vault.sendCalls(), 1);
        assertEq(vault.lastDstEid(), eid);
        assertEq(vault.lastTo(), order.deliveryBeneficiary);
        assertEq(vault.lastAmountLD(), amount);
        assertEq(vault.lastMinAmountLD(), 2e12);
        assertEq(vault.lastRefund(), solver);
        assertEq(vault.balanceOf(recipient), 0);
        assertEq(vault.balanceOf(address(tao)), 1);
        assertEq(vault.balanceOf(solver), 500);
        assertEq(solver.balance, 7);
    }

    function _subtensor(
        TaoFullSettlerV2.SubtensorOperation operation,
        uint256 amount,
        bytes32 coldkey_
    ) internal view returns (TaoFullSettlerV2.SubtensorData memory) {
        return TaoFullSettlerV2.SubtensorData({
            operationType: operation, netuid: 1, delegatorHotkey: hotkey, recipientColdkey: coldkey_, amount: amount
        });
    }

    function _stake(
        uint256 minAlpha
    ) internal view returns (bytes memory) {
        return abi.encode(_subtensor(TaoFullSettlerV2.SubtensorOperation.AlphaStake, minAlpha, coldkey));
    }

    function _input(
        bytes memory subtensorData
    ) internal view returns (IFullSettlerV2.InputOrderData memory input) {
        input = IFullSettlerV2.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            poolFee: 0,
            inputAmountToSwapFrom: 0,
            swapDeadline: 0,
            inputToken: address(usdc),
            inputAmount: AMOUNT,
            outputToken: address(outputToken),
            outputAmount: AMOUNT,
            destinationChainId: block.chainid + 1,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: subtensorData,
            refundTo: user,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
    }

    function _envelope(
        IFullSettlerV2.InputOrderData memory input
    ) internal view returns (OnchainCrossChainOrder memory) {
        return OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 hours), orderDataType: orderType, orderData: abi.encode(input)
        });
    }

    function _open(
        IFullSettlerV2.InputOrderData memory input
    ) internal {
        OnchainCrossChainOrder memory order = _envelope(input);
        vm.prank(user);
        tao.open(order);
    }

    function _output(
        address output,
        uint256 amount,
        bytes memory subtensorData
    ) internal view returns (IFullSettlerV2.OrderData memory) {
        return IFullSettlerV2.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 hours),
            inputToken: address(usdc),
            inputAmount: AMOUNT,
            outputToken: output,
            outputAmount: amount,
            originChainId: block.chainid,
            destinationChainId: block.chainid,
            recipient: recipient.toBytes32(),
            destinationSettler: address(tao).toBytes32(),
            subtensorData: subtensorData,
            nonce: 0,
            refundTo: user,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
    }

    function _pay(
        address payTo_
    ) internal pure returns (bytes memory) {
        return abi.encode(IFullSettlerV2.FillData({payTo: payTo_, swapData: ""}));
    }

    function _swapPay() internal view returns (bytes memory) {
        return abi.encode(
            IFullSettlerV2.FillData({
                payTo: payTo,
                swapData: abi.encode(
                    IFullSettlerV2.SwapData({
                        poolFee: 500,
                        inputToken: address(inputToken),
                        inputAmount: SWAP_IN,
                        swapDeadline: uint32(block.timestamp + 1 hours),
                        refundAddress: solver
                    })
                )
            })
        );
    }
}

contract FullSettlerV2EthRejecter {}

contract FullSettlerV2SameChainHarness is FullSettlerV2 {
    constructor(
        address usdcAddress,
        uint256 settlementChainId,
        address settlementChainUsdcAddress,
        address wethAddress,
        address defaultAdmin,
        address rootSettlerAddress,
        uint256 subtensorChainId,
        address stargateAdapter,
        uint32 dstEid
    )
        FullSettlerV2(
            usdcAddress,
            settlementChainId,
            settlementChainUsdcAddress,
            wethAddress,
            defaultAdmin,
            rootSettlerAddress,
            subtensorChainId,
            stargateAdapter,
            dstEid
        )
    {}

    function collect(
        InputOrderData memory orderData
    ) external returns (uint256) {
        return _collectInputTokens(orderData);
    }

    function markDeposited(
        bytes32 orderId,
        uint256 fee
    ) external {
        orderStatus[orderId] = OrderStatus.Deposited;
        orderFee[orderId] = fee;
    }
}

contract FullSettlerV2FeeRejecter {
    function send(
        FullSettlerV2 settler,
        uint256 amount
    ) external payable {
        settler.sendFundsToSettlementChain{value: msg.value}(1, amount, 0);
    }

    receive() external payable {
        revert("refund rejected");
    }
}

contract MockWstRegistry {
    mapping(uint256 netuid => address vault) public vaults;

    function setVault(
        uint256 netuid,
        address vault
    ) external {
        vaults[netuid] = vault;
    }

    function vaultFor(
        uint256 netuid
    ) external view returns (address) {
        return vaults[netuid];
    }
}

contract MockWstVault is ERC20Mock {
    uint256 public calls;
    uint256 public lastUnits;
    uint256 public lastMinStake;
    uint256 public lastMinTao;
    uint256 public taoOut;
    uint256 public netuid;
    bool public recovery;
    bool public revertOnRedeem;
    bool public revertOnSend;
    bool public isAlpha;
    uint256 public nativeFee;
    uint256 public sendCalls;
    uint32 public lastDstEid;
    bytes32 public lastTo;
    uint256 public lastAmountLD;
    uint256 public lastMinAmountLD;
    address public lastRefund;
    mapping(uint32 eid => bytes32 peer) public peers;

    function setPeer(
        uint32 eid,
        bytes32 peer
    ) external {
        peers[eid] = peer;
    }

    function setNativeFee(
        uint256 fee
    ) external {
        nativeFee = fee;
    }

    function setRevertOnSend(
        bool shouldRevert
    ) external {
        revertOnSend = shouldRevert;
    }

    function sharedDecimals() external pure returns (uint8) {
        return 6;
    }

    function quoteSend(
        SendParam calldata,
        bool
    ) external view returns (MessagingFee memory) {
        return MessagingFee({nativeFee: nativeFee, lzTokenFee: 0});
    }

    function send(
        SendParam calldata sendParam,
        MessagingFee calldata,
        address refundAddress
    ) external payable returns (MessagingReceipt memory, OFTReceipt memory) {
        require(!revertOnSend, "send");
        sendCalls++;
        lastDstEid = sendParam.dstEid;
        lastTo = sendParam.to;
        lastAmountLD = sendParam.amountLD;
        lastMinAmountLD = sendParam.minAmountLD;
        lastRefund = refundAddress;
        _burn(msg.sender, (sendParam.amountLD / 1e12) * 1e12);
        return (
            MessagingReceipt({guid: bytes32(0), nonce: 0, fee: MessagingFee({nativeFee: msg.value, lzTokenFee: 0})}),
            OFTReceipt({amountSentLD: 0, amountReceivedLD: 0})
        );
    }

    function setTaoOut(
        uint256 amount
    ) external {
        taoOut = amount;
    }

    function setAlpha(
        uint256 netuid_
    ) external {
        isAlpha = true;
        netuid = netuid_;
    }

    function setRecovery(
        bool recovering
    ) external {
        recovery = recovering;
    }

    function setRevertOnRedeem(
        bool shouldRevert
    ) external {
        revertOnRedeem = shouldRevert;
    }

    function i_netuid() external view returns (uint256) {
        return netuid;
    }

    function taoRecoveryMode() external view returns (bool) {
        return recovery;
    }

    function redeem(
        uint256 units,
        address receiver,
        uint256 minStake,
        uint256 minTao
    ) external returns (uint256, uint256) {
        require(!revertOnRedeem, "redeem");
        _note(units, minStake, minTao);
        _pay(receiver);
        return (taoOut, 0);
    }

    function redeemToTao(
        uint256 units,
        address receiver,
        uint256 minTao
    ) external returns (uint256, uint256) {
        require(isAlpha, "not alpha");
        require(!revertOnRedeem, "redeem");
        _note(units, 0, minTao);
        _pay(receiver);
        return (taoOut, 0);
    }

    function _note(
        uint256 units,
        uint256 minStake,
        uint256 minTao
    ) private {
        calls++;
        lastUnits = units;
        lastMinStake = minStake;
        lastMinTao = minTao;
        _burn(msg.sender, units * 1e9);
    }

    function _pay(
        address receiver
    ) private {
        (bool ok,) = receiver.call{value: taoOut}("");
        require(ok);
    }

    receive() external payable {}
}
