// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test, Vm} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import {FullSettlerV2} from "../../src/contracts/FullSettlerV2.sol";
import {GaslessCrossChainOrder, OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {IFullSettlerV2} from "../../src/interfaces/IFullSettlerV2.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";
import {StargatePoolMock} from "../mocks/StargatePoolMock.sol";
import {MockRouter} from "../utils/MockRouter.sol";
import {MockWETH} from "../utils/MockWETH.sol";

contract FullSettlerV2OpenForTest is Test {
    using AddressToBytes32 for address;

    uint256 internal constant AMOUNT = 1000e6;
    uint256 internal constant KEY = 0xA11CE;
    bytes32 internal constant GASLESS_TYPEHASH = keccak256(
        "GaslessCrossChainOrder(address originSettler,address user,uint256 nonce,uint256 originChainId,uint32 openDeadline,uint32 fillDeadline,bytes32 orderDataType,bytes orderData)"
    );

    FullSettlerV2 internal settler;
    MockUSDC internal usdc;

    address internal admin = makeAddr("admin");
    address internal user;
    address internal relayer = makeAddr("relayer");
    address internal recipient = makeAddr("recipient");

    function setUp() public {
        user = vm.addr(KEY);
        usdc = new MockUSDC();
        MockWETH weth = new MockWETH();
        settler = new FullSettlerV2(
            address(usdc),
            8453,
            address(usdc),
            address(weth),
            admin,
            makeAddr("root"),
            964,
            address(new StargatePoolMock(address(usdc), true)),
            30_110
        );
        vm.prank(admin);
        settler.setDestinationSettler(block.chainid + 1, bytes32(uint256(1)));

        usdc.mint(user, AMOUNT * 3);
        vm.prank(user);
        usdc.approve(address(settler), type(uint256).max);
    }

    function test_openFor_reverts_on_a_zero_native_swap_amount() public {
        IFullSettlerV2.InputOrderData memory input = _input("");
        input.inputTokenToSwapFrom = settler.NATIVE_TOKEN();
        input.inputAmountToSwapFrom = 0;
        input.swapDeadline = uint32(block.timestamp + 1 hours);
        GaslessCrossChainOrder memory order = _gasless(0, abi.encode(input));

        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        vm.prank(relayer);
        settler.openFor(order, _sign(order), "");
        assertEq(settler.balanceEscrowed(), 0);
    }

    function test_resolveFor_matches_the_openFor_id_and_pulls_from_the_user() public {
        uint256 nonceBefore = settler.orderNonce();
        GaslessCrossChainOrder memory order = _gasless(0, "");
        bytes memory signature = _sign(order);

        assertEq(settler.resolveFor(order, "").openDeadline, order.openDeadline);
        bytes32 preview = settler.resolveFor(order, "").orderId;
        uint256 userBefore = usdc.balanceOf(user);

        vm.prank(relayer);
        settler.openFor(order, signature, "");

        assertEq(uint256(settler.orderStatus(preview)), uint256(IFullSettlerV2.OrderStatus.Deposited));
        assertEq(usdc.balanceOf(user), userBefore - AMOUNT);
        assertEq(usdc.balanceOf(relayer), 0);
        assertEq(settler.balanceEscrowed(), AMOUNT);
        assertEq(settler.userNonce(user), 1);
        assertEq(settler.orderNonce(), nonceBefore);

        OnchainCrossChainOrder memory opened = _onchain();
        vm.prank(user);
        settler.open(opened);
        assertEq(settler.orderNonce(), nonceBefore + 1);
        assertEq(settler.userNonce(user), 1);

        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidNonce.selector);
        vm.prank(relayer);
        settler.openFor(order, signature, "");
    }

    function test_resolveFor_nets_the_protocol_fee() public {
        vm.prank(admin);
        settler.setProtocolFeeBps(100);
        uint256 net = AMOUNT - (AMOUNT * 100) / 10_000;
        GaslessCrossChainOrder memory order = _gasless(0, "");
        bytes32 preview = settler.resolveFor(order, "").orderId;

        vm.prank(relayer);
        settler.openFor(order, _sign(order), "");

        assertEq(uint256(settler.orderStatus(preview)), uint256(IFullSettlerV2.OrderStatus.Deposited));
        assertEq(settler.balanceEscrowed(), net);
        assertEq(settler.balanceInFees(), AMOUNT - net);
    }

    function test_openFor_reverts_for_a_bad_signature_stale_deadline_filler_data_and_value() public {
        GaslessCrossChainOrder memory order = _gasless(0, "");
        bytes memory foreign = _sign(order, 0xB0B);

        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidSignature.selector);
        vm.prank(relayer);
        settler.openFor(order, foreign, "");

        bytes memory signature = _sign(order);
        vm.warp(order.openDeadline + 1);
        vm.expectRevert(IFullSettlerV2.FullSettler__TimestampPassed.selector);
        vm.prank(relayer);
        settler.openFor(order, signature, "");
        vm.warp(order.openDeadline);

        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        vm.prank(relayer);
        settler.openFor(order, signature, hex"01");

        vm.deal(relayer, 1 ether);
        vm.prank(relayer);
        (bool ok,) = address(settler).call{value: 1}(abi.encodeCall(settler.openFor, (order, signature, bytes(""))));
        assertFalse(ok);
    }

    function test_openFor_reverts_for_the_wrong_settler_chain_or_user() public {
        GaslessCrossChainOrder memory otherSettler = _gasless(0, "");
        otherSettler.originSettler = address(1);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        vm.prank(relayer);
        settler.openFor(otherSettler, _sign(otherSettler), "");

        GaslessCrossChainOrder memory otherChain = _gasless(0, "");
        otherChain.originChainId = 1;
        vm.expectRevert(abi.encodeWithSelector(IFullSettlerV2.FullSettler__WrongChain.selector, 1));
        vm.prank(relayer);
        settler.openFor(otherChain, _sign(otherChain), "");

        IFullSettlerV2.InputOrderData memory input = _input("");
        input.user = relayer;
        GaslessCrossChainOrder memory mismatched = _gasless(0, abi.encode(input));
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidOrderUser.selector);
        vm.prank(relayer);
        settler.openFor(mismatched, _sign(mismatched), "");
    }

    function test_openFor_allows_a_non_stake_payload() public {
        bytes memory data = abi.encode(uint256(2), bytes32(0), bytes32(0), uint256(0));
        GaslessCrossChainOrder memory order = _gasless(0, abi.encode(_input(data)));
        vm.prank(relayer);
        settler.openFor(order, _sign(order), "");
        assertEq(settler.userNonce(user), 1);
        assertEq(settler.balanceEscrowed(), AMOUNT);
    }

    function test_openFor_allows_an_alpha_stake_output() public {
        vm.prank(admin);
        settler.setDestinationSettler(964, bytes32(uint256(1)));
        bytes memory stake =
            abi.encode(uint256(1), uint256(1), bytes32(uint256(0x11)), bytes32(uint256(0x22)), uint256(0));
        IFullSettlerV2.InputOrderData memory input = _input(stake);
        input.destinationChainId = 964;
        input.outputToken = settler.NATIVE_TOKEN();
        GaslessCrossChainOrder memory order = _gasless(0, abi.encode(input));

        uint256 before = usdc.balanceOf(user);
        vm.prank(relayer);
        settler.openFor(order, _sign(order), "");
        assertEq(usdc.balanceOf(user), before - AMOUNT);
        assertEq(settler.userNonce(user), 1);
        assertEq(settler.balanceEscrowed(), AMOUNT);
    }

    function test_resolveFor_id_differs_when_the_swap_returns_more() public {
        ERC20Mock swapToken = new ERC20Mock();
        MockRouter router = new MockRouter();
        uint256 received = AMOUNT + 1e6;
        router.setAmountOutToReturn(received);
        usdc.mint(address(router), received);
        swapToken.mint(user, 1 ether);
        vm.prank(user);
        swapToken.approve(address(settler), type(uint256).max);
        vm.prank(admin);
        settler.setRouter(address(router));

        IFullSettlerV2.InputOrderData memory input = _input("");
        input.inputTokenToSwapFrom = address(swapToken);
        input.inputAmountToSwapFrom = 1 ether;
        input.swapDeadline = uint32(block.timestamp + 1 hours);
        input.poolFee = 500;
        GaslessCrossChainOrder memory order = _gasless(0, abi.encode(input));
        bytes32 preview = settler.resolveFor(order, "").orderId;

        vm.recordLogs();
        vm.prank(relayer);
        settler.openFor(order, _sign(order), "");

        bytes32 opened = _openedOrderId();
        assertTrue(opened != preview);
        assertEq(uint256(settler.orderStatus(opened)), uint256(IFullSettlerV2.OrderStatus.Deposited));
        assertEq(uint256(settler.orderStatus(preview)), uint256(IFullSettlerV2.OrderStatus.None));
    }

    function test_openFor_pulls_through_a_usdc_permit_without_an_approve() public {
        vm.prank(user);
        usdc.approve(address(settler), 0);
        uint256 deadline = block.timestamp + 1 hours;
        bytes32 permitHash = keccak256(
            abi.encode(
                keccak256("Permit(address owner,address spender,uint256 value,uint256 nonce,uint256 deadline)"),
                user,
                address(settler),
                AMOUNT,
                usdc.nonces(user),
                deadline
            )
        );
        (uint8 v, bytes32 r, bytes32 s) =
            vm.sign(KEY, MessageHashUtils.toTypedDataHash(usdc.DOMAIN_SEPARATOR(), permitHash));
        vm.prank(relayer);
        usdc.permit(user, address(settler), AMOUNT, deadline, v, r, s);

        GaslessCrossChainOrder memory order = _gasless(0, "");
        bytes32 preview = settler.resolveFor(order, "").orderId;
        uint256 before = usdc.balanceOf(user);
        vm.prank(relayer);
        settler.openFor(order, _sign(order), "");

        assertEq(usdc.balanceOf(user), before - AMOUNT);
        assertEq(uint256(settler.orderStatus(preview)), uint256(IFullSettlerV2.OrderStatus.Deposited));
    }

    function test_openFor_reverts_without_an_allowance() public {
        vm.prank(user);
        usdc.approve(address(settler), 0);
        GaslessCrossChainOrder memory order = _gasless(0, "");
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(settler), 0, AMOUNT)
        );
        vm.prank(relayer);
        settler.openFor(order, _sign(order), "");
        assertEq(settler.userNonce(user), 0);
    }

    function test_openFor_rejects_a_nonce_gap() public {
        GaslessCrossChainOrder memory order = _gasless(1, "");
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidNonce.selector);
        settler.resolveFor(order, "");
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidNonce.selector);
        vm.prank(relayer);
        settler.openFor(order, _sign(order), "");
        assertEq(settler.userNonce(user), 0);
    }

    function test_openFor_reverts_when_the_id_matches_an_open() public {
        usdc.mint(user, AMOUNT);
        IFullSettlerV2.InputOrderData memory input = _input("");
        uint32 deadline = uint32(block.timestamp + 1 hours);
        bytes32 orderType = settler.ONCHAIN_ORDER_DATA_TYPEHASH();
        vm.prank(user);
        settler.open(
            OnchainCrossChainOrder({fillDeadline: deadline, orderDataType: orderType, orderData: abi.encode(input)})
        );

        GaslessCrossChainOrder memory first = _gasless(0, abi.encode(input));
        first.fillDeadline = deadline;
        vm.prank(relayer);
        settler.openFor(first, _sign(first), "");

        GaslessCrossChainOrder memory second = _gasless(1, abi.encode(input));
        second.fillDeadline = deadline;
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidOrderId.selector);
        vm.prank(relayer);
        settler.openFor(second, _sign(second), "");
    }

    function test_open_reverts_when_the_id_matches_an_openFor() public {
        usdc.mint(user, AMOUNT);
        IFullSettlerV2.InputOrderData memory input = _input("");
        uint32 firstDeadline = uint32(block.timestamp + 30 minutes);
        uint32 sharedDeadline = uint32(block.timestamp + 1 hours);

        GaslessCrossChainOrder memory earlier = _gasless(0, abi.encode(input));
        earlier.fillDeadline = firstDeadline;
        vm.prank(relayer);
        settler.openFor(earlier, _sign(earlier), "");

        GaslessCrossChainOrder memory taken = _gasless(1, abi.encode(input));
        taken.fillDeadline = sharedDeadline;
        vm.prank(relayer);
        settler.openFor(taken, _sign(taken), "");

        bytes32 orderType = settler.ONCHAIN_ORDER_DATA_TYPEHASH();
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidOrderId.selector);
        vm.prank(user);
        settler.open(
            OnchainCrossChainOrder({
                fillDeadline: sharedDeadline, orderDataType: orderType, orderData: abi.encode(input)
            })
        );
    }

    function _openedOrderId() internal view returns (bytes32 opened) {
        bytes32 topic = keccak256(
            "Open(bytes32,(address,uint256,uint32,uint32,bytes32,(bytes32,uint256,bytes32,uint256)[],(bytes32,uint256,bytes32,uint256)[],(uint256,bytes32,bytes)[]))"
        );
        Vm.Log[] memory logs = vm.getRecordedLogs();
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics.length > 1 && logs[i].topics[0] == topic) return logs[i].topics[1];
        }
    }

    function _onchain() internal returns (OnchainCrossChainOrder memory) {
        return OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 hours),
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(_input(""))
        });
    }

    function _gasless(
        uint256 nonce,
        bytes memory orderData
    ) internal returns (GaslessCrossChainOrder memory) {
        return GaslessCrossChainOrder({
            originSettler: address(settler),
            user: user,
            nonce: nonce,
            originChainId: block.chainid,
            openDeadline: uint32(block.timestamp + 1 hours),
            fillDeadline: uint32(block.timestamp + 1 hours),
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: orderData.length == 0 ? abi.encode(_input("")) : orderData
        });
    }

    function _input(
        bytes memory subtensorData
    ) internal returns (IFullSettlerV2.InputOrderData memory) {
        return IFullSettlerV2.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            poolFee: 0,
            inputAmountToSwapFrom: 0,
            swapDeadline: 0,
            inputToken: address(usdc),
            inputAmount: AMOUNT,
            outputToken: makeAddr("output"),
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

    function _sign(
        GaslessCrossChainOrder memory order
    ) internal view returns (bytes memory) {
        return _sign(order, KEY);
    }

    function _sign(
        GaslessCrossChainOrder memory order,
        uint256 key
    ) internal view returns (bytes memory) {
        bytes32 structHash = keccak256(
            abi.encode(
                GASLESS_TYPEHASH,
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
                address(settler)
            )
        );
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(key, MessageHashUtils.toTypedDataHash(domain, structHash));
        return abi.encodePacked(r, s, v);
    }
}
