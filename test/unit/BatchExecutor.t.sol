// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test, Vm} from "forge-std/Test.sol";

import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {IERC20} from "@openzeppelin/contracts/interfaces/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import {BatchExecutor} from "../../src/contracts/BatchExecutor.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {IOriginSettler, OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {SettlerCommonLib} from "../../src/libraries/SettlerCommonLib.sol";
import {MockBridgeSettler} from "../mocks/MockBridgeSettler.sol";
import {MockWETH} from "../utils/MockWETH.sol";

contract BatchExecutorTest is Test {
    using AddressToBytes32 for address;
    using MessageHashUtils for bytes32;
    using SettlerCommonLib for IFullSettler.OrderData;

    BatchExecutor public executor;
    MockBridgeSettler public settler;
    ERC20Mock public usdc;

    address public admin = makeAddr("admin");
    address public recipient = makeAddr("recipient");
    address public rootSettler = makeAddr("rootSettler");
    address public settlementChainUsdc = makeAddr("settlementChainUsdc");

    uint256 public userPk;
    address public user;

    uint256 public constant DESTINATION_CHAIN_ID = 2;
    uint256 public constant SETTLEMENT_CHAIN_ID = 5;
    uint256 public constant SUBTENSOR_CHAIN_ID = 945;
    bytes32 public constant DESTINATION_SETTLER = 0x1234567890123456789012345678901234567890123456789012345678901234;
    uint256 public constant INPUT_AMOUNT = 1000e6; // 1000 USDC
    uint256 public constant OUTPUT_AMOUNT = 2000e6;

    function setUp() public {
        // Create EOA with known private key for 7702 signing
        (user, userPk) = makeAddrAndKey("user");

        executor = new BatchExecutor();
        usdc = new ERC20Mock();

        address weth = address(new MockWETH());

        settler = new MockBridgeSettler(
            address(usdc), SETTLEMENT_CHAIN_ID, settlementChainUsdc, weth, admin, rootSettler, SUBTENSOR_CHAIN_ID
        );

        vm.prank(admin);
        settler.setDestinationSettler(DESTINATION_CHAIN_ID, DESTINATION_SETTLER);

        usdc.mint(user, INPUT_AMOUNT * 10);
    }

    // ============================================================================
    //                       EIP-7702 Setup Helpers
    // ============================================================================

    /// @dev Delegates the user's EOA to the BatchExecutor template and returns
    ///      a typed reference so test code can call BatchExecutor functions on it.
    function _delegateUser() internal returns (BatchExecutor userAsExecutor) {
        Vm.SignedDelegation memory delegation = vm.signDelegation(address(executor), userPk);
        vm.attachDelegation(delegation);
        userAsExecutor = BatchExecutor(payable(user));
    }

    /// @dev Signs a batch with userPk (default user).
    function _sign(
        address account,
        BatchExecutor.Call[] memory calls,
        uint256 nonce,
        uint256 deadline
    ) internal view returns (bytes memory sig) {
        return _signWith(userPk, account, calls, nonce, deadline);
    }

    /// @dev Signs a batch with an explicit private key.
    function _signWith(
        uint256 pk,
        address account,
        BatchExecutor.Call[] memory calls,
        uint256 nonce,
        uint256 deadline
    ) internal view returns (bytes memory sig) {
        bytes32 digest = executor.computeDigest(account, calls, nonce, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(pk, digest.toEthSignedMessageHash());
        sig = abi.encodePacked(r, s, v);
    }

    /// @dev Delegates an arbitrary EOA to the executor template.
    function _delegateAccount(
        uint256 pk
    ) internal returns (BatchExecutor delegated) {
        Vm.SignedDelegation memory d = vm.signDelegation(address(executor), pk);
        vm.attachDelegation(d);
        address account = vm.addr(pk);
        delegated = BatchExecutor(payable(account));
    }

    /// @dev Builds a minimal open-intent order for a given user.
    function _buildOrder(
        address orderUser,
        uint32 fillDeadline
    ) internal view returns (OnchainCrossChainOrder memory) {
        IFullSettler.InputOrderData memory data = IFullSettler.InputOrderData({
            user: orderUser,
            inputTokenToSwapFrom: address(0),
            inputAmountToSwapFrom: 0,
            poolFee: 0,
            swapDeadline: 0,
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: settlementChainUsdc,
            outputAmount: OUTPUT_AMOUNT,
            destinationChainId: DESTINATION_CHAIN_ID,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: orderUser
        });
        return OnchainCrossChainOrder({
            fillDeadline: fillDeadline,
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(data)
        });
    }

    /// @dev Computes the orderId the settler will assign after open() using the
    ///      same OrderData + nonce hashing as FullSettler.
    function _expectedOrderId(
        address orderUser,
        uint32 fillDeadline,
        uint256 expectedOrderNonce
    ) internal view returns (bytes32) {
        IFullSettler.OrderData memory orderData = IFullSettler.OrderData({
            user: orderUser,
            fillDeadline: fillDeadline,
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: settlementChainUsdc,
            outputAmount: OUTPUT_AMOUNT,
            originChainId: block.chainid,
            destinationChainId: DESTINATION_CHAIN_ID,
            recipient: recipient.toBytes32(),
            destinationSettler: DESTINATION_SETTLER,
            subtensorData: "",
            refundTo: orderUser,
            nonce: expectedOrderNonce
        });
        return orderData.orderIdentifier();
    }

    /// @dev Builds the [approve, open] call array for opening an intent.
    function _buildOpenBatch(
        OnchainCrossChainOrder memory order
    ) internal view returns (BatchExecutor.Call[] memory calls) {
        calls = new BatchExecutor.Call[](2);
        calls[0] = BatchExecutor.Call({
            target: address(usdc), value: 0, data: abi.encodeCall(IERC20.approve, (address(settler), INPUT_AMOUNT))
        });
        calls[1] = BatchExecutor.Call({
            target: address(settler), value: 0, data: abi.encodeCall(IOriginSettler.open, (order))
        });
    }

    // ============================================================================
    //                       Unit Tests — executor mechanics
    // ============================================================================

    function test_executeBatch_increments_nonce() public {
        BatchExecutor userAsExecutor = _delegateUser();

        // Use a real approve call — verifiable side-effect with no admin dependency
        BatchExecutor.Call[] memory calls = new BatchExecutor.Call[](1);
        calls[0] = BatchExecutor.Call({
            target: address(usdc), value: 0, data: abi.encodeCall(IERC20.approve, (address(settler), INPUT_AMOUNT))
        });

        uint256 nonce = userAsExecutor.nonces(user);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _sign(user, calls, nonce, deadline);

        userAsExecutor.executeBatch(calls, nonce, deadline, sig);

        // Approval was set on behalf of the EOA (address(this) == user in 7702 context)
        assertEq(usdc.allowance(user, address(settler)), INPUT_AMOUNT);
        assertEq(userAsExecutor.nonces(user), nonce + 1);
    }

    function test_executeBatch_reverts_when_deadline_expired() public {
        BatchExecutor userAsExecutor = _delegateUser();

        BatchExecutor.Call[] memory calls = new BatchExecutor.Call[](0);
        uint256 nonce = userAsExecutor.nonces(user);
        uint256 deadline = block.timestamp - 1; // already expired

        bytes memory sig = _sign(user, calls, nonce, deadline);

        vm.expectRevert(BatchExecutor.BatchExecutor__Expired.selector);
        userAsExecutor.executeBatch(calls, nonce, deadline, sig);
    }

    function test_executeBatch_reverts_with_wrong_nonce() public {
        BatchExecutor userAsExecutor = _delegateUser();

        BatchExecutor.Call[] memory calls = new BatchExecutor.Call[](0);
        uint256 wrongNonce = 99;
        uint256 deadline = block.timestamp + 1 hours;

        bytes memory sig = _sign(user, calls, wrongNonce, deadline);

        vm.expectRevert(BatchExecutor.BatchExecutor__InvalidSignature.selector);
        userAsExecutor.executeBatch(calls, wrongNonce, deadline, sig);
    }

    function test_executeBatch_reverts_with_invalid_signature() public {
        BatchExecutor userAsExecutor = _delegateUser();

        BatchExecutor.Call[] memory calls = new BatchExecutor.Call[](0);
        uint256 nonce = userAsExecutor.nonces(user);
        uint256 deadline = block.timestamp + 1 hours;

        // Sign with a different key
        (, uint256 otherPk) = makeAddrAndKey("other");
        bytes32 digest = executor.computeDigest(user, calls, nonce, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(otherPk, digest.toEthSignedMessageHash());
        bytes memory badSig = abi.encodePacked(r, s, v);

        vm.expectRevert(BatchExecutor.BatchExecutor__InvalidSignature.selector);
        userAsExecutor.executeBatch(calls, nonce, deadline, badSig);
    }

    function test_executeBatch_nonce_prevents_replay() public {
        BatchExecutor userAsExecutor = _delegateUser();

        BatchExecutor.Call[] memory calls = new BatchExecutor.Call[](0);
        uint256 nonce = userAsExecutor.nonces(user);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _sign(user, calls, nonce, deadline);

        // First execution succeeds
        userAsExecutor.executeBatch(calls, nonce, deadline, sig);
        assertEq(userAsExecutor.nonces(user), nonce + 1);

        // Replay of same sig must fail
        vm.expectRevert(BatchExecutor.BatchExecutor__InvalidSignature.selector);
        userAsExecutor.executeBatch(calls, nonce, deadline, sig);
    }

    function test_executeBatch_anyone_can_relay() public {
        BatchExecutor userAsExecutor = _delegateUser();

        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        OnchainCrossChainOrder memory order = _buildOrder(user, fillDeadline);
        BatchExecutor.Call[] memory calls = _buildOpenBatch(order);

        uint256 nonce = userAsExecutor.nonces(user);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _sign(user, calls, nonce, deadline);

        // A relayer submits the batch on the user's behalf
        address relayer = makeAddr("relayer");
        vm.prank(relayer);
        userAsExecutor.executeBatch(calls, nonce, deadline, sig);

        assertEq(userAsExecutor.nonces(user), nonce + 1);
        assertEq(settler.balanceEscrowed(), INPUT_AMOUNT);
    }

    // ============================================================================
    //              Intent Flow Tests — why approve + open must be atomic
    // ============================================================================

    /// @notice Demonstrates that calling open() without a prior approval always reverts.
    ///         This is the core reason the 7702 batch executor exists: to combine
    ///         the approval and the open in a single atomic transaction.
    function test_open_reverts_without_prior_approval() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        OnchainCrossChainOrder memory order = _buildOrder(user, fillDeadline);

        // User has USDC but has NOT approved the settler
        assertEq(usdc.allowance(user, address(settler)), 0);

        vm.prank(user);
        vm.expectRevert(
            abi.encodeWithSelector(
                IERC20Errors.ERC20InsufficientAllowance.selector,
                address(settler), // spender
                uint256(0), // current allowance
                INPUT_AMOUNT // needed
            )
        );
        settler.open(order);
    }

    /// @notice Demonstrates that a separately-approved EOA can call open(), but this
    ///         requires two distinct transactions — exactly the problem 7702 solves.
    function test_open_succeeds_with_prior_approval_in_separate_tx() public {
        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        OnchainCrossChainOrder memory order = _buildOrder(user, fillDeadline);

        // Tx 1: approve
        vm.prank(user);
        usdc.approve(address(settler), INPUT_AMOUNT);

        // Tx 2: open — works, but required two transactions. This is the first
        // open in this test, so orderNonce should be 1.
        vm.prank(user);
        settler.open(order);

        bytes32 orderId = _expectedOrderId(user, fillDeadline, 1);
        assertEq(uint256(settler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Deposited));
    }

    /// @notice The main EIP-7702 use case: approve + open in a single atomic transaction.
    ///         Verifies that:
    ///           - USDC is transferred from the user's EOA into the settler
    ///           - The settler's escrow balance is updated
    ///           - The order status is set to Deposited
    ///           - The Open event is emitted with the correct orderId
    function test_approve_and_open_intent_in_single_batch() public {
        BatchExecutor userAsExecutor = _delegateUser();

        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        OnchainCrossChainOrder memory order = _buildOrder(user, fillDeadline);
        BatchExecutor.Call[] memory calls = _buildOpenBatch(order);

        uint256 nonce = userAsExecutor.nonces(user);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _sign(user, calls, nonce, deadline);

        // First open in this test uses orderNonce == 1.
        bytes32 orderId = _expectedOrderId(user, fillDeadline, 1);

        vm.expectEmit(true, false, false, false, address(settler));
        emit IOriginSettler.Open(
            orderId,
            /* resolvedOrder not checked */
            settler.resolve(order)
        );

        uint256 userBalanceBefore = usdc.balanceOf(user);
        userAsExecutor.executeBatch(calls, nonce, deadline, sig);

        // USDC was transferred from the user's EOA and escrowed in the settler
        assertEq(usdc.balanceOf(user), userBalanceBefore - INPUT_AMOUNT);
        assertEq(usdc.balanceOf(address(settler)), INPUT_AMOUNT);
        assertEq(settler.balanceEscrowed(), INPUT_AMOUNT);

        // The settler recorded the order as Deposited under the correct orderId
        assertEq(uint256(settler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Deposited));

        // Nonce was consumed — the signed batch cannot be replayed
        assertEq(userAsExecutor.nonces(user), nonce + 1);
    }

    /// @notice If the open() call fails (e.g. wrong user in order data), the entire
    ///         batch reverts atomically — the approval is also rolled back.
    function test_batch_reverts_atomically_if_open_fails() public {
        BatchExecutor userAsExecutor = _delegateUser();

        uint32 fillDeadline = uint32(block.timestamp + 1 days);

        // Build an order where `user` field is someone else — open() will revert
        // because msg.sender (the EOA) != inputOrderData.user
        address wrongUser = makeAddr("wrongUser");
        OnchainCrossChainOrder memory order = _buildOrder(wrongUser, fillDeadline);
        BatchExecutor.Call[] memory calls = _buildOpenBatch(order);

        uint256 nonce = userAsExecutor.nonces(user);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig = _sign(user, calls, nonce, deadline);

        // The whole batch reverts — the approval side-effect is also undone
        vm.expectRevert(
            abi.encodeWithSelector(
                BatchExecutor.BatchExecutor__CallFailed.selector,
                1,
                abi.encodeWithSelector(IFullSettler.FullSettler__InvalidOrderUser.selector)
            )
        );
        userAsExecutor.executeBatch(calls, nonce, deadline, sig);

        // No state changed: no approval persists, no escrow, nonce unchanged
        assertEq(usdc.allowance(user, address(settler)), 0);
        assertEq(settler.balanceEscrowed(), 0);
        assertEq(userAsExecutor.nonces(user), nonce); // nonce NOT incremented on revert
    }

    // ============================================================================
    //              Multi-User Tests — nonce isolation and signature safety
    // ============================================================================

    function test_two_users_have_independent_nonces() public {
        (address userB, uint256 userBPk) = makeAddrAndKey("userB");

        BatchExecutor userAExecutor = _delegateUser();
        BatchExecutor userBExecutor = _delegateAccount(userBPk);

        // Both start at nonce 0
        assertEq(userAExecutor.nonces(user), 0);
        assertEq(userBExecutor.nonces(userB), 0);

        BatchExecutor.Call[] memory calls = new BatchExecutor.Call[](0);
        uint256 deadline = block.timestamp + 1 hours;

        // User A executes — only A's nonce advances
        bytes memory sigA = _sign(user, calls, 0, deadline);
        userAExecutor.executeBatch(calls, 0, deadline, sigA);

        assertEq(userAExecutor.nonces(user), 1);
        assertEq(userBExecutor.nonces(userB), 0); // unaffected

        // User B executes from nonce 0 independently
        bytes memory sigB = _signWith(userBPk, userB, calls, 0, deadline);
        userBExecutor.executeBatch(calls, 0, deadline, sigB);

        assertEq(userAExecutor.nonces(user), 1); // unchanged
        assertEq(userBExecutor.nonces(userB), 1);
    }

    function test_user_a_signature_cannot_be_replayed_against_user_b() public {
        (address userB, uint256 userBPk) = makeAddrAndKey("userB");

        BatchExecutor userAExecutor = _delegateUser();
        BatchExecutor userBExecutor = _delegateAccount(userBPk);

        BatchExecutor.Call[] memory calls = new BatchExecutor.Call[](0);
        uint256 deadline = block.timestamp + 1 hours;

        // User A signs a batch over their own account address
        bytes memory sigA = _sign(user, calls, 0, deadline);

        // Attacker replays user A's signature at user B's delegated address.
        // The digest binds account == address(this) == userB, but sigA was made
        // for userA's digest, so recovery yields userA != userB → revert.
        vm.expectRevert(BatchExecutor.BatchExecutor__InvalidSignature.selector);
        userBExecutor.executeBatch(calls, 0, deadline, sigA);

        // No state changed for either user
        assertEq(userAExecutor.nonces(user), 0);
        assertEq(userBExecutor.nonces(userB), 0);
    }

    function test_two_users_open_intents_without_interfering() public {
        (address userB, uint256 userBPk) = makeAddrAndKey("userB");
        usdc.mint(userB, INPUT_AMOUNT);

        BatchExecutor userAExecutor = _delegateUser();
        BatchExecutor userBExecutor = _delegateAccount(userBPk);

        uint32 fillDeadlineA = uint32(block.timestamp + 1 days);
        uint32 fillDeadlineB = uint32(block.timestamp + 1 days - 1);
        uint256 deadline = block.timestamp + 1 hours;

        uint256 userABalanceBefore = usdc.balanceOf(user);

        {
            // User A opens their intent via batch
            OnchainCrossChainOrder memory orderA = _buildOrder(user, fillDeadlineA);
            BatchExecutor.Call[] memory callsA = _buildOpenBatch(orderA);
            bytes memory sigA = _sign(user, callsA, 0, deadline);
            userAExecutor.executeBatch(callsA, 0, deadline, sigA);

            // User B opens their intent via batch
            OnchainCrossChainOrder memory orderB = _buildOrder(userB, fillDeadlineB);
            BatchExecutor.Call[] memory callsB = _buildOpenBatch(orderB);
            bytes memory sigB = _signWith(userBPk, userB, callsB, 0, deadline);
            userBExecutor.executeBatch(callsB, 0, deadline, sigB);
        }

        // Nonces are independent
        assertEq(userAExecutor.nonces(user), 1);
        assertEq(userBExecutor.nonces(userB), 1);

        // Both intents are escrowed in the settler
        assertEq(settler.balanceEscrowed(), INPUT_AMOUNT * 2);
        assertEq(usdc.balanceOf(address(settler)), INPUT_AMOUNT * 2);

        // Each user's own balance was debited correctly
        assertEq(usdc.balanceOf(user), userABalanceBefore - INPUT_AMOUNT);
        assertEq(usdc.balanceOf(userB), 0);

        // Both orders are recorded as Deposited under their respective orderIds.
        // User A opens first (orderNonce == 1), user B second (orderNonce == 2).
        bytes32 orderIdA = _expectedOrderId(user, fillDeadlineA, 1);
        bytes32 orderIdB = _expectedOrderId(userB, fillDeadlineB, 2);
        assertEq(uint256(settler.orderStatus(orderIdA)), uint256(IFullSettler.OrderStatus.Deposited));
        assertEq(uint256(settler.orderStatus(orderIdB)), uint256(IFullSettler.OrderStatus.Deposited));
    }

    /// @notice Documents the desired behavior that two distinct signed batches
    ///         with different BatchExecutor nonces but identical order parameters
    ///         should both succeed, resulting in two separate opens in the settler.
    ///         This currently fails because FullSettler derives a deterministic
    ///         orderId and rejects the second open() with InvalidOrderStatus.
    function test_second_batch_with_identical_order_succeeds_and_doubles_escrow() public {
        BatchExecutor userAsExecutor = _delegateUser();

        uint32 fillDeadline = uint32(block.timestamp + 1 days);
        OnchainCrossChainOrder memory order = _buildOrder(user, fillDeadline);
        BatchExecutor.Call[] memory calls = _buildOpenBatch(order);

        // First batch: nonce 0, opens the order successfully. This is the first
        // open in this test, so orderNonce should be 1.
        uint256 nonce0 = userAsExecutor.nonces(user);
        uint256 deadline = block.timestamp + 1 hours;
        bytes memory sig0 = _sign(user, calls, nonce0, deadline);

        bytes32 orderId = _expectedOrderId(user, fillDeadline, 1);
        uint256 userBalanceBefore = usdc.balanceOf(user);

        userAsExecutor.executeBatch(calls, nonce0, deadline, sig0);
        assertEq(uint256(settler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Deposited));
        assertEq(settler.balanceEscrowed(), INPUT_AMOUNT);
        assertEq(usdc.balanceOf(address(settler)), INPUT_AMOUNT);
        assertEq(usdc.balanceOf(user), userBalanceBefore - INPUT_AMOUNT);

        // Second batch: nonce 1, same order parameters. In the desired design this
        // should succeed as a second, distinct order, doubling escrow and debiting
        // the user a second time.
        uint256 nonce1 = userAsExecutor.nonces(user);
        assertEq(nonce1, nonce0 + 1);

        bytes memory sig1 = _sign(user, calls, nonce1, deadline);

        userAsExecutor.executeBatch(calls, nonce1, deadline, sig1);

        // With unique orderIds, both opens would be tracked and escrow doubled,
        // while the BatchExecutor nonce advances for each successful batch.
        assertEq(userAsExecutor.nonces(user), nonce1 + 1);
        assertEq(settler.balanceEscrowed(), INPUT_AMOUNT * 2);
        assertEq(usdc.balanceOf(address(settler)), INPUT_AMOUNT * 2);
        assertEq(usdc.balanceOf(user), userBalanceBefore - (INPUT_AMOUNT * 2));
    }
}
