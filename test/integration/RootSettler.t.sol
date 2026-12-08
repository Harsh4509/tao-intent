// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IRootSettler} from "../../src/interfaces/IRootSettler.sol";
import {RootSettlerBase} from "../RootSettlerBase.t.sol";

contract RootSettlerIntegrationTest is RootSettlerBase {
    /* =================================================================================
                                    DISPUTE RESOLUTION FLOWS
       ================================================================================= */

    function testResolveDisputeDisputeIsCorrect() public {
        _createProposal();

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });
        assertEq(usdc.balanceOf(disputer), 10_000e6);
        assertEq(usdc.balanceOf(address(settler)), 1000e6);

        vm.prank(disputer);
        settler.createDisputeRootBundle(correctBundle);
        assertEq(usdc.balanceOf(address(settler)), 2000e6);

        vm.prank(admin);
        settler.resolveDispute(correctBundle);

        // Disputer doesn't get anything but once a new root bundle is proposed he will get back all his money back
        assertEq(usdc.balanceOf(disputer), 9000e6);

        uint256 bundleId = settler.bundleId();
        (bytes32 repaymentRoot,,,,) = settler.rootBundleProposals(bundleId);
        assertEq(repaymentRoot, bytes32(uint256(999)));
    }

    function testResolveDisputeDisputeIsCorrectDisputerMoneyBackOnNewBundle() public {
        _createProposal();

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });
        assertEq(usdc.balanceOf(disputer), 10_000e6);
        assertEq(usdc.balanceOf(address(settler)), 1000e6);

        vm.prank(disputer);
        settler.createDisputeRootBundle(correctBundle);
        assertEq(usdc.balanceOf(address(settler)), 2000e6);

        vm.prank(admin);
        settler.resolveDispute(correctBundle);

        assertEq(usdc.balanceOf(disputer), 9000e6);

        uint256 bundleId = settler.bundleId();
        (bytes32 repaymentRoot,,,,) = settler.rootBundleProposals(bundleId);
        assertEq(repaymentRoot, bytes32(uint256(999)));

        vm.warp(block.timestamp + 7201);
        _createProposal();

        assertEq(usdc.balanceOf(disputer), 11_000e6); // Started with 10k, paid 1k and won dispute so gets back 2k
    }

    function testResolveDisputeDisputeIsIncorrect() public {
        _createProposal();

        IRootSettler.RootBundle memory wrongBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(disputer);
        settler.createDisputeRootBundle(wrongBundle);

        // Pass a bundle matching the original proposal roots to indicate original wins
        IRootSettler.RootBundle memory originalBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: REWARDS_ROOT,
            slowRelayRoot: bytes32(0),
            proposer: address(0),
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(originalBundle);

        assertEq(usdc.balanceOf(proposer), 9000e6);
        assertEq(usdc.balanceOf(address(settler)), 2000e6);
    }

    function testResolveDisputeDisputeIsIncorrectProposerMoneyBackOnNewBundle() public {
        _createProposal();

        IRootSettler.RootBundle memory wrongBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(disputer);
        settler.createDisputeRootBundle(wrongBundle);

        IRootSettler.RootBundle memory originalBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: REWARDS_ROOT,
            slowRelayRoot: bytes32(0),
            proposer: address(0),
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(originalBundle);

        assertEq(usdc.balanceOf(proposer), 9000e6);
        assertEq(usdc.balanceOf(address(settler)), 2000e6);

        vm.warp(block.timestamp + 7201);
        _createProposal();

        assertEq(usdc.balanceOf(proposer), 10_000e6); // Gets back 2k from winning, but 1k used for new bond
        assertEq(usdc.balanceOf(disputer), 9000e6);
    }

    function testResolveDisputeBothWrong() public {
        _createProposalWithRoot(bytes32(uint256(888)), 0);
        _createDispute();

        uint256 currentBundleId = settler.bundleId();
        assertEq(usdc.balanceOf(address(settler)), 2000e6);

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            repaymentRoot: REWARDS_ROOT,
            slowRelayRoot: bytes32(0),
            proposer: admin,
            challengePeriodEndTimestamp: 0,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(correctBundle);

        assertEq(settler.treasuryAmount(), 2000e6);
        assertEq(settler.currentBondAmount(), 0);
        assertEq(settler.bundleId(), currentBundleId);

        (bytes32 root,,,, IRootSettler.Dispute status) = settler.rootBundleProposals(currentBundleId);
        assertEq(root, REWARDS_ROOT);
        assertEq(uint256(status), uint256(IRootSettler.Dispute.BOTH_WRONG));

        // Solvers can claim immediately after liquidity is accounted
        usdc.mint(address(settler), 30e6);
        vm.startPrank(admin);
        settler.grantRole(settler.FUNDS_RECEIVED_CALLER(), admin);
        settler.fundsReceived(block.chainid, currentBundleId, block.timestamp, 30e6, 0);
        vm.stopPrank();
        settler.claim(solver1AmountToClaim, currentBundleId, solver1, SOLVER1_PROOF);
        assertEq(usdc.balanceOf(solver1), solver1AmountToClaim);
    }

    function testWithdraw() public {
        _createProposalWithRoot(bytes32(uint256(888)), 0);
        _createDispute();

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            repaymentRoot: REWARDS_ROOT,
            slowRelayRoot: bytes32(0),
            proposer: admin,
            challengePeriodEndTimestamp: 0,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(correctBundle);

        assertEq(settler.treasuryAmount(), 2000e6);

        address treasury = makeAddr("treasury");
        vm.prank(admin);
        vm.expectEmit(true, true, true, true);
        emit IRootSettler.Withdrawn(treasury, 2000e6);
        settler.withdraw(treasury);

        assertEq(settler.treasuryAmount(), 0);
        assertEq(usdc.balanceOf(treasury), 2000e6);
    }

    /* =================================================================================
                                    CLAIM FLOWS
       ================================================================================= */

    function testClaimSuccess() public {
        _createProposalWithClaims(CLAIM_AMOUNT1 + CLAIM_AMOUNT2);
        vm.warp(block.timestamp + 7201);

        vm.prank(solver1);
        settler.claim(solver1AmountToClaim, settler.bundleId(), solver1, SOLVER1_PROOF);

        assertEq(usdc.balanceOf(solver1), solver1AmountToClaim);
        assertTrue(settler.claims(1, solver1));
    }

    function testClaimButProposerNotRefunded() public {
        _createProposalWithClaims(CLAIM_AMOUNT1 + CLAIM_AMOUNT2);
        vm.warp(block.timestamp + 7201);

        uint256 bundleId = settler.bundleId();

        settler.claim(solver1AmountToClaim, bundleId, solver1, SOLVER1_PROOF);
        assertEq(usdc.balanceOf(proposer), 9000e6);

        settler.claim(solver2AmountToClaim, bundleId, solver2, SOLVER2_PROOF);

        assertEq(usdc.balanceOf(proposer), 9000e6);
        assertEq(usdc.balanceOf(address(settler)), 1000e6);
    }

    function testClaimButProposerRefundedOnNewRootBundle() public {
        _createProposalWithClaims(CLAIM_AMOUNT1 + CLAIM_AMOUNT2);
        vm.warp(block.timestamp + 7201);

        uint256 bundleId = settler.bundleId();

        settler.claim(solver1AmountToClaim, bundleId, solver1, SOLVER1_PROOF);
        assertEq(usdc.balanceOf(proposer), 9000e6);

        settler.claim(solver2AmountToClaim, bundleId, solver2, SOLVER2_PROOF);

        assertEq(usdc.balanceOf(proposer), 9000e6);
        assertEq(usdc.balanceOf(address(settler)), 1000e6);

        _createProposal();
        vm.warp(block.timestamp + 7201);

        assertEq(usdc.balanceOf(proposer), 9000e6);
        assertEq(usdc.balanceOf(address(settler)), 1000e6);
    }

    function testRevertExecuteDoubleClaim() public {
        _createProposalWithClaims(CLAIM_AMOUNT1 + CLAIM_AMOUNT2);
        vm.warp(block.timestamp + 7201);
        uint256 bundleId = settler.bundleId();
        settler.claim(solver1AmountToClaim, bundleId, solver1, SOLVER1_PROOF);

        vm.expectRevert(IRootSettler.RootSettler__AlreadyClaimed.selector);
        settler.claim(solver1AmountToClaim, bundleId, solver1, SOLVER1_PROOF);
    }

    function testClaimIntermediateClaimNoRefund() public {
        _createProposalWithClaims(CLAIM_AMOUNT1 + CLAIM_AMOUNT2);
        vm.warp(block.timestamp + 7201);

        uint256 bundleId = settler.bundleId();

        vm.prank(solver1);
        settler.claim(CLAIM_AMOUNT1, bundleId, solver1, SOLVER1_PROOF);

        assertEq(usdc.balanceOf(proposer), 9000e6);
        assertEq(usdc.balanceOf(address(settler)), 1000e6 + CLAIM_AMOUNT2);
    }

    function testRevertClaimWhenBundleInDispute() public {
        _createProposal();
        _createDispute();

        vm.warp(block.timestamp + 7201);

        uint256 bundleId = settler.bundleId();
        vm.expectRevert(IRootSettler.RootSettler__BundleInDispute.selector);
        settler.claim(solver1AmountToClaim, bundleId, solver1, SOLVER1_PROOF);
    }

    /* =================================================================================
                                    PROPOSAL FLOW TESTS
       ================================================================================= */

    function testCantProposeTwoRootBundlesIfChallengeTimeNotExpired() public {
        _createProposal();

        uint256[] memory initBlocks = new uint256[](supportedChains.length);
        uint256[] memory endBlocks = new uint256[](supportedChains.length);

        vm.prank(proposer);
        vm.expectRevert(IRootSettler.RootSettler__ChallengePeriodNotEnded.selector);
        settler.proposeRootBundle(initBlocks, endBlocks, REWARDS_ROOT, bytes32(0));
    }

    function testRevertProposeWhenBundleInDispute() public {
        _createProposal();
        _createDispute();

        vm.warp(block.timestamp + 7201);

        uint256[] memory initBlocks = new uint256[](supportedChains.length);
        uint256[] memory endBlocks = new uint256[](supportedChains.length);

        vm.prank(proposer);
        vm.expectRevert(IRootSettler.RootSettler__BundleInDispute.selector);
        settler.proposeRootBundle(initBlocks, endBlocks, REWARDS_ROOT, bytes32(0));
    }
}
