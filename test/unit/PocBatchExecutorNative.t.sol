// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import {BatchExecutor} from "../../src/contracts/BatchExecutor.sol";
import {FullSettlerV2} from "../../src/contracts/FullSettlerV2.sol";
import {OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {IFullSettlerV2} from "../../src/interfaces/IFullSettlerV2.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";
import {StargatePoolMock} from "../mocks/StargatePoolMock.sol";
import {MockRouter} from "../utils/MockRouter.sol";
import {MockWETH} from "../utils/MockWETH.sol";

/// @notice BatchExecutor with the recommended fix applied (only difference: accepts plain ETH).
contract BatchExecutorFixed is BatchExecutor {
    receive() external payable {}
}

/// @notice PoC: an EOA delegated to the protocol's BatchExecutor (EIP-7702) cannot receive native ETH,
///         so every native-output intent paying that user is unfillable.
/// Run: forge test --match-path test/unit/PocBatchExecutorNative.t.sol -vvv
contract PocBatchExecutorNativeTest is Test {
    using AddressToBytes32 for address;
    using MessageHashUtils for bytes32;

    uint256 internal constant AMOUNT = 1000e6;
    uint256 internal constant SUBTENSOR = 964;

    FullSettlerV2 internal settler; // Ethereum settler: origin for Alice's open, destination for her ETH output
    BatchExecutor internal executor; // protocol-deployed 7702 delegation target
    MockUSDC internal usdc;
    MockWETH internal weth;
    ERC20Mock internal outputToken;

    address internal admin = makeAddr("admin");
    address internal solver = makeAddr("solver");
    address internal payTo = makeAddr("payTo");
    address internal alice;
    uint256 internal alicePk;

    function setUp() public {
        usdc = new MockUSDC();
        weth = new MockWETH();
        outputToken = new ERC20Mock();
        StargatePoolMock stargate = new StargatePoolMock(address(usdc), true);
        executor = new BatchExecutor();

        settler = new FullSettlerV2(
            address(usdc),
            8453,
            address(usdc),
            address(weth),
            admin,
            makeAddr("root"),
            SUBTENSOR,
            address(stargate),
            30_110
        );

        vm.startPrank(admin);
        settler.setDestinationSettler(SUBTENSOR, bytes32(uint256(1)));
        settler.setRouter(address(new MockRouter()));
        settler.grantRole(settler.SOLVER_ROLE(), solver);
        vm.stopPrank();

        (alice, alicePk) = makeAddrAndKey("alice");
        usdc.mint(alice, AMOUNT);

        vm.deal(address(weth), 100 ether);
        weth.mint(solver, 10 ether);
        vm.prank(solver);
        weth.approve(address(settler), type(uint256).max);
    }

    function test_poc_batchExecutorDelegatedUserCannotReceiveNativeOutput() public {
        // ---------------------------------------------------------------------------------------
        // Control: before delegation Alice is a plain EOA and accepts ETH.
        // ---------------------------------------------------------------------------------------
        assertEq(alice.code.length, 0, "alice starts as a plain EOA");

        // ---------------------------------------------------------------------------------------
        // Step 1. Alice uses the documented approve+open flow through BatchExecutor (EIP-7702).
        //         She opens USDC (Ethereum) -> TAO (Subtensor).
        // ---------------------------------------------------------------------------------------
        _openThroughBatchExecutor();
        assertEq(settler.balanceEscrowed(), AMOUNT, "open via BatchExecutor succeeded");
        assertEq(alice.code.length, 23, "alice's EOA is now 7702-delegated to BatchExecutor");

        // ---------------------------------------------------------------------------------------
        // Step 2. Later Alice wants ETH back: a Subtensor -> Ethereum intent paying 1 native ETH
        //         to her address on Ethereum. The solver tries to fill it on Ethereum.
        // ---------------------------------------------------------------------------------------
        (IFullSettlerV2.OrderData memory order, bytes32 orderId) = _inboundNativeOrder(alice, 1 ether);

        // Path A: solver pays with msg.value -> settler pushes ETH to Alice -> reverts.
        vm.deal(solver, 1 ether);
        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettler__TransferFailed.selector);
        settler.fill{value: 1 ether}(orderId, abi.encode(order), _pay());

        // Path B: solver pays with WETH -> settler unwraps and pushes ETH to Alice -> reverts.
        vm.prank(solver);
        vm.expectRevert(IFullSettlerV2.FullSettler__TransferFailed.selector);
        settler.fill(orderId, abi.encode(order), _pay());

        assertEq(settler.fillRecords(orderId), bytes32(0), "order can never be filled");
        assertEq(alice.balance, 0, "alice never receives her ETH");

        // ---------------------------------------------------------------------------------------
        // Control: the identical order paying a non-delegated EOA fills fine.
        // ---------------------------------------------------------------------------------------
        address bob = makeAddr("bob");
        (IFullSettlerV2.OrderData memory bobOrder, bytes32 bobId) = _inboundNativeOrder(bob, 1 ether);
        vm.prank(solver);
        settler.fill{value: 1 ether}(bobId, abi.encode(bobOrder), _pay());
        assertEq(bob.balance, 1 ether, "non-delegated recipient is paid");

        // ---------------------------------------------------------------------------------------
        // Root cause: the delegated account rejects every plain ETH transfer (no receive/fallback),
        // so the wallet also cannot unwrap WETH or receive ETH from any other source.
        // ---------------------------------------------------------------------------------------
        vm.deal(address(this), 1 ether);
        (bool ok,) = alice.call{value: 1 ether}("");
        assertFalse(ok, "delegated EOA rejects plain ETH");

        weth.mint(alice, 1 ether);
        vm.prank(alice);
        vm.expectRevert();
        weth.withdraw(1 ether);
    }

    /// @dev Same flow with the recommended fix (an empty `receive()`): the native fill succeeds.
    function test_poc_fixWithReceiveAllowsNativeOutput() public {
        executor = new BatchExecutorFixed();
        _openThroughBatchExecutor();
        assertEq(alice.code.length, 23, "alice delegated to the fixed executor");

        (IFullSettlerV2.OrderData memory order, bytes32 orderId) = _inboundNativeOrder(alice, 1 ether);
        vm.deal(solver, 1 ether);
        vm.prank(solver);
        settler.fill{value: 1 ether}(orderId, abi.encode(order), _pay());

        assertTrue(settler.fillRecords(orderId) != bytes32(0), "order filled");
        assertEq(alice.balance, 1 ether, "alice receives her ETH");
    }

    // ============================================================================
    //                                 Helpers
    // ============================================================================

    function _openThroughBatchExecutor() internal {
        IFullSettlerV2.InputOrderData memory input = IFullSettlerV2.InputOrderData({
            user: alice,
            inputTokenToSwapFrom: address(0),
            poolFee: 0,
            inputAmountToSwapFrom: 0,
            swapDeadline: 0,
            inputToken: address(usdc),
            inputAmount: AMOUNT,
            outputToken: address(outputToken),
            outputAmount: AMOUNT,
            destinationChainId: SUBTENSOR,
            recipient: alice.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: alice,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
        OnchainCrossChainOrder memory envelope = OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 hours),
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(input)
        });

        BatchExecutor.Call[] memory calls = new BatchExecutor.Call[](2);
        calls[0] = BatchExecutor.Call({
            target: address(usdc), value: 0, data: abi.encodeCall(usdc.approve, (address(settler), AMOUNT))
        });
        calls[1] =
            BatchExecutor.Call({target: address(settler), value: 0, data: abi.encodeCall(settler.open, (envelope))});

        uint256 deadline = block.timestamp + 1 hours;
        bytes32 digest = executor.computeDigest(alice, calls, 0, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(alicePk, digest.toEthSignedMessageHash());

        vm.signAndAttachDelegation(address(executor), alicePk);
        BatchExecutor(payable(alice)).executeBatch(calls, 0, deadline, abi.encodePacked(r, s, v));
    }

    /// @dev Destination-side order as emitted by the Subtensor origin settler: native ETH out on this chain.
    function _inboundNativeOrder(
        address recipient,
        uint256 amount
    ) internal view returns (IFullSettlerV2.OrderData memory order, bytes32 orderId) {
        order = IFullSettlerV2.OrderData({
            user: recipient,
            fillDeadline: uint32(block.timestamp + 1 hours),
            inputToken: address(usdc),
            inputAmount: AMOUNT,
            outputToken: settler.NATIVE_TOKEN(),
            outputAmount: amount,
            originChainId: SUBTENSOR,
            destinationChainId: block.chainid,
            recipient: recipient.toBytes32(),
            destinationSettler: address(settler).toBytes32(),
            subtensorData: "",
            nonce: 1,
            refundTo: recipient,
            deliveryBeneficiary: bytes32(0),
            deliveryEid: 0
        });
        orderId = keccak256(abi.encode(order));
    }

    function _pay() internal view returns (bytes memory) {
        return abi.encode(IFullSettlerV2.FillData({payTo: payTo, swapData: ""}));
    }
}
