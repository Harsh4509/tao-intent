// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import {
    SettlementChainFullSettlerV2
} from "../../src/contracts/bridge-specific-settlers/SettlementChainFullSettlerV2.sol";
import {RootSettlerV2} from "../../src/contracts/RootSettlerV2.sol";
import {GaslessCrossChainOrder, OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {IFullSettlerV2} from "../../src/interfaces/IFullSettlerV2.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {MockNetuidRegistry} from "../mocks/MockNetuidRegistry.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";
import {StargatePoolMock} from "../mocks/StargatePoolMock.sol";
import {MockWETH} from "../utils/MockWETH.sol";

contract SettlementChainFullSettlerV2Test is Test {
    using AddressToBytes32 for address;

    uint256 internal constant AMOUNT = 1000e6;
    uint256 internal constant KEY = 0xA11CE;
    uint32 internal constant DST_EID = 30_110;
    bytes32 internal constant GASLESS_TYPEHASH = keccak256(
        "GaslessCrossChainOrder(address originSettler,address user,uint256 nonce,uint256 originChainId,uint32 openDeadline,uint32 fillDeadline,bytes32 orderDataType,bytes orderData)"
    );

    SettlementChainFullSettlerV2 internal settler;
    RootSettlerV2 internal root;
    MockUSDC internal usdc;
    StargatePoolMock internal stargate;
    MockNetuidRegistry internal registry;
    address internal wstTao;

    address internal admin = makeAddr("admin");
    address internal user;
    address internal relayer = makeAddr("relayer");
    address internal solver = makeAddr("solver");
    address internal recipient = makeAddr("recipient");
    address internal payTo = makeAddr("payTo");

    function setUp() public {
        user = vm.addr(KEY);
        usdc = new MockUSDC();
        stargate = new StargatePoolMock(address(usdc), true);
        registry = new MockNetuidRegistry();
        wstTao = address(new ERC20Mock());
        root = new RootSettlerV2(address(usdc), admin, makeAddr("lz"), makeAddr("oapp"));

        settler = new SettlementChainFullSettlerV2(
            address(usdc),
            block.chainid,
            address(usdc),
            address(new MockWETH()),
            admin,
            address(root),
            964,
            address(stargate),
            DST_EID,
            wstTao,
            address(registry)
        );

        vm.startPrank(admin);
        settler.setDestinationSettler(block.chainid, address(settler).toBytes32());
        settler.setDestinationSettler(block.chainid + 1, bytes32(uint256(1)));
        settler.grantRole(settler.SOLVER_ROLE(), solver);
        root.grantRole(root.FUNDS_RECEIVED_CALLER(), address(settler));
        vm.stopPrank();

        usdc.mint(user, AMOUNT * 4);
        vm.prank(user);
        usdc.approve(address(settler), type(uint256).max);
    }

    function test_deploys_without_wst_contracts_and_credits_the_root() public {
        SettlementChainFullSettlerV2 bare = new SettlementChainFullSettlerV2(
            address(usdc),
            block.chainid,
            address(usdc),
            address(new MockWETH()),
            admin,
            address(root),
            964,
            address(stargate),
            DST_EID,
            address(0),
            address(0)
        );
        assertEq(bare.i_wstTao(), address(0));
        assertEq(address(bare.i_wstAlphaRegistry()), address(0));

        vm.startPrank(admin);
        bare.setDestinationSettler(block.chainid + 1, bytes32(uint256(1)));
        root.grantRole(root.FUNDS_RECEIVED_CALLER(), address(bare));
        vm.stopPrank();
        vm.prank(user);
        usdc.approve(address(bare), type(uint256).max);

        OnchainCrossChainOrder memory opened = OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 hours),
            orderDataType: bare.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(_input(address(usdc), makeAddr("output"), block.chainid + 1))
        });
        vm.prank(user);
        bare.open(opened);

        vm.prank(admin);
        bare.sendFundsToSettlementChain(7, AMOUNT, 0);

        assertEq(usdc.balanceOf(address(root)), AMOUNT);
        assertEq(root.totalAvailablePayment(), AMOUNT);
        assertEq(stargate.sendCallCount(), 0);
    }

    function test_without_wst_contracts_a_same_chain_open_reverts() public {
        SettlementChainFullSettlerV2 bare = new SettlementChainFullSettlerV2(
            address(usdc),
            block.chainid,
            address(usdc),
            address(new MockWETH()),
            admin,
            address(root),
            964,
            address(stargate),
            DST_EID,
            address(0),
            address(0)
        );
        vm.prank(admin);
        bare.setDestinationSettler(block.chainid, address(bare).toBytes32());

        OnchainCrossChainOrder memory opened = OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 hours),
            orderDataType: bare.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(_input(address(usdc), makeAddr("output"), block.chainid))
        });
        vm.expectRevert(abi.encodeWithSelector(IFullSettlerV2.FullSettler__WrongChain.selector, block.chainid));
        vm.prank(user);
        bare.open(opened);
    }

    function test_cross_chain_usdc_credits_the_root_without_stargate() public {
        OnchainCrossChainOrder memory opened = _onchain(address(usdc), address(wstTao), block.chainid + 1);
        vm.prank(user);
        settler.open(opened);

        assertEq(settler.balanceEscrowed(), AMOUNT);
        assertEq(stargate.sendCallCount(), 0);

        vm.prank(admin);
        settler.sendFundsToSettlementChain(7, AMOUNT, 0);

        assertEq(settler.balanceEscrowed(), 0);
        assertEq(usdc.balanceOf(address(settler)), 0);
        assertEq(usdc.balanceOf(address(root)), AMOUNT);
        assertEq(root.totalAvailablePayment(), AMOUNT);
        assertEq(stargate.sendCallCount(), 0);
    }

    function test_cross_chain_usdc_credits_payment_and_fee_to_the_root() public {
        uint256 fee = (AMOUNT * 100) / 10_000;
        uint256 net = AMOUNT - fee;

        vm.prank(admin);
        settler.setProtocolFeeBps(100);

        OnchainCrossChainOrder memory opened = _onchain(address(usdc), address(wstTao), block.chainid + 1);
        vm.prank(user);
        settler.open(opened);

        assertEq(settler.balanceEscrowed(), net);
        assertEq(settler.balanceInFees(), fee);
        assertTrue(fee != 0);

        vm.prank(admin);
        settler.sendFundsToSettlementChain(7, net, fee);

        assertEq(settler.balanceEscrowed(), 0);
        assertEq(settler.balanceInFees(), 0);
        assertEq(usdc.balanceOf(address(settler)), 0);
        assertEq(usdc.balanceOf(address(root)), net + fee);
        assertEq(root.totalAvailablePayment(), net);
        assertEq(root.totalAvailableFees(), fee);
        assertEq(stargate.sendCallCount(), 0);

        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidAmount.selector);
        vm.prank(admin);
        settler.sendFundsToSettlementChain(8, 0, 1);
    }

    function test_send_reverts_when_value_is_attached() public {
        OnchainCrossChainOrder memory opened = _onchain(address(usdc), address(wstTao), block.chainid + 1);
        vm.prank(user);
        settler.open(opened);

        vm.deal(admin, 1 ether);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: 1}(7, AMOUNT, 0);
    }

    function test_same_chain_wst_fill_pays_payTo_and_does_not_credit_the_root() public {
        address oft = address(new ERC20Mock());
        registry.set(oft, 4);
        ERC20Mock(oft).mint(solver, AMOUNT);
        vm.prank(solver);
        ERC20Mock(oft).approve(address(settler), AMOUNT);

        OnchainCrossChainOrder memory opened = _onchain(address(usdc), oft, block.chainid);
        vm.prank(user);
        settler.open(opened);
        assertEq(settler.balanceSameChain(address(usdc)), AMOUNT);
        assertEq(settler.balanceEscrowed(), 0);

        IFullSettlerV2.OrderData memory order = _stored(address(usdc), oft);
        vm.prank(solver);
        settler.fill(keccak256(abi.encode(order)), abi.encode(order), _pay(payTo));

        assertEq(usdc.balanceOf(payTo), AMOUNT);
        assertEq(ERC20Mock(oft).balanceOf(recipient), AMOUNT);
        assertEq(root.totalAvailablePayment(), 0);
        assertEq(stargate.sendCallCount(), 0);
    }

    function test_openFor_pulls_usdc_from_the_user() public {
        GaslessCrossChainOrder memory order = _gasless();
        uint256 userBefore = usdc.balanceOf(user);

        vm.prank(relayer);
        settler.openFor(order, _sign(order), "");

        assertEq(usdc.balanceOf(user), userBefore - AMOUNT);
        assertEq(usdc.balanceOf(relayer), 0);
        assertEq(settler.balanceEscrowed(), AMOUNT);
        assertEq(settler.userNonce(user), 1);
    }

    function test_has_no_permit_function() public {
        (bool ok,) = address(settler)
            .call(abi.encodeWithSignature("permit(address,address,uint256,uint256,uint8,bytes32,bytes32)"));
        assertFalse(ok);
    }

    function _onchain(
        address input,
        address output,
        uint256 destination
    ) internal view returns (OnchainCrossChainOrder memory) {
        return OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 hours),
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(_input(input, output, destination))
        });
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

    function _stored(
        address input,
        address output
    ) internal view returns (IFullSettlerV2.OrderData memory) {
        return IFullSettlerV2.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 hours),
            inputToken: input,
            inputAmount: AMOUNT,
            outputToken: output,
            outputAmount: AMOUNT,
            originChainId: block.chainid,
            destinationChainId: block.chainid,
            recipient: recipient.toBytes32(),
            destinationSettler: address(settler).toBytes32(),
            subtensorData: "",
            nonce: settler.orderNonce(),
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

    function _gasless() internal view returns (GaslessCrossChainOrder memory) {
        return GaslessCrossChainOrder({
            originSettler: address(settler),
            user: user,
            nonce: 0,
            originChainId: block.chainid,
            openDeadline: uint32(block.timestamp + 1 hours),
            fillDeadline: uint32(block.timestamp + 1 hours),
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(_input(address(usdc), address(wstTao), block.chainid + 1))
        });
    }

    function _sign(
        GaslessCrossChainOrder memory order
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
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(KEY, MessageHashUtils.toTypedDataHash(domain, structHash));
        return abi.encodePacked(r, s, v);
    }
}
