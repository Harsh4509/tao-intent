// SPDX-License-Identifier: MIT
pragma solidity ^0.8.16;

import {OriginSettlerBase} from "../OriginSettlerBase.t.sol";
import {FullSettlerHandler} from "./handlers/FullSettlerHandler.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";

contract FullSettlerInvariantTest is OriginSettlerBase {
    FullSettlerHandler public handler;

    function setUp() public override {
        super.setUp();

        handler = new FullSettlerHandler(
            originSettler, inputToken, admin, user, recipient, DESTINATION_SETTLER, DESTINATION_CHAIN_ID
        );

        // Target only the handler
        targetContract(address(handler));
    }

    // ============================================================================
    //                    Invariant: Escrow Conservation
    // ============================================================================

    /// @notice The settler's token balance must always be >= balanceEscrowed + balanceInFees.
    ///         This ensures all accounted funds are backed by real tokens.
    function invariant_escrowConservation() public view {
        uint256 settlerBalance = inputToken.balanceOf(address(originSettler));
        uint256 accountedFor = originSettler.balanceEscrowed() + originSettler.balanceInFees();

        assertGe(settlerBalance, accountedFor, "Escrow conservation violated: balance < escrowed + fees");
    }

    // ============================================================================
    //                    Invariant: Fee Bounds
    // ============================================================================

    /// @notice protocolFeeBps must always be <= 10_000.
    function invariant_feeBounds() public view {
        assertLe(originSettler.protocolFeeBps(), 10_000, "protocolFeeBps exceeds 10_000");
    }

    // ============================================================================
    //                    Invariant: Escrowed Consistency
    // ============================================================================

    /// @notice balanceEscrowed must reflect deposits minus bridges minus refunds.
    ///         ghost_totalDeposited - ghost_totalFees - ghost_totalBridged - ghost_totalRefunded == balanceEscrowed
    function invariant_escrowedAccounting() public view {
        uint256 expectedEscrowed = handler.ghost_totalDeposited() - handler.ghost_totalFees()
            - handler.ghost_totalBridged() - handler.ghost_totalRefunded();

        assertEq(originSettler.balanceEscrowed(), expectedEscrowed, "Escrowed accounting mismatch");
    }

    // ============================================================================
    //                    Invariant: Fee Accounting
    // ============================================================================

    /// @notice balanceInFees must equal total fees collected minus fees refunded.
    function invariant_feeAccounting() public view {
        uint256 expectedFees = handler.ghost_totalFees() - handler.ghost_totalFeesRefunded();
        assertEq(originSettler.balanceInFees(), expectedFees, "Fee accounting mismatch");
    }

    // ============================================================================
    //                    Invariant: Token Balance Matches Accounting
    // ============================================================================

    /// @notice The actual token balance should exactly equal escrowed + fees
    ///         (since MockBridgeSettler just burns on bridge).
    function invariant_exactBalance() public view {
        uint256 settlerBalance = inputToken.balanceOf(address(originSettler));
        uint256 accountedFor = originSettler.balanceEscrowed() + originSettler.balanceInFees();

        assertEq(settlerBalance, accountedFor, "Token balance != escrowed + fees");
    }
}
