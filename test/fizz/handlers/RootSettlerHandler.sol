// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "../Base.sol";
import {Properties} from "../Properties.sol";
import {IRootSettler} from "../../../src/interfaces/IRootSettler.sol";

/// @notice Handles the interaction with RootSettler
abstract contract RootSettlerHandler is Properties {
    function rootSettler_proposeRootBundle_clamped(
        uint256 claimAmount
    ) public {
        if (usdc.balanceOf(actor) < rootSettler.bondAmount()) return;
        (,,, uint32 challengeEnd, IRootSettler.Dispute status) = rootSettler.rootBundleProposals(rootSettler.bundleId());
        if (status == IRootSettler.Dispute.IN_DISPUTE) return;
        if (uint32(block.timestamp) <= challengeEnd) skipTime(uint256(rootSettler.liveness()) + 1);

        claimAmount = clampBetween(claimAmount, 1, 1000e6);
        bytes32 root = _repaymentLeaf(actor, claimAmount);
        uint256 covered = rootSettler.totalAvailablePayment();
        if (covered < claimAmount) {
            uint256 missing = claimAmount - covered;
            uint256 idle = rootSettler.unaccountedBalance();
            if (idle < missing) usdc.mint(address(rootSettler), missing - idle);
            vm.prank(admin);
            rootSettler.accountOrphanFunds(
                keccak256(abi.encode(actor, claimAmount, block.timestamp)),
                block.chainid,
                rootSettler.bundleId(),
                block.timestamp,
                missing,
                0,
                missing
            );
        }

        uint256 chainCount = rootSettler.getSupportedChains().length;
        uint256[] memory initBlocks = new uint256[](chainCount);
        uint256[] memory endBlocks = new uint256[](chainCount);
        rootSettler_proposeRootBundle(initBlocks, endBlocks, root, bytes32(0));
        proposedClaimAmount = claimAmount;
        proposedRecipient = actor;
    }

    function rootSettler_createDisputeRootBundle_clamped(
        uint256 salt
    ) public {
        if (usdc.balanceOf(actor) < rootSettler.bondAmount()) return;
        (bytes32 repaymentRoot,,, uint32 challengeEnd, IRootSettler.Dispute status) =
            rootSettler.rootBundleProposals(rootSettler.bundleId());
        if (status != IRootSettler.Dispute.NOT_DISPUTED) return;
        if (repaymentRoot == bytes32(0) || uint32(block.timestamp) > challengeEnd) return;
        bytes32 nextRoot = keccak256(abi.encode(repaymentRoot, salt, actor));
        if (nextRoot == bytes32(0) || nextRoot == repaymentRoot) nextRoot = keccak256(abi.encode(salt, actor));
        rootSettler_createDisputeRootBundle(
            IRootSettler.RootBundle({
                repaymentRoot: nextRoot,
                slowRelayRoot: bytes32(uint256(salt)),
                proposer: actor,
                challengePeriodEndTimestamp: 0,
                disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
            })
        );
    }

    function rootSettler_resolveDispute_clamped(
        uint8 which
    ) public {
        (bytes32 original, bytes32 slow,,, IRootSettler.Dispute status) =
            rootSettler.rootBundleProposals(rootSettler.bundleId());
        if (status != IRootSettler.Dispute.IN_DISPUTE) return;
        (bytes32 disputedRoot,,,,) = rootSettler.disputeRootBundle();
        bytes32 chosen =
            which % 3 == 0 ? original : which % 3 == 1 ? disputedRoot : keccak256(abi.encode(which, original));
        if (chosen == bytes32(0)) chosen = keccak256("both-wrong");
        rootSettler_resolveDispute(
            IRootSettler.RootBundle({
                repaymentRoot: chosen,
                slowRelayRoot: slow,
                proposer: actor,
                challengePeriodEndTimestamp: 0,
                disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
            })
        );
    }

    function rootSettler_claim_clamped() public {
        if (proposedClaimAmount == 0 || proposedRecipient == address(0)) return;
        (,,, uint32 challengeEnd, IRootSettler.Dispute status) = rootSettler.rootBundleProposals(rootSettler.bundleId());
        if (status == IRootSettler.Dispute.IN_DISPUTE) return;
        if (uint32(block.timestamp) <= challengeEnd) vm.warp(uint256(challengeEnd) + 1);
        bytes32[] memory proof = new bytes32[](0);
        rootSettler_claim(proposedClaimAmount, rootSettler.bundleId(), proposedRecipient, proof);
    }

    function rootSettler_withdrawFunds_clamped(
        address recipientSeed
    ) public {
        (,, address proposer,,) = rootSettler.rootBundleProposals(rootSettler.bundleId());
        if (proposer == address(0)) return;
        address recipient = toActor(recipientSeed);
        address previous = actor;
        actor = proposer;
        rootSettler_withdrawFunds(recipient);
        actor = previous;
    }

    function rootSettler_donateERC20(
        uint256 amount
    ) public {
        _donateUsdc(address(rootSettler), amount);
    }

    function rootSettler_secondary(
        uint8 selector,
        uint256 arg0,
        uint256 arg1,
        uint256 arg2,
        uint256 arg3,
        uint256 arg4,
        uint256 arg5,
        uint256 arg6,
        address arg7
    ) public {
        selector = uint8(selector % 9);
        if (selector == 0) _rootSettler_accountOrphanFunds(arg0, arg1, arg2, arg3, arg4, arg5, arg6);
        else if (selector == 1) _rootSettler_pause();
        else if (selector == 2) _rootSettler_setBond(arg0);
        else if (selector == 3) _rootSettler_setChainSettler(arg0, arg7);
        else if (selector == 4) _rootSettler_setLiveness(uint32(arg0));
        else if (selector == 5) _rootSettler_setSupportedChains(arg0);
        else if (selector == 6) _rootSettler_unpause();
        else if (selector == 7) _rootSettler_withdraw(arg7);
        else _rootSettler_withdrawFees(arg7, arg0);
    }

    function rootSettler_claim(
        uint256 amount,
        uint256 bundleId_,
        address recipient,
        bytes32[] memory proof
    ) public asActor {
        SpRoot memory rb = _spRoot();
        uint256 recipientBefore = usdc.balanceOf(recipient);
        rootSettler.claim(amount, bundleId_, recipient, proof);
        property_claimExact(amount, recipient, bundleId_, recipientBefore, rb, _spRoot()); // SP-47
    }

    function rootSettler_createDisputeRootBundle(
        IRootSettler.RootBundle memory rootBundle
    ) public asActor {
        SpRoot memory rb = _spRoot();
        rootSettler.createDisputeRootBundle(rootBundle);
        property_createDisputeExact(rootSettler.bondAmount(), rb, _spRoot()); // SP-45
    }

    function rootSettler_proposeRootBundle(
        uint256[] memory bundleEvaluationInitBlockNumbers,
        uint256[] memory bundleEvaluationEndBlockNumbers,
        bytes32 repaymentRoot,
        bytes32 slowRelayRoot
    ) public asActor {
        SpRoot memory rb = _spRoot();
        rootSettler.proposeRootBundle(
            bundleEvaluationInitBlockNumbers, bundleEvaluationEndBlockNumbers, repaymentRoot, slowRelayRoot
        );
        property_proposeRootBundleExact(actor, rootSettler.liveness(), rootSettler.bondAmount(), rb, _spRoot()); // SP-44
    }

    function rootSettler_resolveDispute(
        IRootSettler.RootBundle memory correctBundle
    ) public asActor {
        SpRoot memory rb = _spRoot();
        (bytes32 disputedRoot,,,,) = rootSettler.disputeRootBundle();
        rootSettler.resolveDispute(correctBundle);
        property_resolveDisputeExact(correctBundle.repaymentRoot, disputedRoot, rb, _spRoot()); // SP-46
    }

    function rootSettler_withdrawFunds(
        address recipient
    ) public asActor {
        rootSettler.withdrawFunds(recipient);
    }

    function _rootSettler_accountOrphanFunds(
        uint256 guidWord,
        uint256 fromChain,
        uint256 bundleId_,
        uint256 sentAtTimestamp,
        uint256 paymentAmount,
        uint256 feeAmount,
        uint256 actualReceived
    ) internal {
        uint256 idle = rootSettler.unaccountedBalance();
        if (idle == 0) return;
        actualReceived = clampBetween(actualReceived == 0 ? 1 : actualReceived, 1, idle);
        if (paymentAmount > actualReceived) paymentAmount = actualReceived;
        if (feeAmount > actualReceived - paymentAmount) feeAmount = actualReceived - paymentAmount;
        if (fromChain == 0) fromChain = block.chainid;
        SpRoot memory rb = _spRoot();
        vm.prank(admin);
        rootSettler.accountOrphanFunds(
            bytes32(guidWord), fromChain, bundleId_, sentAtTimestamp, paymentAmount, feeAmount, actualReceived
        );
        property_incomingFundsCreditedExactly(paymentAmount, actualReceived, rb, _spRoot()); // SP-48
    }

    function _rootSettler_pause() internal {
        vm.prank(admin);
        rootSettler.pause();
    }

    function _rootSettler_setBond(
        uint256 newBondAmount
    ) internal {
        newBondAmount = clampBetween(newBondAmount, rootSettler.MIN_BOND_AMOUNT(), rootSettler.MAX_BOND_AMOUNT() - 1);
        vm.prank(admin);
        rootSettler.setBond(newBondAmount);
    }

    function _rootSettler_setChainSettler(
        uint256 chainId,
        address settler
    ) internal {
        if (chainId == 0) chainId = DEST_ETHEREUM;
        vm.prank(admin);
        rootSettler.setChainSettler(chainId, settler);
    }

    function _rootSettler_setLiveness(
        uint32 newLiveness
    ) internal {
        uint256 clamped = clampBetween(
            uint256(newLiveness), uint256(rootSettler.MIN_LIVENESS()) + 1, uint256(rootSettler.MAX_LIVENESS())
        );
        vm.prank(admin);
        rootSettler.setLiveness(uint32(clamped));
    }

    function _rootSettler_setSupportedChains(
        uint256 chainId
    ) internal {
        if (chainId == 0) chainId = DEST_ETHEREUM;
        uint256[] memory chains = new uint256[](1);
        chains[0] = chainId;
        vm.prank(admin);
        rootSettler.setSupportedChains(chains);
    }

    function _rootSettler_unpause() internal {
        vm.prank(admin);
        rootSettler.unpause();
    }

    function _rootSettler_withdraw(
        address recipient
    ) internal {
        if (recipient == address(0)) recipient = actor;
        if (rootSettler.treasuryAmount() == 0) return;
        vm.prank(admin);
        rootSettler.withdraw(recipient);
    }

    function _rootSettler_withdrawFees(
        address recipient,
        uint256 amount
    ) internal {
        if (recipient == address(0)) recipient = actor;
        uint256 available = rootSettler.totalAvailableFees();
        if (available == 0) return;
        amount = clampBetween(amount == 0 ? 1 : amount, 1, available);
        vm.prank(actor);
        rootSettler.withdrawFees(recipient, amount);
    }
}
