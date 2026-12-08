// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {RootSettler} from "../../../src/contracts/RootSettler.sol";
import {IRootSettler} from "../../../src/interfaces/IRootSettler.sol";
import {ForkTestBase} from "../ForkTestBase.sol";

/// @dev Shared RootSettler dispute lifecycle fork tests on the settlement/root chain.
abstract contract RootSettlerDisputeForkSuite is ForkTestBase {
    address internal constant DISPUTER = 0xd152000000000000000000000000000000000001;

    bytes32 internal constant PROPOSED_ROOT = bytes32(uint256(0xAAA));
    bytes32 internal constant DISPUTE_ROOT = bytes32(uint256(0xBBB));
    bytes32 internal constant CORRECT_THIRD_ROOT = bytes32(uint256(777));

    RootSettler internal settler;
    IERC20 internal bondToken;
    uint256 internal bondAmount;

    function setUp() public virtual {
        setUpForkSuite();
        string memory rootRpc = _requireEnv(forkEnv.rootRpcEnv);
        rootForkId = vm.createFork(rootRpc);
        _selectRootFork();
        _requireRootOperationalRoles(rootConfig.operationalRoles);

        settler = RootSettler(rootConfig.rootSettlerAddress);
        bondToken = IERC20(address(settler.i_bondToken()));
        bondAmount = settler.bondAmount();
    }

    function testFork_RootSettlerOperationalRolesGranted() public view {
        assertTrue(
            settler.hasRole(settler.PROPOSER_ROLE(), rootConfig.operationalRoles.proposer),
            "proposer missing PROPOSER_ROLE"
        );
        assertTrue(
            settler.hasRole(settler.DISPUTE_RESOLVER_ROLE(), rootConfig.operationalRoles.disputeResolver),
            "disputeResolver missing DISPUTE_RESOLVER_ROLE"
        );
    }

    function testFork_ValidDisputeResolved_DisputeWon() public {
        address disputer = DISPUTER;

        uint256 treasuryBefore = settler.treasuryAmount();

        _proposeRoot(PROPOSED_ROOT);
        assertEq(settler.currentBondAmount(), bondAmount);

        _fundDisputer();
        uint256 disputerBeforeDispute = bondToken.balanceOf(disputer);
        _createDispute(DISPUTE_ROOT);

        assertEq(bondToken.balanceOf(disputer), disputerBeforeDispute - bondAmount);
        assertEq(settler.currentBondAmount(), bondAmount * 2);
        assertEq(settler.treasuryAmount(), treasuryBefore);

        vm.prank(rootConfig.operationalRoles.disputeResolver);
        settler.resolveDispute(_rootBundle(DISPUTE_ROOT, disputer));

        assertEq(settler.currentBondAmount(), bondAmount * 2);
        (bytes32 activeRoot,,,, IRootSettler.Dispute status) = settler.rootBundleProposals(settler.bundleId());
        assertEq(activeRoot, DISPUTE_ROOT);
        assertEq(uint256(status), uint256(IRootSettler.Dispute.DISPUTE_WON));

        vm.warp(block.timestamp + settler.liveness() + 1);
        uint256 disputerBeforeNextPropose = bondToken.balanceOf(disputer);
        _proposeRoot(bytes32(uint256(0xCCC)));

        assertEq(bondToken.balanceOf(disputer), disputerBeforeNextPropose + bondAmount * 2);
    }

    function testFork_WrongRootWrongDispute_ResolvedWithCorrectRoot_BothWrong() public {
        address disputer = DISPUTER;
        uint256 treasuryBefore = settler.treasuryAmount();

        _proposeRoot(bytes32(uint256(888)));

        _fundDisputer();
        uint256 disputerBeforeDispute = bondToken.balanceOf(disputer);
        _createDispute(bytes32(uint256(999)));

        assertEq(bondToken.balanceOf(disputer), disputerBeforeDispute - bondAmount);
        assertEq(settler.currentBondAmount(), bondAmount * 2);

        vm.prank(rootConfig.operationalRoles.disputeResolver);
        settler.resolveDispute(_rootBundle(CORRECT_THIRD_ROOT, rootConfig.defaultAdmin));

        assertEq(settler.treasuryAmount(), treasuryBefore + bondAmount * 2);
        assertEq(settler.currentBondAmount(), 0);

        (bytes32 activeRoot,,,, IRootSettler.Dispute status) = settler.rootBundleProposals(settler.bundleId());
        assertEq(activeRoot, CORRECT_THIRD_ROOT);
        assertEq(uint256(status), uint256(IRootSettler.Dispute.BOTH_WRONG));
    }

    function _rootBundle(
        bytes32 repaymentRoot,
        address proposer
    ) internal pure returns (IRootSettler.RootBundle memory) {
        return IRootSettler.RootBundle({
            repaymentRoot: repaymentRoot,
            slowRelayRoot: bytes32(0),
            proposer: proposer,
            challengePeriodEndTimestamp: 0,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });
    }

    function _prepareProposableState() internal returns (uint256 supportedChainCount) {
        uint256 currentId = settler.bundleId();
        if (currentId == 0) {
            return settler.getSupportedChains().length;
        }

        (,,, uint32 challengeEnd, IRootSettler.Dispute disputeStatus) = settler.rootBundleProposals(currentId);

        if (disputeStatus == IRootSettler.Dispute.IN_DISPUTE) {
            (bytes32 disputeRoot,,,,) = settler.disputeRootBundle();
            vm.prank(rootConfig.operationalRoles.disputeResolver);
            settler.resolveDispute(_rootBundle(disputeRoot, DISPUTER));
        }

        if (challengeEnd != 0 && block.timestamp <= challengeEnd) {
            vm.warp(challengeEnd + 1);
        }

        return settler.getSupportedChains().length;
    }

    function _proposeRoot(
        bytes32 repaymentRoot
    ) internal returns (uint256 newBundleId) {
        uint256 chainCount = _prepareProposableState();
        uint256[] memory initBlocks = new uint256[](chainCount);
        uint256[] memory endBlocks = new uint256[](chainCount);

        address proposer = rootConfig.operationalRoles.proposer;
        _fundToken(address(bondToken), proposer, bondAmount * 3);
        vm.startPrank(proposer);
        bondToken.approve(address(settler), type(uint256).max);
        settler.proposeRootBundle(initBlocks, endBlocks, repaymentRoot, bytes32(0));
        vm.stopPrank();

        newBundleId = settler.bundleId();
    }

    function _createDispute(
        bytes32 disputeRoot
    ) internal {
        vm.prank(DISPUTER);
        settler.createDisputeRootBundle(_rootBundle(disputeRoot, DISPUTER));
    }

    function _fundDisputer() internal {
        _fundToken(address(bondToken), DISPUTER, bondAmount * 3);
        vm.prank(DISPUTER);
        bondToken.approve(address(settler), type(uint256).max);
    }
}
