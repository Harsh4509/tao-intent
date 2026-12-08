// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/console2.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

import {FullSettler} from "../../../src/contracts/FullSettler.sol";
import {OnchainCrossChainOrder} from "../../../src/interfaces/external/ERC7683.sol";
import {IFullSettler} from "../../../src/interfaces/IFullSettler.sol";
import {SettlerCommonLib} from "../../../src/libraries/SettlerCommonLib.sol";
import {ForkTestBase} from "../ForkTestBase.sol";

/// @dev Shared pause/refund/fill fork tests across origin and destination.
abstract contract PauseIntentForkSuite is ForkTestBase {
    using SettlerCommonLib for IFullSettler.OrderData;

    uint256 internal constant OPEN_AMOUNT = 10e6;

    FullSettler internal originSettler;
    FullSettler internal destinationSettler;

    function setUp() public virtual {
        setUpForkSuite();
        _initOriginAndDestForks();
        _requireOperationalRoles(originConfig.operationalRoles);

        originSettler = FullSettler(payable(originConfig.fullSettler));
        destinationSettler = FullSettler(payable(destConfig.fullSettler));
    }

    function testFork_PauserRoleGranted() public {
        _requirePauserRole(originConfig.operationalRoles);
        _requirePauserRole(destConfig.operationalRoles);

        _selectOriginFork();
        (bool originSupported, bytes32 originPauserRole) = _deployedPauserRole(originSettler);
        if (!originSupported) {
            console2.log("SKIP: origin settler predates PAUSER_ROLE", address(originSettler));
            return;
        }
        assertEq(originPauserRole, keccak256("PAUSER_ROLE"), "unexpected origin PAUSER_ROLE value");
        assertTrue(
            originSettler.hasRole(originPauserRole, originConfig.operationalRoles.pauser),
            "origin pauser missing PAUSER_ROLE"
        );

        _selectDestFork();
        (bool destSupported, bytes32 destPauserRole) = _deployedPauserRole(destinationSettler);
        if (!destSupported) {
            console2.log("SKIP: destination settler predates PAUSER_ROLE", address(destinationSettler));
            return;
        }
        assertEq(destPauserRole, keccak256("PAUSER_ROLE"), "unexpected destination PAUSER_ROLE value");
        assertTrue(
            destinationSettler.hasRole(destPauserRole, destConfig.operationalRoles.pauser),
            "destination pauser missing PAUSER_ROLE"
        );
    }

    /// @dev The configured pauser can halt the destination settler but never resume it.
    function testFork_ConfiguredPauser_CanPause_CannotUnpause() public {
        _requirePauserRole(destConfig.operationalRoles);

        _selectDestFork();
        (bool supported,) = _deployedPauserRole(destinationSettler);
        if (!supported) {
            console2.log("SKIP: destination settler predates PAUSER_ROLE", address(destinationSettler));
            return;
        }
        address pauser = destConfig.operationalRoles.pauser;
        if (pauser == destConfig.defaultAdmin) {
            address dedicated = makeAddr("dedicatedPauser");
            bytes32 pauserRole = destinationSettler.PAUSER_ROLE();
            vm.prank(destConfig.defaultAdmin);
            destinationSettler.grantRole(pauserRole, dedicated);
            pauser = dedicated;
        }
        // Read before pranking; an external call here would consume the prank.
        bytes32 adminRole = destinationSettler.DEFAULT_ADMIN_ROLE();

        vm.prank(pauser);
        destinationSettler.pause();
        assertTrue(destinationSettler.paused(), "destination should be paused by the configured pauser");

        vm.prank(pauser);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, pauser, adminRole)
        );
        destinationSettler.unpause();
        assertTrue(destinationSettler.paused(), "pauser must not be able to unpause");

        vm.prank(destConfig.defaultAdmin);
        destinationSettler.unpause();
        assertFalse(destinationSettler.paused(), "admin should be able to unpause");
    }

    function testFork_DestinationPaused_FillFails_RefundWhilePaused() public {
        address user = originConfig.defaultAdmin;
        _fundUserOnOrigin(user, OPEN_AMOUNT);
        uint32 fillDeadline = _originFillDeadline(1 hours);

        (bytes32 orderId, IFullSettler.OrderData memory orderData) = _openIntentWithDeadline(user, fillDeadline);

        uint256 userBalanceBeforeRefund = IERC20(originConfig.usdcAddress).balanceOf(user);

        _selectDestFork();
        vm.prank(destConfig.defaultAdmin);
        destinationSettler.pause();

        address solver = originConfig.operationalRoles.solver;
        _fundToken(destConfig.usdcAddress, solver, OPEN_AMOUNT);
        vm.startPrank(solver);
        IERC20(destConfig.usdcAddress).approve(address(destinationSettler), OPEN_AMOUNT);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        destinationSettler.fill(orderId, abi.encode(orderData), "");
        vm.stopPrank();

        _selectOriginFork();
        vm.warp(fillDeadline + 1);

        _selectDestFork();
        assertTrue(destinationSettler.paused(), "destination should remain paused");

        _selectOriginFork();
        vm.prank(originConfig.operationalRoles.refunder);
        originSettler.refund(orderData);

        assertEq(IERC20(originConfig.usdcAddress).balanceOf(user), userBalanceBeforeRefund + OPEN_AMOUNT);
        assertEq(uint256(originSettler.orderStatus(orderId)), uint256(IFullSettler.OrderStatus.Refunded));
    }

    function testFork_DestinationPaused_FillFails_ThenUnpauseFillSucceeds() public {
        address user = originConfig.defaultAdmin;
        _fundUserOnOrigin(user, OPEN_AMOUNT);
        uint32 fillDeadline = _originFillDeadline(1 days);

        (bytes32 orderId, IFullSettler.OrderData memory orderData) = _openIntentWithDeadline(user, fillDeadline);

        _selectDestFork();
        vm.prank(destConfig.defaultAdmin);
        destinationSettler.pause();

        address solver = originConfig.operationalRoles.solver;
        _fundToken(destConfig.usdcAddress, solver, OPEN_AMOUNT);
        vm.startPrank(solver);
        IERC20(destConfig.usdcAddress).approve(address(destinationSettler), OPEN_AMOUNT);
        vm.expectRevert(abi.encodeWithSelector(Pausable.EnforcedPause.selector));
        destinationSettler.fill(orderId, abi.encode(orderData), "");
        vm.stopPrank();

        vm.prank(destConfig.defaultAdmin);
        destinationSettler.unpause();
        assertFalse(destinationSettler.paused(), "destination should be unpaused");

        uint256 recipientBefore = IERC20(destConfig.usdcAddress).balanceOf(user);
        _attemptFill(orderData);
        assertEq(IERC20(destConfig.usdcAddress).balanceOf(user), recipientBefore + OPEN_AMOUNT);
        assertTrue(destinationSettler.fillRecords(orderId) != bytes32(0), "fill record should be set");
    }

    function testFork_OriginPaused_FillSucceeds() public {
        address user = originConfig.defaultAdmin;
        address recipient = 0xA6cc9397d29b631b69782e5F7fB9801224C8FA90;
        _fundUserOnOrigin(user, OPEN_AMOUNT);
        uint32 fillDeadline = _originFillDeadline(1 days);

        _ensureDestinationSettler(originSettler, originConfig, destConfig);

        IFullSettler.InputOrderData memory inputOrderData =
            _buildInputOrderData(originConfig, user, OPEN_AMOUNT, forkEnv.destChainId, destConfig.usdcAddress, "");
        inputOrderData.recipient = bytes32(uint256(uint160(recipient)));

        vm.startPrank(user);
        IERC20(originConfig.usdcAddress).approve(address(originSettler), OPEN_AMOUNT);
        originSettler.open(
            OnchainCrossChainOrder({
                fillDeadline: fillDeadline,
                orderDataType: originSettler.ONCHAIN_ORDER_DATA_TYPEHASH(),
                orderData: abi.encode(inputOrderData)
            })
        );
        vm.stopPrank();

        uint256 nonce = originSettler.orderNonce();
        IFullSettler.OrderData memory orderData =
            _buildFillOrderData(originConfig, destConfig, user, recipient, OPEN_AMOUNT, nonce);
        orderData.fillDeadline = fillDeadline;
        orderData.recipient = bytes32(uint256(uint160(recipient)));

        vm.prank(originConfig.defaultAdmin);
        originSettler.pause();
        assertTrue(originSettler.paused());

        _selectDestFork();
        uint256 recipientBefore = IERC20(destConfig.usdcAddress).balanceOf(recipient);
        _attemptFill(orderData);
        assertEq(IERC20(destConfig.usdcAddress).balanceOf(recipient), recipientBefore + OPEN_AMOUNT);
    }

    /// @dev Settlers deployed before `PAUSER_ROLE` existed do not expose the getter, so the assertion
    ///      self-activates once the new bytecode is live. Reports absence through the return value
    ///      rather than `vm.skip`: that cheatcode unwinds via a revert and is only safe from `setUp`
    ///      or as a test's first statement. Reverting through it after `_selectOriginFork`/
    ///      `_selectDestFork` desyncs revm's journal and aborts the whole run with a
    ///      `checkpoint_revert` panic (foundry 1.3.0). Callers return early instead.
    function _deployedPauserRole(
        FullSettler settler
    ) internal view returns (bool supported, bytes32 pauserRole) {
        (bool ok, bytes memory data) = address(settler).staticcall(abi.encodeWithSignature("PAUSER_ROLE()"));
        if (!ok || data.length != 32) return (false, bytes32(0));
        return (true, abi.decode(data, (bytes32)));
    }

    function _fundUserOnOrigin(
        address user,
        uint256 amount
    ) internal {
        _selectOriginFork();
        vm.deal(user, 1 ether);
        _fundToken(originConfig.usdcAddress, user, amount);
    }

    function _originFillDeadline(
        uint32 offset
    ) internal returns (uint32) {
        _selectOriginFork();
        return uint32(block.timestamp + offset);
    }

    function _openIntentWithDeadline(
        address user,
        uint32 fillDeadline
    ) internal returns (bytes32 orderId, IFullSettler.OrderData memory orderData) {
        _selectOriginFork();
        (orderId, orderData) =
            _openCrossChainIntent(originSettler, originConfig, destConfig, user, OPEN_AMOUNT, fillDeadline);
    }

    function _attemptFill(
        IFullSettler.OrderData memory orderData
    ) internal {
        _selectDestFork();
        address solver = originConfig.operationalRoles.solver;
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        _fundToken(destConfig.usdcAddress, solver, OPEN_AMOUNT);
        vm.startPrank(solver);
        IERC20(destConfig.usdcAddress).approve(address(destinationSettler), OPEN_AMOUNT);
        destinationSettler.fill(orderId, originData, "");
        vm.stopPrank();
    }
}
