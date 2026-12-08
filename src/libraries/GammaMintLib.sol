// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IGammaPrecompile, IGAMMA_PRECOMPILE} from "../interfaces/external/IGammaPrecompile.sol";
import {SubtensorStakingLib} from "./SubtensorStakingLib.sol";

/// @notice Mint gamma into this contract's pool-hotkey deposit, then transfer into the user's deposit.
/// @dev TAO debit: allow under-debit of at most 500 rao (Preservation ED); reject zero or over-debit.
///      Stake debit: allow measured burn within ±1 of `alphaAmount` (share-pool rounding); reject zero.
///      The precompile's mints return nothing, so the credit is the pool-hotkey deposit's
///      measured balance delta across the mint.
library GammaMintLib {
    /// @dev Existential deposit left on the Substrate free balance under Preservation::Preserve.
    uint256 internal constant EXISTENTIAL_DEPOSIT_WEI = 500 * 1e9;

    error GammaMintLib__InvalidDeposit();
    error GammaMintLib__InvalidAmount();
    error GammaMintLib__DebitMismatch();
    error GammaMintLib__TransferMismatch();
    error GammaMintLib__SelfRecipient();

    /// @dev Mints with the caller's free TAO into `poolHotkey`, transfers into
    ///      `(recipientColdkey, depositHotkey)`, and returns the measured deposit delta.
    function mintTaoAndTransfer(
        bytes32 poolHotkey,
        uint16 netuid,
        uint64 amountRao,
        uint64 minOut,
        bytes32 depositHotkey,
        bytes32 recipientColdkey
    ) internal returns (uint256 delta) {
        IGammaPrecompile gamma = IGammaPrecompile(IGAMMA_PRECOMPILE);
        uint64 beforeBal = _preflight(gamma, netuid, depositHotkey, recipientColdkey);
        uint64 credited = _mintTao(gamma, poolHotkey, netuid, amountRao, minOut);
        delta = _transferAndMeasure(gamma, poolHotkey, netuid, depositHotkey, recipientColdkey, beforeBal, credited);
    }

    /// @dev Burns the caller's stake on `stakeHotkey`, mints into `poolHotkey`, then transfers as
    ///      `mintTaoAndTransfer`.
    function mintStakeAndTransfer(
        bytes32 poolHotkey,
        uint16 netuid,
        bytes32 stakeHotkey,
        uint64 alphaAmount,
        uint64 minOut,
        bytes32 depositHotkey,
        bytes32 recipientColdkey
    ) internal returns (uint256 delta) {
        IGammaPrecompile gamma = IGammaPrecompile(IGAMMA_PRECOMPILE);
        uint64 beforeBal = _preflight(gamma, netuid, depositHotkey, recipientColdkey);
        uint64 credited = _mintStake(gamma, poolHotkey, netuid, stakeHotkey, alphaAmount, minOut);
        delta = _transferAndMeasure(gamma, poolHotkey, netuid, depositHotkey, recipientColdkey, beforeBal, credited);
    }

    /// @dev Drains a deposit this contract owns into `toColdkey`'s free balance (closes when empty).
    ///      Rejects the zero coldkey and the contract's own coldkey (free balance has no withdraw path).
    function sweepDeposit(
        bytes32 hotkey,
        uint16 netuid,
        bytes32 toColdkey
    ) internal {
        IGammaPrecompile gamma = IGammaPrecompile(IGAMMA_PRECOMPILE);
        bytes32 selfColdkey = SubtensorStakingLib.mappedColdkey(address(this));
        if (toColdkey == bytes32(0) || toColdkey == selfColdkey) revert GammaMintLib__InvalidDeposit();
        (bool exists, bytes32 owner, uint64 bal,,,) = gamma.getGammaDeposit(netuid, hotkey);
        if (!exists || owner != selfColdkey || bal == 0) revert GammaMintLib__InvalidDeposit();
        gamma.transferGamma(toColdkey, true, hotkey, false, bytes32(0), netuid, bal);
    }

    /// @dev Isolated so coverage (no via-IR) does not hit stack-too-deep on the mint.
    function _mintTao(
        IGammaPrecompile gamma,
        bytes32 poolHotkey,
        uint16 netuid,
        uint64 amountRao,
        uint64 minOut
    ) private returns (uint64 credited) {
        uint256 requested = uint256(amountRao) * 1e9;
        uint64 poolBefore = _poolBalance(gamma, netuid, poolHotkey);
        uint256 nativeBefore = address(this).balance;
        gamma.mintGamma(poolHotkey, netuid, amountRao, minOut, false, 0);
        uint256 debited = nativeBefore - address(this).balance;
        if (debited == 0 || debited > requested || requested - debited > EXISTENTIAL_DEPOSIT_WEI) {
            revert GammaMintLib__DebitMismatch();
        }
        credited = _poolCredited(gamma, netuid, poolHotkey, poolBefore);
    }

    /// @dev Isolated so coverage (no via-IR) does not hit stack-too-deep on the mint.
    function _mintStake(
        IGammaPrecompile gamma,
        bytes32 poolHotkey,
        uint16 netuid,
        bytes32 stakeHotkey,
        uint64 alphaAmount,
        uint64 minOut
    ) private returns (uint64 credited) {
        bytes32 selfColdkey = SubtensorStakingLib.mappedColdkey(address(this));
        uint64 poolBefore = _poolBalance(gamma, netuid, poolHotkey);
        uint256 stakeBefore = SubtensorStakingLib.getStake(stakeHotkey, selfColdkey, netuid);
        gamma.mintGammaWithStake(stakeHotkey, poolHotkey, netuid, alphaAmount, minOut, false, 0);
        uint256 burned = stakeBefore - SubtensorStakingLib.getStake(stakeHotkey, selfColdkey, netuid);
        // Accept measured burn in [alphaAmount - 1, alphaAmount + 1], excluding zero.
        if (burned == 0 || burned + 1 < uint256(alphaAmount) || burned > uint256(alphaAmount) + 1) {
            revert GammaMintLib__DebitMismatch();
        }
        credited = _poolCredited(gamma, netuid, poolHotkey, poolBefore);
    }

    /// @dev Pool-hotkey deposit balance: zero when the deposit is not open; rejects a deposit
    ///      some other coldkey owns.
    function _poolBalance(
        IGammaPrecompile gamma,
        uint16 netuid,
        bytes32 poolHotkey
    ) private returns (uint64 balance) {
        (bool exists, bytes32 owner, uint64 bal,,,) = gamma.getGammaDeposit(netuid, poolHotkey);
        if (!exists) return 0;
        if (owner != SubtensorStakingLib.mappedColdkey(address(this))) revert GammaMintLib__InvalidDeposit();
        balance = bal;
    }

    /// @dev Gamma the mint credited to the pool-hotkey deposit: its balance now minus `poolBefore`.
    ///      Rejects a deposit not ours and a zero credit. A mint only credits, so a shrinking
    ///      balance is impossible and reverts on the checked subtraction.
    function _poolCredited(
        IGammaPrecompile gamma,
        uint16 netuid,
        bytes32 poolHotkey,
        uint64 poolBefore
    ) private returns (uint64 credited) {
        credited = _poolBalance(gamma, netuid, poolHotkey) - poolBefore;
        if (credited == 0) revert GammaMintLib__InvalidAmount();
    }

    function _preflight(
        IGammaPrecompile gamma,
        uint16 netuid,
        bytes32 depositHotkey,
        bytes32 recipientColdkey
    ) private returns (uint64 beforeBal) {
        if (recipientColdkey == SubtensorStakingLib.mappedColdkey(address(this))) {
            revert GammaMintLib__SelfRecipient();
        }
        (bool exists, bytes32 owner, uint64 bal,,,) = gamma.getGammaDeposit(netuid, depositHotkey);
        if (exists && owner != recipientColdkey) revert GammaMintLib__InvalidDeposit();
        beforeBal = bal;
    }

    function _transferAndMeasure(
        IGammaPrecompile gamma,
        bytes32 poolHotkey,
        uint16 netuid,
        bytes32 depositHotkey,
        bytes32 recipientColdkey,
        uint64 beforeBal,
        uint64 credited
    ) private returns (uint256 delta) {
        gamma.transferGamma(recipientColdkey, true, poolHotkey, true, depositHotkey, netuid, credited);
        (bool exists, bytes32 owner, uint64 afterBal,,,) = gamma.getGammaDeposit(netuid, depositHotkey);
        if (!exists || owner != recipientColdkey) revert GammaMintLib__InvalidDeposit();
        delta = uint256(afterBal) - uint256(beforeBal);
        if (delta != uint256(credited)) revert GammaMintLib__TransferMismatch();
        if (delta == 0) revert GammaMintLib__InvalidAmount();
    }
}
