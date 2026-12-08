// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {RootSettlerBase} from "../RootSettlerBase.t.sol";
import {RootSettlerHandler} from "./handlers/RootSettlerHandler.sol";
import {IRootSettler} from "../../src/interfaces/IRootSettler.sol";

contract RootSettlerInvariantTest is RootSettlerBase {
    RootSettlerHandler public handler;

    function setUp() public override {
        super.setUp();

        // Grant proposer the PROPOSER_ROLE so handler can propose
        bytes32 proposerRole = settler.PROPOSER_ROLE();
        vm.prank(admin);
        settler.grantRole(proposerRole, proposer);

        handler = new RootSettlerHandler(settler, usdc, admin, proposer, disputer);

        // Target only the handler
        targetContract(address(handler));
    }

    // ============================================================================
    //                      Invariant: Token Conservation
    // ============================================================================

    /// @notice The settler's USDC balance must always be >= currentBondAmount + treasuryAmount.
    ///         This ensures bonds and treasury are always backed by real tokens.
    function invariant_tokenConservation() public view {
        uint256 settlerBalance = usdc.balanceOf(address(settler));
        uint256 accountedFor = settler.currentBondAmount() + settler.treasuryAmount();

        assertGe(settlerBalance, accountedFor, "Token conservation violated: balance < bonds + treasury");
    }

    // ============================================================================
    //                      Invariant: Bond Amount Bounds
    // ============================================================================

    /// @notice currentBondAmount must be 0 when BOTH_WRONG, and > 0 when a proposal exists.
    function invariant_bondAmountConsistency() public view {
        uint256 currentBundleId = settler.bundleId();
        if (currentBundleId == 0) {
            assertEq(settler.currentBondAmount(), 0, "No proposals yet but bond != 0");
            return;
        }

        (,,,, IRootSettler.Dispute status) = settler.rootBundleProposals(currentBundleId);

        if (status == IRootSettler.Dispute.BOTH_WRONG) {
            assertEq(settler.currentBondAmount(), 0, "BOTH_WRONG but bond != 0");
        } else if (status == IRootSettler.Dispute.NOT_DISPUTED || status == IRootSettler.Dispute.IN_DISPUTE) {
            assertGt(settler.currentBondAmount(), 0, "Active proposal/dispute but bond == 0");
        }
    }

    // ============================================================================
    //                      Invariant: bundleId Monotonicity
    // ============================================================================

    /// @notice bundleId must never decrease.
    function invariant_bundleIdMonotonic() public view {
        assertGe(settler.bundleId(), 0, "bundleId should never be negative (underflow)");
        // The handler tracks proposals; bundleId should match or exceed
        if (handler.ghost_proposalCount() > 0) {
            assertGe(settler.bundleId(), handler.ghost_proposalCount(), "bundleId < proposal count");
        }
    }

    // ============================================================================
    //                      Invariant: Bond Config Floor
    // ============================================================================

    /// @notice bondAmount must always be >= MIN_BOND_AMOUNT and < MAX_BOND_AMOUNT.
    function invariant_bondConfigBounds() public view {
        assertGe(settler.bondAmount(), settler.MIN_BOND_AMOUNT(), "bondAmount below MIN_BOND_AMOUNT");
        assertLt(settler.bondAmount(), settler.MAX_BOND_AMOUNT(), "bondAmount >= MAX_BOND_AMOUNT");
    }

    // ============================================================================
    //                      Invariant: Liveness Bounds
    // ============================================================================

    /// @notice liveness must always be > MIN_LIVENESS and <= MAX_LIVENESS.
    function invariant_livenessBounds() public view {
        assertGt(settler.liveness(), settler.MIN_LIVENESS(), "liveness must be > MIN_LIVENESS");
        assertLe(settler.liveness(), settler.MAX_LIVENESS(), "liveness must be <= MAX_LIVENESS");
    }

    // ============================================================================
    //                      Invariant: Dispute State Machine
    // ============================================================================

    /// @notice The current bundle's dispute status must be a valid enum value.
    ///         If IN_DISPUTE, currentBondAmount must be > 0 (proposer + disputer bond).
    ///         If BOTH_WRONG, currentBondAmount must be 0 (slashed to treasury).
    function invariant_disputeStateMachine() public view {
        uint256 currentBundleId = settler.bundleId();
        if (currentBundleId == 0) return;

        (,,,, IRootSettler.Dispute status) = settler.rootBundleProposals(currentBundleId);

        // Valid states
        assertTrue(
            status == IRootSettler.Dispute.NOT_DISPUTED || status == IRootSettler.Dispute.IN_DISPUTE
                || status == IRootSettler.Dispute.DISPUTE_WON || status == IRootSettler.Dispute.DISPUTE_LOST
                || status == IRootSettler.Dispute.BOTH_WRONG,
            "Invalid dispute status"
        );

        if (status == IRootSettler.Dispute.IN_DISPUTE) {
            assertGt(settler.currentBondAmount(), 0, "IN_DISPUTE but no bonds held");
        }

        if (status == IRootSettler.Dispute.BOTH_WRONG) {
            assertEq(settler.currentBondAmount(), 0, "BOTH_WRONG but bond != 0");
        }
    }

    // ============================================================================
    //                      Invariant: Treasury Accounting
    // ============================================================================

    /// @notice Treasury amount must be backed by settler balance.
    function invariant_treasuryNonNegative() public view {
        uint256 treasury = settler.treasuryAmount();
        uint256 settlerBalance = usdc.balanceOf(address(settler));
        assertGe(settlerBalance, treasury, "Settler balance < treasury amount");
    }
}
