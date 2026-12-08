// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

import {MockBridgeSettler} from "../mocks/MockBridgeSettler.sol";
import {MockWETH} from "../utils/MockWETH.sol";
import {OnchainCrossChainOrder, GaslessCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {SettlerCommonLib} from "../../src/libraries/SettlerCommonLib.sol";

contract PausableTest is Test {
    using AddressToBytes32 for address;
    using SettlerCommonLib for IFullSettler.OrderData;

    MockBridgeSettler public settler;
    ERC20Mock public usdc;
    MockWETH public weth;

    address public admin = makeAddr("admin");
    address public user = makeAddr("user");
    address public solver = makeAddr("solver");
    address public recipient = makeAddr("recipient");
    address public rootSettler = makeAddr("rootSettler");
    /// @dev Holds `PAUSER_ROLE` only; never `DEFAULT_ADMIN_ROLE`.
    address public pauser = makeAddr("pauser");

    bytes32 public constant DEFAULT_ADMIN_ROLE = 0x00;
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    uint256 public constant DESTINATION_CHAIN_ID = 2;
    uint256 public constant SETTLEMENT_CHAIN_ID = 3;
    uint256 public constant SUBTENSOR_CHAIN_ID = 945;
    bytes32 public constant DESTINATION_SETTLER = bytes32(uint256(0x1234));

    uint256 public constant INPUT_AMOUNT = 1000e6;
    uint256 public constant OUTPUT_AMOUNT = 900e6;

    function setUp() public {
        usdc = new ERC20Mock();
        weth = new MockWETH();

        settler = new MockBridgeSettler(
            address(usdc), SETTLEMENT_CHAIN_ID, address(usdc), address(weth), admin, rootSettler, SUBTENSOR_CHAIN_ID
        );

        vm.startPrank(admin);
        settler.setDestinationSettler(DESTINATION_CHAIN_ID, DESTINATION_SETTLER);
        settler.grantRole(settler.SOLVER_ROLE(), solver);
        settler.grantRole(PAUSER_ROLE, pauser);
        vm.stopPrank();

        usdc.mint(user, INPUT_AMOUNT * 10);
        usdc.mint(solver, OUTPUT_AMOUNT * 10);
    }

    // ============================================================================
    // ----------------------------- pause / unpause -----------------------------
    // ============================================================================

    function test_pause_sets_paused_state() public {
        assertFalse(settler.paused());
        vm.prank(admin);
        settler.pause();
        assertTrue(settler.paused());
    }

    function test_unpause_clears_paused_state() public {
        vm.startPrank(admin);
        settler.pause();
        settler.unpause();
        vm.stopPrank();
        assertFalse(settler.paused());
    }

    function test_pause_reverts_if_not_admin() public {
        vm.prank(user);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, user, PAUSER_ROLE)
        );
        settler.pause();
    }

    function test_unpause_reverts_if_not_admin() public {
        vm.prank(admin);
        settler.pause();

        vm.prank(user);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, user, DEFAULT_ADMIN_ROLE)
        );
        settler.unpause();
    }

    function test_pause_reverts_if_already_paused() public {
        vm.startPrank(admin);
        settler.pause();
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        settler.pause();
        vm.stopPrank();
    }

    function test_unpause_reverts_if_not_paused() public {
        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(Pausable.ExpectedPause.selector));
        settler.unpause();
    }

    // ============================================================================
    // ------------------------------ PAUSER_ROLE --------------------------------
    // ============================================================================

    function test_PAUSER_ROLE_matches_keccak_of_name() public view {
        assertEq(settler.PAUSER_ROLE(), keccak256("PAUSER_ROLE"));
        assertEq(settler.PAUSER_ROLE(), PAUSER_ROLE);
    }

    function test_constructor_grants_pauser_role_to_default_admin() public view {
        assertTrue(settler.hasRole(PAUSER_ROLE, admin));
        assertTrue(settler.hasRole(DEFAULT_ADMIN_ROLE, admin));
    }

    function test_pauser_without_admin_can_pause() public {
        assertFalse(settler.hasRole(DEFAULT_ADMIN_ROLE, pauser));

        vm.prank(pauser);
        settler.pause();
        assertTrue(settler.paused());
    }

    function test_pauser_cannot_unpause() public {
        vm.prank(pauser);
        settler.pause();

        vm.prank(pauser);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, pauser, DEFAULT_ADMIN_ROLE)
        );
        settler.unpause();

        assertTrue(settler.paused());
    }

    function test_admin_can_unpause_after_pauser_paused() public {
        vm.prank(pauser);
        settler.pause();

        vm.prank(admin);
        settler.unpause();
        assertFalse(settler.paused());
    }

    function test_admin_can_pause_with_role_from_construction() public {
        vm.prank(admin);
        settler.pause();
        assertTrue(settler.paused());
    }

    function test_pause_reverts_when_caller_lacks_pauser_role() public {
        address rando = makeAddr("rando");

        vm.prank(rando);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, rando, PAUSER_ROLE)
        );
        settler.pause();
    }

    function test_admin_can_grant_pauser_role_and_grantee_can_pause() public {
        address fresh = makeAddr("freshPauser");

        vm.prank(admin);
        settler.grantRole(PAUSER_ROLE, fresh);

        vm.prank(fresh);
        settler.pause();
        assertTrue(settler.paused());
    }

    /// @dev Compromised pauser key recovery: admin revokes and the old pauser is locked out.
    function test_admin_revoke_pauser_role_locks_out_compromised_pauser() public {
        vm.prank(admin);
        settler.revokeRole(PAUSER_ROLE, pauser);

        vm.prank(pauser);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, pauser, PAUSER_ROLE)
        );
        settler.pause();

        assertFalse(settler.paused());
    }

    function test_admin_can_unpause_after_renouncing_pauser_role() public {
        vm.prank(pauser);
        settler.pause();

        vm.prank(admin);
        settler.renounceRole(PAUSER_ROLE, admin);
        assertFalse(settler.hasRole(PAUSER_ROLE, admin));

        vm.prank(admin);
        settler.unpause();
        assertFalse(settler.paused());
    }

    /// @dev A pause triggered by a non-admin pauser blocks entrypoints exactly like an admin pause.
    function test_open_reverts_when_paused_by_non_admin_pauser() public {
        vm.prank(pauser);
        settler.pause();

        OnchainCrossChainOrder memory order = _buildValidOrder();

        vm.startPrank(user);
        usdc.approve(address(settler), INPUT_AMOUNT);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        settler.open(order);
        vm.stopPrank();

        vm.prank(admin);
        settler.unpause();

        vm.startPrank(user);
        settler.open(order);
        vm.stopPrank();
    }

    /// @dev Same for the solver-gated `fill` entrypoint.
    function test_fill_reverts_when_paused_by_non_admin_pauser() public {
        vm.prank(pauser);
        settler.pause();

        IFullSettler.OrderData memory orderData = _buildFillOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        vm.startPrank(solver);
        usdc.approve(address(settler), OUTPUT_AMOUNT);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        settler.fill(orderId, originData, "");
        vm.stopPrank();

        vm.prank(admin);
        settler.unpause();

        vm.prank(solver);
        settler.fill(orderId, originData, "");
    }

    // ============================================================================
    // ------------------------------- open() ------------------------------------
    // ============================================================================

    function test_open_reverts_when_paused() public {
        vm.prank(admin);
        settler.pause();

        OnchainCrossChainOrder memory order = _buildValidOrder();

        vm.startPrank(user);
        usdc.approve(address(settler), INPUT_AMOUNT);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        settler.open(order);
        vm.stopPrank();
    }

    function test_open_succeeds_after_unpause() public {
        vm.startPrank(admin);
        settler.pause();
        settler.unpause();
        vm.stopPrank();

        OnchainCrossChainOrder memory order = _buildValidOrder();

        vm.startPrank(user);
        usdc.approve(address(settler), INPUT_AMOUNT);
        settler.open(order);
        vm.stopPrank();
    }

    // ============================================================================
    // ------------------------------ openFor() ----------------------------------
    // ============================================================================

    function test_openFor_reverts_with_EnforcedPause_when_paused() public {
        vm.prank(admin);
        settler.pause();

        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        settler.openFor(
            GaslessCrossChainOrder({
                originSettler: address(0),
                user: address(0),
                nonce: 0,
                originChainId: 0,
                openDeadline: 0,
                fillDeadline: 0,
                orderDataType: bytes32(0),
                orderData: ""
            }),
            "",
            ""
        );
    }

    // ============================================================================
    // -------------------------------- fill() -----------------------------------
    // ============================================================================

    function test_fill_reverts_when_paused() public {
        vm.prank(admin);
        settler.pause();

        IFullSettler.OrderData memory orderData = _buildFillOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        vm.startPrank(solver);
        usdc.approve(address(settler), OUTPUT_AMOUNT);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        settler.fill(orderId, originData, "");
        vm.stopPrank();
    }

    function test_fill_succeeds_after_unpause() public {
        vm.startPrank(admin);
        settler.pause();
        settler.unpause();
        vm.stopPrank();

        IFullSettler.OrderData memory orderData = _buildFillOrderData();
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        vm.startPrank(solver);
        usdc.approve(address(settler), OUTPUT_AMOUNT);
        settler.fill(orderId, originData, "");
        vm.stopPrank();
    }

    // ============================================================================
    // -------------------- sendFundsToSettlementChain() -------------------------
    // ============================================================================

    function test_sendFundsToSettlementChain_reverts_when_paused() public {
        // Open an order first so there is escrowed balance to send
        OnchainCrossChainOrder memory order = _buildValidOrder();
        vm.startPrank(user);
        usdc.approve(address(settler), INPUT_AMOUNT);
        settler.open(order);
        vm.stopPrank();

        vm.prank(admin);
        settler.pause();

        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        vm.prank(admin);
        settler.sendFundsToSettlementChain(1, INPUT_AMOUNT, 0);
    }

    function test_sendFundsToSettlementChain_succeeds_after_unpause() public {
        // Open an order first so there is escrowed balance to send
        OnchainCrossChainOrder memory order = _buildValidOrder();
        vm.startPrank(user);
        usdc.approve(address(settler), INPUT_AMOUNT);
        settler.open(order);
        vm.stopPrank();

        vm.startPrank(admin);
        settler.pause();
        settler.unpause();
        vm.stopPrank();

        vm.prank(admin);
        settler.sendFundsToSettlementChain(1, INPUT_AMOUNT, 0);
        assertEq(settler.balanceEscrowed(), 0);
    }

    // ============================================================================
    // -------------------- Admin functions unaffected by pause ------------------
    // ============================================================================

    function test_admin_functions_work_when_paused() public {
        address newRouter = makeAddr("newRouter");
        bytes32 newSettler = bytes32(uint256(0xdead));

        vm.startPrank(admin);
        settler.pause();
        settler.setProtocolFeeBps(100);
        settler.setRouter(newRouter);
        settler.setDestinationSettler(999, newSettler);
        vm.stopPrank();

        assertEq(settler.protocolFeeBps(), 100);
        assertEq(settler.router(), newRouter);
        assertEq(settler.chainToDestinationSettler(999), newSettler);
    }

    // ============================================================================
    // -------------------------------- Helpers ----------------------------------
    // ============================================================================

    function _buildValidOrder() internal view returns (OnchainCrossChainOrder memory) {
        IFullSettler.InputOrderData memory inputOrderData = IFullSettler.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            inputAmountToSwapFrom: 0,
            poolFee: 0,
            swapDeadline: 0,
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: address(usdc),
            outputAmount: OUTPUT_AMOUNT,
            destinationChainId: DESTINATION_CHAIN_ID,
            recipient: recipient.toBytes32(),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: user
        });
        return OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 days),
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(inputOrderData)
        });
    }

    function _buildFillOrderData() internal view returns (IFullSettler.OrderData memory) {
        return IFullSettler.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 days),
            inputToken: address(usdc),
            inputAmount: INPUT_AMOUNT,
            outputToken: address(usdc),
            outputAmount: OUTPUT_AMOUNT,
            originChainId: 1,
            destinationChainId: block.chainid,
            recipient: recipient.toBytes32(),
            destinationSettler: address(settler).toBytes32(),
            subtensorData: "",
            refundTo: address(0),
            nonce: 0
        });
    }
}
