// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {FullSettlerV2} from "../../src/contracts/FullSettlerV2.sol";
import {RootSettlerV2} from "../../src/contracts/RootSettlerV2.sol";
import {TaoFullSettlerV2} from "../../src/contracts/bridge-specific-settlers/TaoFullSettlerV2.sol";
import {TaoGammaMintHelper} from "../../src/contracts/TaoGammaMintHelper.sol";
import {OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {IFullSettlerV2} from "../../src/interfaces/IFullSettlerV2.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";
import {StargatePoolMock} from "../mocks/StargatePoolMock.sol";
import {MockWETH} from "../utils/MockWETH.sol";
import {NeuronEtch} from "../utils/NeuronEtch.sol";

contract FullSettlerV2Test is Test {
    using AddressToBytes32 for address;

    uint256 internal constant AMOUNT = 1000e6;
    uint32 internal constant DST_EID = 30_110;
    bytes32 internal constant BENEFICIARY = bytes32(uint256(0x1111));

    FullSettlerV2 internal settler;
    TaoFullSettlerV2 internal tao;
    MockUSDC internal usdc;
    ERC20Mock internal outputToken;
    MockWETH internal weth;

    address internal admin = makeAddr("admin");
    address internal user = makeAddr("user");
    address internal solver = makeAddr("solver");
    address internal recipient = makeAddr("recipient");
    address internal payTo = makeAddr("payTo");

    function setUp() public {
        usdc = new MockUSDC();
        outputToken = new ERC20Mock();
        weth = new MockWETH();
        StargatePoolMock stargate = new StargatePoolMock(address(usdc), true);

        settler = _deploy(address(stargate));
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
                wstTao: address(1), wstAlphaRegistry: address(2), gammaHelper: address(gammaHelper)
            })
        );

        vm.startPrank(admin);
        gammaHelper.setSettler(address(tao));
        settler.setDestinationSettler(block.chainid, address(settler).toBytes32());
        settler.setDestinationSettler(block.chainid + 1, bytes32(uint256(1)));
        settler.grantRole(settler.SOLVER_ROLE(), solver);
        tao.setDestinationSettler(block.chainid, address(tao).toBytes32());
        tao.setDestinationSettler(block.chainid + 1, bytes32(uint256(1)));
        tao.grantRole(tao.SOLVER_ROLE(), solver);
        vm.stopPrank();

        usdc.mint(user, AMOUNT * 4);
        outputToken.mint(solver, AMOUNT * 4);
        vm.prank(user);
        usdc.approve(address(settler), type(uint256).max);
        vm.prank(user);
        usdc.approve(address(tao), type(uint256).max);
        vm.prank(solver);
        outputToken.approve(address(settler), type(uint256).max);
        vm.prank(solver);
        outputToken.approve(address(tao), type(uint256).max);
    }

    function test_open_fill_keeps_escrow_and_records_payTo() public {
        _assertOpenFillKeepsEscrow(settler);
    }

    function test_tao_open_fill_keeps_escrow_and_records_payTo() public {
        _assertOpenFillKeepsEscrow(tao);
    }

    function test_refund_returns_usdc() public {
        _assertRefund(settler);
    }

    function test_open_same_chain_reverts() public {
        OnchainCrossChainOrder memory orderEnvelope = _envelope(bytes32(0), 0, block.chainid);
        vm.expectRevert(abi.encodeWithSelector(IFullSettlerV2.FullSettler__WrongChain.selector, block.chainid));
        vm.prank(user);
        settler.open(orderEnvelope);
    }

    function test_tao_open_same_chain_reverts() public {
        OnchainCrossChainOrder memory orderEnvelope = _envelope(bytes32(0), 0, block.chainid);
        vm.expectRevert(abi.encodeWithSelector(IFullSettlerV2.FullSettler__WrongChain.selector, block.chainid));
        vm.prank(user);
        tao.open(orderEnvelope);
    }

    function test_tao_refund_returns_usdc() public {
        _assertRefund(tao);
    }

    function test_sendFunds_reentrancy_cannot_spend_the_balance_twice() public {
        OnchainCrossChainOrder memory orderEnvelope = _envelope(bytes32(0), 0);
        vm.prank(user);
        settler.open(orderEnvelope);
        assertEq(settler.balanceEscrowed(), AMOUNT);

        ReenteringBridger bridger = new ReenteringBridger(settler, AMOUNT);
        bytes32 bridgerRole = settler.BRIDGER_ROLE();
        vm.prank(admin);
        settler.grantRole(bridgerRole, address(bridger));
        vm.deal(address(bridger), 0.02 ether);
        bridger.send{value: 0.02 ether}();

        assertTrue(bridger.attempted());
        assertFalse(bridger.secondSendSucceeded());
        assertEq(bridger.reason(), ReentrancyGuard.ReentrancyGuardReentrantCall.selector);
        assertEq(settler.balanceEscrowed(), 0);
        assertEq(usdc.balanceOf(address(settler)), 0);
    }

    function test_cross_chain_repayment_claims_payTo_and_same_chain_stays() public {
        uint256 destination = block.chainid + 1;
        uint256 fee = (AMOUNT * 100) / 10_000;
        uint256 net = AMOUNT - fee;

        vm.startPrank(admin);
        settler.setDestinationSettler(destination, bytes32(uint256(1)));
        settler.setProtocolFeeBps(100);
        vm.stopPrank();

        OnchainCrossChainOrder memory crossOrder = _envelope(bytes32(0), 0, destination);
        vm.prank(user);
        settler.open(crossOrder);
        assertEq(settler.balanceEscrowed(), net);
        assertEq(settler.balanceInFees(), fee);

        RootSettlerV2 rootSettler =
            new RootSettlerV2(address(usdc), admin, makeAddr("lzEndpoint"), makeAddr("trustedOApp"));
        usdc.mint(admin, rootSettler.bondAmount());
        usdc.mint(address(rootSettler), net + fee);
        vm.startPrank(admin);
        usdc.approve(address(rootSettler), type(uint256).max);
        rootSettler.grantRole(rootSettler.FUNDS_RECEIVED_CALLER(), admin);
        vm.stopPrank();

        vm.deal(admin, 1 ether);
        vm.prank(admin);
        settler.sendFundsToSettlementChain{value: 0.01 ether}(1, net, fee);
        assertEq(settler.balanceEscrowed(), 0);
        assertEq(settler.balanceInFees(), 0);

        vm.prank(admin);
        rootSettler.fundsReceived(block.chainid, 1, block.timestamp, net, fee);
        assertEq(rootSettler.totalAvailablePayment(), net);
        assertEq(rootSettler.totalAvailableFees(), fee);

        bytes32 leaf = keccak256(abi.encode(payTo.toBytes32(), address(usdc).toBytes32(), net));
        uint256[] memory blocks_ = new uint256[](rootSettler.getSupportedChains().length);
        vm.prank(admin);
        rootSettler.proposeRootBundle(blocks_, blocks_, leaf, bytes32(0));
        vm.warp(block.timestamp + rootSettler.liveness() + 1);
        rootSettler.claim(net, rootSettler.bundleId(), payTo, new bytes32[](0));
        assertEq(usdc.balanceOf(payTo), net);
        assertEq(rootSettler.totalAvailablePayment(), 0);
        assertEq(rootSettler.totalAvailableFees(), fee);

        OnchainCrossChainOrder memory sameEnvelope = _envelope(bytes32(0), 0, block.chainid);
        vm.expectRevert(abi.encodeWithSelector(IFullSettlerV2.FullSettler__WrongChain.selector, block.chainid));
        vm.prank(user);
        settler.open(sameEnvelope);
        assertEq(settler.balanceSameChain(address(usdc)), 0);
        assertEq(settler.balanceEscrowed(), 0);

        OnchainCrossChainOrder memory unfilled = _envelope(bytes32(0), 0, destination);
        vm.prank(user);
        settler.open(unfilled);
        IFullSettlerV2.OrderData memory crossStored = _canonical(settler, settler.orderNonce(), bytes32(0), 0);
        crossStored.inputAmount = net;
        crossStored.destinationChainId = destination;
        crossStored.destinationSettler = bytes32(uint256(1));
        vm.warp(block.timestamp + 1 hours);
        uint256 userBefore = usdc.balanceOf(user);
        vm.prank(admin);
        settler.refund(crossStored);
        assertEq(usdc.balanceOf(user), userBefore + AMOUNT);
        assertEq(settler.balanceEscrowed(), 0);
        assertEq(settler.balanceInFees(), 0);
        assertEq(settler.balanceSameChain(address(usdc)), 0);
    }

    function test_mismatched_delivery_reverts_at_open_and_fill() public {
        OnchainCrossChainOrder memory mismatched = _envelope(BENEFICIARY, 0);
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidDelivery.selector);
        settler.resolve(mismatched);

        IFullSettlerV2.OrderData memory order = _canonical(settler, 1, BENEFICIARY, 0);
        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidDelivery.selector);
        settler.fill(keccak256(abi.encode(order)), abi.encode(order), _filler(payTo));
    }

    function test_delivery_opens_only_for_subtensor_and_the_plain_settler_rejects_the_fill() public {
        OnchainCrossChainOrder memory otherChain = _envelope(BENEFICIARY, DST_EID);
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidDelivery.selector);
        vm.prank(user);
        settler.open(otherChain);

        OnchainCrossChainOrder memory staked = _envelope(BENEFICIARY, DST_EID, 964);
        IFullSettlerV2.InputOrderData memory input = abi.decode(staked.orderData, (IFullSettlerV2.InputOrderData));
        input.subtensorData = abi.encode(uint256(1));
        staked.orderData = abi.encode(input);
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidDelivery.selector);
        vm.prank(user);
        settler.open(staked);

        vm.prank(admin);
        settler.setDestinationSettler(964, bytes32(uint256(1)));
        OnchainCrossChainOrder memory delivered = _envelope(BENEFICIARY, DST_EID, 964);
        vm.prank(user);
        settler.open(delivered);
        assertEq(settler.balanceEscrowed(), AMOUNT);

        IFullSettlerV2.OrderData memory order = _canonical(settler, 1, BENEFICIARY, DST_EID);
        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettler__InvalidCall.selector);
        settler.fill(keccak256(abi.encode(order)), abi.encode(order), _filler(payTo));
    }

    function test_orderId_covers_delivery_fields() public view {
        bytes32 first = keccak256(abi.encode(_canonical(settler, 1, BENEFICIARY, DST_EID)));
        bytes32 otherBeneficiary = keccak256(abi.encode(_canonical(settler, 1, bytes32(uint256(0x2222)), DST_EID)));
        bytes32 otherEid = keccak256(abi.encode(_canonical(settler, 1, BENEFICIARY, DST_EID + 1)));
        assertTrue(first != otherBeneficiary);
        assertTrue(first != otherEid);
    }

    function test_payTo_zero_or_settler_reverts() public {
        vm.startPrank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidPayTo.selector);
        settler.fill(bytes32(0), "", _filler(address(0)));
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidPayTo.selector);
        settler.fill(bytes32(0), "", _filler(address(settler)));
        vm.stopPrank();
    }

    function test_fill_non_canonical_payTo_reverts() public {
        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettlerV2__InvalidPayTo.selector);
        settler.fill(bytes32(0), "", _dirtyPayTo(bytes32(type(uint256).max)));
    }

    function _assertOpenFillKeepsEscrow(
        FullSettlerV2 target
    ) internal {
        uint256 escrowBefore = usdc.balanceOf(address(target));
        OnchainCrossChainOrder memory orderEnvelope = _envelope(bytes32(0), 0);
        vm.prank(user);
        target.open(orderEnvelope);
        assertEq(target.balanceEscrowed(), AMOUNT);
        assertEq(target.balanceSameChain(address(usdc)), 0);

        IFullSettlerV2.OrderData memory order = _canonical(target, 0, bytes32(0), 0);
        bytes32 orderId = keccak256(abi.encode(order));
        assertEq(usdc.balanceOf(address(target)), escrowBefore + AMOUNT);

        vm.expectEmit(true, true, false, true, address(target));
        emit IFullSettlerV2.IntentFilled(solver, payTo, order);
        vm.prank(solver);
        target.fill(orderId, abi.encode(order), _filler(payTo));

        assertEq(outputToken.balanceOf(recipient), AMOUNT);
        assertEq(usdc.balanceOf(payTo), 0);
        assertEq(target.balanceSameChain(address(usdc)), 0);
        assertEq(target.balanceEscrowed(), AMOUNT);
        assertEq(usdc.balanceOf(address(target)), escrowBefore + AMOUNT);
    }

    function _assertRefund(
        FullSettlerV2 target
    ) internal {
        uint256 balanceBefore = usdc.balanceOf(user);
        OnchainCrossChainOrder memory orderEnvelope = _envelope(bytes32(0), 0);
        vm.prank(user);
        target.open(orderEnvelope);
        IFullSettlerV2.OrderData memory order = _canonical(target, target.orderNonce(), bytes32(0), 0);
        order.destinationChainId = block.chainid + 1;
        order.destinationSettler = bytes32(uint256(1));

        vm.warp(block.timestamp + 2 hours);
        vm.prank(admin);
        target.refund(order);

        assertEq(usdc.balanceOf(user), balanceBefore);
        assertEq(target.balanceSameChain(address(usdc)), 0);
        assertEq(target.balanceEscrowed(), 0);
        assertEq(uint8(target.orderStatus(keccak256(abi.encode(order)))), uint8(IFullSettlerV2.OrderStatus.Refunded));
    }

    function _filler(
        address payTo_
    ) internal pure returns (bytes memory) {
        return abi.encode(IFullSettlerV2.FillData({payTo: payTo_, swapData: bytes("")}));
    }

    function _dirtyPayTo(
        bytes32 word
    ) internal pure returns (bytes memory filler) {
        filler = _filler(address(0));
        assembly {
            mstore(add(filler, 0x40), word)
        }
    }

    function _deploy(
        address stargate
    ) internal returns (FullSettlerV2 deployed) {
        deployed = new FullSettlerV2(
            address(usdc), 8453, address(usdc), address(weth), admin, makeAddr("root"), 964, stargate, DST_EID
        );
    }

    function _envelope(
        bytes32 beneficiary,
        uint32 eid
    ) internal view returns (OnchainCrossChainOrder memory) {
        return _envelope(beneficiary, eid, block.chainid + 1);
    }

    function _envelope(
        bytes32 beneficiary,
        uint32 eid,
        uint256 destination
    ) internal view returns (OnchainCrossChainOrder memory) {
        IFullSettlerV2.InputOrderData memory input = IFullSettlerV2.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            poolFee: 0,
            inputAmountToSwapFrom: 0,
            swapDeadline: 0,
            inputToken: address(usdc),
            inputAmount: AMOUNT,
            outputToken: address(outputToken),
            outputAmount: AMOUNT,
            destinationChainId: destination,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: user,
            deliveryBeneficiary: beneficiary,
            deliveryEid: eid
        });
        return OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 hours),
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(input)
        });
    }

    function _canonical(
        FullSettlerV2 target,
        uint256 nonce,
        bytes32 beneficiary,
        uint32 eid
    ) internal view returns (IFullSettlerV2.OrderData memory) {
        return IFullSettlerV2.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 hours),
            inputToken: address(usdc),
            inputAmount: AMOUNT,
            outputToken: address(outputToken),
            outputAmount: AMOUNT,
            originChainId: block.chainid,
            destinationChainId: block.chainid,
            recipient: recipient.toBytes32(),
            destinationSettler: address(target).toBytes32(),
            subtensorData: "",
            nonce: nonce,
            refundTo: user,
            deliveryBeneficiary: beneficiary,
            deliveryEid: eid
        });
    }
}

contract ReenteringBridger {
    FullSettlerV2 internal immutable settler;
    uint256 internal immutable amount;
    bool public attempted;
    bool public secondSendSucceeded;
    bytes4 public reason;

    constructor(
        FullSettlerV2 settler_,
        uint256 amount_
    ) {
        settler = settler_;
        amount = amount_;
    }

    function send() external payable {
        settler.sendFundsToSettlementChain{value: msg.value}(1, amount, 0);
    }

    receive() external payable {
        if (attempted) return;
        attempted = true;
        try settler.sendFundsToSettlementChain{value: msg.value}(1, amount, 0) {
            secondSendSucceeded = true;
        } catch (bytes memory err) {
            if (err.length >= 4) {
                reason = bytes4(err);
            }
        }
    }
}
