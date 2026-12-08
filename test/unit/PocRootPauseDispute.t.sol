// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {RootSettlerBase} from "../RootSettlerBase.t.sol";
import {IRootSettler} from "../../src/interfaces/IRootSettler.sol";

/// @notice PoC D-1: pausing blocks disputes but not the challenge clock. A wrong root that is live when
///         the pauser reacts becomes final and claimable after unpause, and the proposer can pull its
///         bond while paused, so it can never be slashed.
/// Run: forge test --match-path test/unit/PocRootPauseDispute.t.sol -vvv
contract PocRootPauseDisputeTest is RootSettlerBase {
    function test_poc_pauseDuringChallengeFinalizesWrongRoot() public {
        // 1. A wrong root is proposed (stands in for a buggy/compromised proposer) with funds to pay it.
        _createProposalWithClaims(CLAIM_AMOUNT1 + CLAIM_AMOUNT2);
        uint256 id = settler.bundleId();
        (,,, uint32 challengeEnd,) = settler.rootBundleProposals(id);
        assertEq(challengeEnd, uint32(block.timestamp) + settler.liveness(), "challenge window fixed at propose");

        // 2. Incident response: the pauser pauses inside the challenge window (as documented).
        vm.prank(admin); // admin holds PAUSER_ROLE from the constructor
        settler.pause();

        // 3. A watcher tries to dispute the wrong root during the window: impossible while paused.
        IRootSettler.RootBundle memory correct = _emptyBundle();
        correct.repaymentRoot = bytes32(uint256(999));
        vm.prank(disputer);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        settler.createDisputeRootBundle(correct);

        // 4. While paused, the proposer withdraws its bond (withdrawFunds is not pausable)...
        //    ...only once the window ends; the clock keeps running during the pause.
        vm.warp(uint256(challengeEnd) + 1);
        uint256 proposerBefore = usdc.balanceOf(proposer);
        vm.prank(proposer);
        settler.withdrawFunds(proposer);
        assertEq(usdc.balanceOf(proposer) - proposerBefore, bondAmount, "bond returned while paused, never slashable");

        // 5. Admin multisig unpauses. The window is over, so the root can no longer be disputed...
        vm.prank(admin);
        settler.unpause();
        vm.prank(disputer);
        vm.expectRevert(IRootSettler.RootSettler__ChallengePeriodEnded.selector);
        settler.createDisputeRootBundle(correct);

        // 6. ...and it pays out. Only choices: let the wrong root pay, or keep every claim frozen.
        vm.prank(solver1);
        settler.claim(solver1AmountToClaim, id, solver1, SOLVER1_PROOF);
        assertEq(usdc.balanceOf(solver1), solver1AmountToClaim, "wrong root finalized and paid");
    }
}
