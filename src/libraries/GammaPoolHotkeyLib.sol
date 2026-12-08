// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {INeuronPrecompile, INEURON_ADDRESS} from "../interfaces/external/INeuronPrecompile.sol";
import {IStakingPrecompile, ISTAKING_ADDRESS} from "../interfaces/external/IStakingPrecompile.sol";
import {SubtensorStakingLib} from "./SubtensorStakingLib.sol";

/// @title GammaPoolHotkeyLib
/// @author tao.com
/// @notice Derive and lock the gamma mint pool hotkey at deploy.
/// @dev `tryAssociateHotkey` is a no-op success when the hotkey already exists, so ownership must be
///      checked via staking `getHotkeyOwner` afterward.
library GammaPoolHotkeyLib {
    error GammaPoolHotkeyLib__OwnerMismatch();

    /// @notice Derives `keccak256(abi.encode(account, "gamma-pool"))`, associates it, then verifies Owner.
    /// @param account Contract whose mapped coldkey must own the derived hotkey.
    /// @return poolHotkey Derived pool hotkey.
    function deriveAndAssociate(
        address account
    ) internal returns (bytes32 poolHotkey) {
        poolHotkey = _deriveAndAssociate(account, "gamma-pool");
    }

    /// @notice Derives `keccak256(abi.encode(account, label))`, associates it, then verifies Owner.
    /// @param account Contract whose mapped coldkey must own the derived hotkey.
    /// @param label Domain string mixed into the hotkey. `"gamma-pool"` stays the mint deposit key.
    /// @return hotkey Derived hotkey.
    function deriveAndAssociate(
        address account,
        string memory label
    ) internal returns (bytes32 hotkey) {
        hotkey = _deriveAndAssociate(account, label);
    }

    function _deriveAndAssociate(
        address account,
        string memory label
    ) private returns (bytes32 hotkey) {
        hotkey = keccak256(abi.encode(account, label));
        INeuronPrecompile(INEURON_ADDRESS).tryAssociateHotkey(hotkey);
        bytes32 expected = SubtensorStakingLib.mappedColdkey(account);
        (bool exists, bytes32 owner) = IStakingPrecompile(ISTAKING_ADDRESS).getHotkeyOwner(hotkey);
        if (!exists || owner != expected) revert GammaPoolHotkeyLib__OwnerMismatch();
    }
}
