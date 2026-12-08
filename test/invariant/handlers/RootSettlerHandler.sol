// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";

import {RootSettler} from "../../../src/contracts/RootSettler.sol";
import {IRootSettler} from "../../../src/interfaces/IRootSettler.sol";
import {MockUSDC} from "../../mocks/MockUSDC.sol";

/// @title RootSettlerHandler
/// @notice Handler contract for invariant testing of RootSettler.
///         Exposes bounded actions that the fuzzer can call in random sequences.
contract RootSettlerHandler is Test {
    RootSettler public settler;
    MockUSDC public usdc;

    address public admin;
    address public proposer;
    address public disputer;

    uint256 public ghost_totalBondsDeposited;
    uint256 public ghost_totalBondsReturned;
    uint256 public ghost_totalTreasuryWithdrawn;
    uint256 public ghost_proposalCount;
    uint256 public ghost_lastBundleId;

    constructor(
        RootSettler settler_,
        MockUSDC usdc_,
        address admin_,
        address proposer_,
        address disputer_
    ) {
        settler = settler_;
        usdc = usdc_;
        admin = admin_;
        proposer = proposer_;
        disputer = disputer_;
    }

    // ============================================================================
    //                          Actions
    // ============================================================================

    /// @notice Propose a new root bundle (only when allowed by state).
    function propose(
        bytes32 repaymentRoot
    ) external {
        // Bound: non-zero root
        if (repaymentRoot == bytes32(0)) repaymentRoot = bytes32(uint256(1));

        uint256 currentBundleId = settler.bundleId();
        (,,, uint32 challengeEnd, IRootSettler.Dispute status) = settler.rootBundleProposals(currentBundleId);

        // Skip if challenge period hasn't ended or bundle is in dispute
        if (uint32(block.timestamp) <= challengeEnd && currentBundleId > 0) return;
        if (status == IRootSettler.Dispute.IN_DISPUTE) return;

        uint256 bondAmt = settler.bondAmount();

        // Ensure proposer has enough
        if (usdc.balanceOf(proposer) < bondAmt) {
            usdc.mint(proposer, bondAmt);
        }

        vm.prank(proposer);
        usdc.approve(address(settler), bondAmt);

        uint256[] memory supportedChains = settler.getSupportedChains();
        uint256[] memory initBlocks = new uint256[](supportedChains.length);
        uint256[] memory endBlocks = new uint256[](supportedChains.length);

        vm.prank(proposer);
        settler.proposeRootBundle(initBlocks, endBlocks, repaymentRoot, bytes32(0));

        ghost_totalBondsDeposited += bondAmt;
        ghost_proposalCount++;
        ghost_lastBundleId = settler.bundleId();
    }

    /// @notice Create a dispute on the current bundle (only during challenge period).
    function dispute(
        bytes32 disputeRoot
    ) external {
        if (disputeRoot == bytes32(0)) disputeRoot = bytes32(uint256(42));

        uint256 currentBundleId = settler.bundleId();
        if (currentBundleId == 0) return;

        (,,, uint32 challengeEnd, IRootSettler.Dispute status) = settler.rootBundleProposals(currentBundleId);

        // Can only dispute during challenge period and if not already disputed
        if (uint32(block.timestamp) > challengeEnd) return;
        if (status != IRootSettler.Dispute.NOT_DISPUTED) return;

        uint256 bondAmt = settler.bondAmount();
        if (usdc.balanceOf(disputer) < bondAmt) {
            usdc.mint(disputer, bondAmt);
        }

        vm.prank(disputer);
        usdc.approve(address(settler), bondAmt);

        IRootSettler.RootBundle memory rootBundle = IRootSettler.RootBundle({
            repaymentRoot: disputeRoot,
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            challengePeriodEndTimestamp: 0,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(disputer);
        settler.createDisputeRootBundle(rootBundle);

        ghost_totalBondsDeposited += bondAmt;
    }

    /// @notice Resolve a dispute with a correct bundle (admin only, only when IN_DISPUTE).
    function resolveDispute(
        bytes32 correctRoot
    ) external {
        if (correctRoot == bytes32(0)) correctRoot = bytes32(uint256(77));

        uint256 currentBundleId = settler.bundleId();
        if (currentBundleId == 0) return;

        (,,,, IRootSettler.Dispute status) = settler.rootBundleProposals(currentBundleId);
        if (status != IRootSettler.Dispute.IN_DISPUTE) return;

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            repaymentRoot: correctRoot,
            slowRelayRoot: bytes32(0),
            proposer: address(0),
            challengePeriodEndTimestamp: 0,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(correctBundle);
    }

    /// @notice Withdraw treasury funds (admin only, when treasury > 0).
    function withdraw() external {
        if (settler.treasuryAmount() == 0) return;

        uint256 amount = settler.treasuryAmount();
        address withdrawRecipient = makeAddr("withdrawRecipient");

        vm.prank(admin);
        settler.withdraw(withdrawRecipient);

        ghost_totalTreasuryWithdrawn += amount;
    }

    /// @notice Warp time forward to move past challenge periods.
    function warpTime(
        uint32 delta
    ) external {
        delta = uint32(bound(delta, 1, 4 hours));
        vm.warp(block.timestamp + delta);
    }

    /// @notice Set a new bond amount (admin only).
    function setBond(
        uint256 newBond
    ) external {
        newBond = bound(newBond, settler.MIN_BOND_AMOUNT(), settler.MAX_BOND_AMOUNT() - 1);

        vm.prank(admin);
        settler.setBond(newBond);
    }

    /// @notice Set a new liveness period (admin only).
    function setLiveness(
        uint32 newLiveness
    ) external {
        newLiveness = uint32(bound(newLiveness, settler.MIN_LIVENESS() + 1, settler.MAX_LIVENESS()));

        vm.prank(admin);
        settler.setLiveness(newLiveness);
    }
}
