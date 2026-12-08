// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";

import {OftFullSettlerV2} from "../../src/contracts/bridge-specific-settlers/OftFullSettlerV2.sol";
import {OnchainCrossChainOrder, ResolvedCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {IFullSettlerV2} from "../../src/interfaces/IFullSettlerV2.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {MockNetuidRegistry} from "../mocks/MockNetuidRegistry.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";
import {StargatePoolMock} from "../mocks/StargatePoolMock.sol";
import {MockWETH} from "../utils/MockWETH.sol";

contract OftFullSettlerV2Test is Test {
    using AddressToBytes32 for address;

    uint256 internal constant AMOUNT = 1000e6;
    uint32 internal constant DST_EID = 30_110;

    OftFullSettlerV2 internal oft;
    MockUSDC internal usdc;
    ERC20Mock internal alpha;
    MockWETH internal weth;
    MockNetuidRegistry internal registry;
    address internal wstTao;

    address internal admin = makeAddr("admin");
    address internal user = makeAddr("user");
    address internal solver = makeAddr("solver");
    address internal recipient = makeAddr("recipient");
    address internal payTo = makeAddr("payTo");

    function setUp() public {
        usdc = new MockUSDC();
        alpha = new ERC20Mock();
        weth = new MockWETH();
        registry = new MockNetuidRegistry();
        wstTao = address(new ERC20Mock());
        registry.set(address(alpha), 3);

        oft = _deploy(wstTao, address(registry));
        vm.startPrank(admin);
        oft.setDestinationSettler(block.chainid, address(oft).toBytes32());
        oft.setDestinationSettler(block.chainid + 1, bytes32(uint256(1)));
        oft.grantRole(oft.SOLVER_ROLE(), solver);
        vm.stopPrank();

        usdc.mint(user, AMOUNT * 4);
        alpha.mint(user, AMOUNT);
        alpha.mint(solver, AMOUNT);
        ERC20Mock(wstTao).mint(solver, AMOUNT);
        vm.prank(user);
        usdc.approve(address(oft), type(uint256).max);
        vm.prank(user);
        alpha.approve(address(oft), type(uint256).max);
        vm.prank(solver);
        alpha.approve(address(oft), type(uint256).max);
        vm.prank(solver);
        ERC20Mock(wstTao).approve(address(oft), type(uint256).max);
    }

    function test_fast_buy_pays_payTo_and_stays_out_of_the_bridge() public {
        OnchainCrossChainOrder memory envelope = _envelope(address(usdc), address(alpha), block.chainid);
        vm.prank(user);
        oft.open(envelope);

        assertEq(oft.balanceEscrowed(), 0);
        assertEq(oft.balanceSameChain(address(usdc)), AMOUNT);

        IFullSettlerV2.OrderData memory order = _stored(address(usdc), address(alpha), AMOUNT);
        bytes32 orderId = keccak256(abi.encode(order));
        vm.prank(solver);
        oft.fill(orderId, abi.encode(order), _pay(payTo));

        assertEq(usdc.balanceOf(payTo), AMOUNT);
        assertEq(alpha.balanceOf(recipient), AMOUNT);
        assertEq(oft.balanceSameChain(address(usdc)), 0);
        assertEq(oft.balanceEscrowed(), 0);
        assertEq(usdc.balanceOf(address(oft)), 0);

        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettler__FillAlreadyExecuted.selector);
        oft.fill(orderId, abi.encode(order), _pay(payTo));

        vm.warp(order.fillDeadline);
        vm.prank(admin);
        vm.expectRevert(IFullSettlerV2.FullSettler__FillAlreadyExecuted.selector);
        oft.refund(order);
    }

    function test_sell_pays_payTo_in_the_oft_and_keeps_the_fee() public {
        vm.prank(admin);
        oft.setProtocolFeeBps(100);
        uint256 fee = (AMOUNT * 100) / 10_000;
        uint256 net = AMOUNT - fee;

        OnchainCrossChainOrder memory envelope = _envelope(address(alpha), address(usdc), block.chainid);
        vm.prank(user);
        oft.open(envelope);
        assertEq(oft.balanceSameChain(address(alpha)), net);
        assertEq(oft.pendingSameChainFees(address(alpha)), fee);
        assertEq(oft.balanceSameChainFees(address(alpha)), 0);
        assertEq(oft.balanceEscrowed(), 0);

        usdc.mint(solver, AMOUNT);
        vm.prank(solver);
        usdc.approve(address(oft), AMOUNT);

        IFullSettlerV2.OrderData memory order = _stored(address(alpha), address(usdc), net);
        vm.prank(solver);
        oft.fill(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));

        assertEq(alpha.balanceOf(payTo), net);
        assertEq(alpha.balanceOf(address(oft)), fee);
        assertEq(usdc.balanceOf(recipient), AMOUNT);
        assertEq(oft.balanceSameChain(address(alpha)), 0);
        assertEq(oft.pendingSameChainFees(address(alpha)), 0);
        assertEq(oft.balanceSameChainFees(address(alpha)), fee);
    }

    function test_admin_withdraws_same_chain_fees() public {
        vm.prank(admin);
        oft.setProtocolFeeBps(100);
        uint256 fee = (AMOUNT * 100) / 10_000;
        address treasury = makeAddr("treasury");

        OnchainCrossChainOrder memory sell = _envelope(address(alpha), address(usdc), block.chainid);
        vm.prank(user);
        oft.open(sell);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        vm.prank(admin);
        oft.withdrawSameChainFees(address(alpha), treasury, 0);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        vm.prank(admin);
        oft.withdrawSameChainFees(address(alpha), treasury, fee + 1);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidRefundTo.selector);
        vm.prank(admin);
        oft.withdrawSameChainFees(address(alpha), address(0), fee);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidRefundTo.selector);
        vm.prank(admin);
        oft.withdrawSameChainFees(address(alpha), address(oft), fee);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, user, oft.DEFAULT_ADMIN_ROLE()
            )
        );
        vm.prank(user);
        oft.withdrawSameChainFees(address(alpha), treasury, fee);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        vm.prank(admin);
        oft.withdrawSameChainFees(address(alpha), treasury, fee);

        usdc.mint(solver, AMOUNT);
        vm.prank(solver);
        usdc.approve(address(oft), AMOUNT);
        IFullSettlerV2.OrderData memory sellOrder = _stored(address(alpha), address(usdc), AMOUNT - fee);
        vm.prank(solver);
        oft.fill(keccak256(abi.encode(sellOrder)), abi.encode(sellOrder), _pay(payTo));
        vm.prank(admin);
        oft.withdrawSameChainFees(address(alpha), treasury, fee);
        assertEq(alpha.balanceOf(treasury), fee);
        assertEq(oft.balanceSameChainFees(address(alpha)), 0);
        assertEq(oft.pendingSameChainFees(address(alpha)), 0);

        OnchainCrossChainOrder memory buy = _envelope(address(usdc), address(alpha), block.chainid);
        vm.prank(user);
        oft.open(buy);
        IFullSettlerV2.OrderData memory buyOrder = _stored(address(usdc), address(alpha), AMOUNT - fee);
        vm.prank(solver);
        oft.fill(keccak256(abi.encode(buyOrder)), abi.encode(buyOrder), _pay(payTo));
        vm.prank(admin);
        oft.withdrawSameChainFees(address(usdc), treasury, fee);
        assertEq(usdc.balanceOf(treasury), fee);
        assertEq(oft.balanceSameChainFees(address(usdc)), 0);
        assertEq(oft.pendingSameChainFees(address(usdc)), 0);
    }

    function test_unfilled_fast_buy_refunds_usdc_escrow_and_fee() public {
        _refundUnfilled(address(usdc), address(alpha), usdc);
    }

    function test_unfilled_sell_refunds_the_oft_escrow_and_fee() public {
        _refundUnfilled(address(alpha), address(usdc), alpha);
    }

    function test_same_chain_resolve_names_the_escrow_token() public view {
        ResolvedCrossChainOrder memory sell = oft.resolve(_envelope(address(alpha), address(usdc), block.chainid));
        assertEq(sell.minReceived[0].token, address(alpha).toBytes32());
        assertEq(sell.minReceived[0].chainId, block.chainid);

        ResolvedCrossChainOrder memory buy = oft.resolve(_envelope(address(usdc), address(alpha), block.chainid));
        assertEq(buy.minReceived[0].token, address(usdc).toBytes32());
        assertEq(buy.minReceived[0].chainId, block.chainid);
    }

    function test_sell_can_pay_the_native_token() public {
        OnchainCrossChainOrder memory envelope = _envelope(address(alpha), oft.NATIVE_TOKEN(), block.chainid);
        vm.prank(user);
        oft.open(envelope);

        IFullSettlerV2.OrderData memory order = _stored(address(alpha), oft.NATIVE_TOKEN(), AMOUNT);
        vm.deal(solver, AMOUNT);
        vm.prank(solver);
        oft.fill{value: AMOUNT}(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));

        assertEq(alpha.balanceOf(payTo), AMOUNT);
        assertEq(recipient.balance, AMOUNT);
    }

    function test_same_chain_non_oft_and_unknown_output_revert() public {
        address unknown = makeAddr("unknown");
        OnchainCrossChainOrder memory unknownOut = _envelope(address(usdc), unknown, block.chainid);
        vm.expectRevert(abi.encodeWithSelector(IFullSettlerV2.FullSettler__WrongChain.selector, block.chainid));
        vm.prank(user);
        oft.open(unknownOut);

        OnchainCrossChainOrder memory both = _envelope(address(alpha), wstTao, block.chainid);
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidOutputToken.selector);
        vm.prank(user);
        oft.open(both);
    }

    function test_oft_input_to_another_chain_reverts() public {
        OnchainCrossChainOrder memory envelope = _envelope(address(alpha), address(usdc), block.chainid + 1);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidInputToken.selector);
        vm.prank(user);
        oft.open(envelope);
    }

    function test_wstTao_fast_buy_and_a_cross_chain_usdc_open() public {
        OnchainCrossChainOrder memory buy = _envelope(address(usdc), wstTao, block.chainid);
        vm.prank(user);
        oft.open(buy);
        IFullSettlerV2.OrderData memory order = _stored(address(usdc), wstTao, AMOUNT);
        vm.prank(solver);
        oft.fill(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));
        assertEq(ERC20Mock(wstTao).balanceOf(recipient), AMOUNT);
        assertEq(usdc.balanceOf(payTo), AMOUNT);

        OnchainCrossChainOrder memory cross = _envelope(address(usdc), address(alpha), block.chainid + 1);
        vm.prank(user);
        oft.open(cross);
        assertEq(oft.balanceEscrowed(), AMOUNT);
        assertEq(oft.balanceSameChain(address(usdc)), 0);
    }

    function test_sell_rejects_a_swap_or_a_bad_output() public {
        IFullSettlerV2.InputOrderData memory swapped = _input(address(alpha), address(usdc), block.chainid);
        swapped.inputTokenToSwapFrom = address(usdc);
        swapped.inputAmountToSwapFrom = 1;
        OnchainCrossChainOrder memory swappedOrder = _wrap(swapped);
        OnchainCrossChainOrder memory other = _envelope(address(alpha), makeAddr("other"), block.chainid);
        OnchainCrossChainOrder memory nativeIn = _envelope(oft.NATIVE_TOKEN(), address(alpha), block.chainid);
        OnchainCrossChainOrder memory zeroIn = _envelope(address(0), address(alpha), block.chainid);

        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidInputToken.selector);
        vm.prank(user);
        oft.open(swappedOrder);
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidOutputToken.selector);
        vm.prank(user);
        oft.open(other);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidInputToken.selector);
        vm.prank(user);
        oft.open(nativeIn);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidInputToken.selector);
        vm.prank(user);
        oft.open(zeroIn);
    }

    function test_fill_without_an_open_does_not_pay() public {
        IFullSettlerV2.OrderData memory order = _stored(address(usdc), address(alpha), AMOUNT);
        order.nonce = 99;
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidOrderStatus.selector);
        vm.prank(solver);
        oft.fill(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));
    }

    function test_constructor_rejects_a_zero_address() public {
        address stargate = address(new StargatePoolMock(address(usdc), true));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new OftFullSettlerV2(
            address(usdc),
            8453,
            address(usdc),
            address(weth),
            admin,
            makeAddr("root"),
            964,
            stargate,
            DST_EID,
            address(0),
            address(registry)
        );
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidConfig.selector);
        new OftFullSettlerV2(
            address(usdc),
            8453,
            address(usdc),
            address(weth),
            admin,
            makeAddr("root"),
            964,
            stargate,
            DST_EID,
            wstTao,
            address(0)
        );
    }

    function _deploy(
        address tao,
        address registry_
    ) internal returns (OftFullSettlerV2 deployed) {
        deployed = new OftFullSettlerV2(
            address(usdc),
            8453,
            address(usdc),
            address(weth),
            admin,
            makeAddr("root"),
            964,
            address(new StargatePoolMock(address(usdc), true)),
            DST_EID,
            tao,
            registry_
        );
    }

    function _refundUnfilled(
        address inputToken,
        address outputToken,
        ERC20Mock token
    ) internal {
        vm.prank(admin);
        oft.setProtocolFeeBps(100);
        uint256 fee = (AMOUNT * 100) / 10_000;
        address refundTo = makeAddr("refundTo");

        IFullSettlerV2.InputOrderData memory input = _input(inputToken, outputToken, block.chainid);
        input.refundTo = refundTo;
        OnchainCrossChainOrder memory envelope = _wrap(input);
        vm.prank(user);
        oft.open(envelope);

        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        vm.prank(admin);
        oft.withdrawSameChainFees(inputToken, makeAddr("treasury"), fee);

        IFullSettlerV2.OrderData memory order = _stored(inputToken, outputToken, AMOUNT - fee);
        order.refundTo = refundTo;
        vm.warp(order.fillDeadline);
        vm.prank(admin);
        oft.refund(order);

        assertEq(token.balanceOf(refundTo), AMOUNT);
        assertEq(oft.balanceEscrowed(), 0);
        assertEq(oft.balanceSameChain(inputToken), 0);
        assertEq(oft.pendingSameChainFees(inputToken), 0);
        assertEq(oft.balanceSameChainFees(inputToken), 0);
    }

    function _envelope(
        address input,
        address output,
        uint256 destination
    ) internal view returns (OnchainCrossChainOrder memory) {
        return _wrap(_input(input, output, destination));
    }

    function _input(
        address input,
        address output,
        uint256 destination
    ) internal view returns (IFullSettlerV2.InputOrderData memory) {
        return IFullSettlerV2.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            poolFee: 0,
            inputAmountToSwapFrom: 0,
            swapDeadline: 0,
            inputToken: input,
            inputAmount: AMOUNT,
            outputToken: output,
            outputAmount: AMOUNT,
            destinationChainId: destination,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: user,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
    }

    function _wrap(
        IFullSettlerV2.InputOrderData memory input
    ) internal view returns (OnchainCrossChainOrder memory) {
        return OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 hours),
            orderDataType: oft.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(input)
        });
    }

    function _stored(
        address input,
        address output,
        uint256 net
    ) internal view returns (IFullSettlerV2.OrderData memory) {
        return IFullSettlerV2.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 hours),
            inputToken: input,
            inputAmount: net,
            outputToken: output,
            outputAmount: AMOUNT,
            originChainId: block.chainid,
            destinationChainId: block.chainid,
            recipient: recipient.toBytes32(),
            destinationSettler: address(oft).toBytes32(),
            subtensorData: "",
            nonce: oft.orderNonce(),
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
}
