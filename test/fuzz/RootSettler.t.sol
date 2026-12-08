// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {RootSettlerBase} from "../RootSettlerBase.t.sol";
import {IRootSettler} from "../../src/interfaces/IRootSettler.sol";

contract RootSettlerFuzzTest is RootSettlerBase {
    // ============================================================================
    //                          Fuzz: setBond
    // ============================================================================

    /// @notice Any bond amount below MIN_BOND_AMOUNT must revert.
    function testFuzz_setBond_revertsBelow_minBond(
        uint256 amount
    ) public {
        amount = bound(amount, 0, settler.MIN_BOND_AMOUNT() - 1);

        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.setBond(amount);
    }

    /// @notice Any bond amount >= MAX_BOND_AMOUNT must revert.
    function testFuzz_setBond_revertsAboveMax(
        uint256 amount
    ) public {
        amount = bound(amount, settler.MAX_BOND_AMOUNT(), type(uint128).max);

        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.setBond(amount);
    }

    /// @notice Any bond amount in [MIN_BOND_AMOUNT, MAX_BOND_AMOUNT) must succeed.
    function testFuzz_setBond_succeeds(
        uint256 amount
    ) public {
        amount = bound(amount, settler.MIN_BOND_AMOUNT(), settler.MAX_BOND_AMOUNT() - 1);

        vm.prank(admin);
        settler.setBond(amount);
        assertEq(settler.bondAmount(), amount);
    }

    // ============================================================================
    //                          Fuzz: setLiveness
    // ============================================================================

    /// @notice Any liveness <= MIN_LIVENESS must revert.
    function testFuzz_setLiveness_revertsTooLow(
        uint32 newLiveness
    ) public {
        newLiveness = uint32(bound(newLiveness, 0, settler.MIN_LIVENESS()));

        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.setLiveness(newLiveness);
    }

    /// @notice Any liveness > MAX_LIVENESS must revert.
    function testFuzz_setLiveness_revertsTooHigh(
        uint32 newLiveness
    ) public {
        newLiveness = uint32(bound(newLiveness, settler.MAX_LIVENESS() + 1, type(uint32).max));

        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.setLiveness(newLiveness);
    }

    /// @notice Any liveness in (MIN_LIVENESS, MAX_LIVENESS] must succeed.
    function testFuzz_setLiveness_succeeds(
        uint32 newLiveness
    ) public {
        newLiveness = uint32(bound(newLiveness, settler.MIN_LIVENESS() + 1, settler.MAX_LIVENESS()));

        vm.prank(admin);
        settler.setLiveness(newLiveness);
        assertEq(settler.liveness(), newLiveness);
    }

    // ============================================================================
    //                    Fuzz: proposeRootBundle bond return
    // ============================================================================

    /// @notice After a second proposal, the first proposer should get their bond back.
    function testFuzz_proposeReturnsBondToPreviousProposer(
        uint256 fuzzBond
    ) public {
        fuzzBond = bound(fuzzBond, settler.MIN_BOND_AMOUNT(), settler.MAX_BOND_AMOUNT() - 1);

        // Set the bond to fuzzBond
        vm.prank(admin);
        settler.setBond(fuzzBond);

        // Mint enough for both proposals
        usdc.mint(proposer, fuzzBond * 2);
        vm.prank(proposer);
        usdc.approve(address(settler), type(uint256).max);

        // First proposal
        bytes32 proposerRole = settler.PROPOSER_ROLE();
        vm.prank(admin);
        settler.grantRole(proposerRole, proposer);

        uint256[] memory initBlocks = new uint256[](supportedChains.length);
        uint256[] memory endBlocks = new uint256[](supportedChains.length);

        vm.prank(proposer);
        settler.proposeRootBundle(initBlocks, endBlocks, REWARDS_ROOT, bytes32(0));

        // Warp past challenge period
        vm.warp(block.timestamp + settler.liveness() + 1);

        uint256 balanceBefore = usdc.balanceOf(proposer);

        // Second proposal — should return bond to first proposer
        vm.prank(proposer);
        settler.proposeRootBundle(initBlocks, endBlocks, bytes32(uint256(42)), bytes32(0));

        uint256 balanceAfter = usdc.balanceOf(proposer);
        // Net effect: paid fuzzBond, received fuzzBond back => net = 0
        assertEq(balanceAfter, balanceBefore);
    }

    // ============================================================================
    //                Fuzz: claim with random invalid proofs
    // ============================================================================

    /// @notice Double-claiming for the same (bundleId, solver) must always revert,
    ///         regardless of the amount or proof used on the second attempt.
    function testFuzz_doubleClaim_reverts(
        uint256 secondAmount
    ) public {
        secondAmount = bound(secondAmount, 1, 1_000_000e6);

        // Create proposal and fund settler for claims
        _createProposalWithClaims(CLAIM_AMOUNT1);
        vm.warp(block.timestamp + settler.liveness() + 1);

        uint256 currentBundleId = settler.bundleId();

        // First claim succeeds
        settler.claim(CLAIM_AMOUNT1, currentBundleId, solver1, SOLVER1_PROOF);

        // Second claim must always revert regardless of amount
        vm.expectRevert(IRootSettler.RootSettler__AlreadyClaimed.selector);
        settler.claim(secondAmount, currentBundleId, solver1, SOLVER1_PROOF);
    }

    // ============================================================================
    //                Fuzz: dispute resolution derivation
    // ============================================================================

    /// @notice When correctBundle matches original root → DISPUTE_LOST (original wins).
    function testFuzz_resolveDispute_originalWins(
        bytes32 slowRelayRoot
    ) public {
        _createProposal();
        _createDispute();

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            repaymentRoot: REWARDS_ROOT, // matches original
            slowRelayRoot: slowRelayRoot,
            proposer: address(0),
            challengePeriodEndTimestamp: 0,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(correctBundle);

        (,,,, IRootSettler.Dispute status) = settler.rootBundleProposals(settler.bundleId());
        assertEq(uint8(status), uint8(IRootSettler.Dispute.DISPUTE_LOST));
    }

    /// @notice When correctBundle matches dispute root → DISPUTE_WON.
    function testFuzz_resolveDispute_disputeWins(
        bytes32 slowRelayRoot
    ) public {
        _createProposal();
        _createDispute();

        // The dispute bundle has repaymentRoot = bytes32(uint256(999))
        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: slowRelayRoot,
            proposer: address(0),
            challengePeriodEndTimestamp: 0,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(correctBundle);

        (,,,, IRootSettler.Dispute status) = settler.rootBundleProposals(settler.bundleId());
        assertEq(uint8(status), uint8(IRootSettler.Dispute.DISPUTE_WON));
    }

    /// @notice When correctBundle matches neither → BOTH_WRONG, bonds go to treasury.
    function testFuzz_resolveDispute_bothWrong(
        bytes32 newRoot
    ) public {
        // newRoot must not match original proposal root, dispute root, or be zero
        bytes32 proposalRoot = bytes32(uint256(888));
        vm.assume(newRoot != proposalRoot);
        vm.assume(newRoot != bytes32(uint256(999)));
        vm.assume(newRoot != bytes32(0));

        _createProposalWithRoot(proposalRoot, 0);
        _createDispute();

        uint256 bondBefore = settler.currentBondAmount();

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            repaymentRoot: newRoot,
            slowRelayRoot: bytes32(0),
            proposer: address(0),
            challengePeriodEndTimestamp: 0,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(correctBundle);

        (,,,, IRootSettler.Dispute status) = settler.rootBundleProposals(settler.bundleId());
        assertEq(uint8(status), uint8(IRootSettler.Dispute.BOTH_WRONG));
        assertEq(settler.currentBondAmount(), 0);
        assertEq(settler.treasuryAmount(), bondBefore);
    }

    // ============================================================================
    //                Fuzz: setSupportedChains
    // ============================================================================

    /// @notice Supported chains array must not be empty.
    function testFuzz_setSupportedChains(
        uint256 chainCount
    ) public {
        chainCount = bound(chainCount, 1, 20);
        uint256[] memory chains = new uint256[](chainCount);
        for (uint256 i = 0; i < chainCount; i++) {
            chains[i] = i + 1;
        }

        vm.prank(admin);
        settler.setSupportedChains(chains);

        uint256[] memory result = settler.getSupportedChains();
        assertEq(result.length, chainCount);
    }

    // ============================================================================
    //                Fuzz: withdraw
    // ============================================================================

    /// @notice Treasury withdraw sends the exact amount and zeroes the treasury.
    ///         Fuzz the bond amount used, which determines the treasury size after BOTH_WRONG.
    function testFuzz_withdraw(
        uint256 fuzzBond
    ) public {
        fuzzBond = bound(fuzzBond, settler.MIN_BOND_AMOUNT(), settler.MAX_BOND_AMOUNT() - 1);

        // Set bond to fuzzed value
        vm.prank(admin);
        settler.setBond(fuzzBond);

        // Mint enough for proposer and disputer
        usdc.mint(proposer, fuzzBond);
        usdc.mint(disputer, fuzzBond);
        vm.prank(proposer);
        usdc.approve(address(settler), type(uint256).max);
        vm.prank(disputer);
        usdc.approve(address(settler), type(uint256).max);

        // Create proposal and dispute
        _createProposalWithRoot(bytes32(uint256(888)), 0);
        _createDispute();

        // Both bonds are now held: currentBondAmount = 2 * fuzzBond
        uint256 expectedTreasury = settler.currentBondAmount();

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            repaymentRoot: bytes32(uint256(777)),
            slowRelayRoot: bytes32(0),
            proposer: address(0),
            challengePeriodEndTimestamp: 0,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(correctBundle);

        assertEq(settler.treasuryAmount(), expectedTreasury);

        address treasuryRecipient = makeAddr("treasuryRecipient");
        uint256 recipientBefore = usdc.balanceOf(treasuryRecipient);

        vm.prank(admin);
        settler.withdraw(treasuryRecipient);

        assertEq(usdc.balanceOf(treasuryRecipient), recipientBefore + expectedTreasury);
        assertEq(settler.treasuryAmount(), 0);
    }
}
