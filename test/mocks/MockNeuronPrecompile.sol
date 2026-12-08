// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {INeuronPrecompile} from "../../src/interfaces/external/INeuronPrecompile.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {MockStakingPrecompile} from "../utils/MockStakingPrecompile.sol";

/// @notice Test double for Neuron `tryAssociateHotkey`. Etch at `INEURON_ADDRESS`.
/// @dev Matches Subtensor: if the hotkey already has an Owner, associate is a no-op success and does
///      not transfer ownership. Mirrors Owner into MockStaking for `getHotkeyOwner`.
contract MockNeuronPrecompile is INeuronPrecompile {
    mapping(bytes32 hotkey => bytes32 coldkey) public ownerOf;

    /// @dev Pre-claim a hotkey for griefing / deploy-fail tests (also mirrors to staking).
    function setOwner(
        bytes32 hotkey,
        bytes32 coldkey
    ) external {
        ownerOf[hotkey] = coldkey;
        _mirrorStaking(hotkey, coldkey);
    }

    function tryAssociateHotkey(
        bytes32 hotkey
    ) external {
        if (ownerOf[hotkey] != bytes32(0)) {
            // Subtensor create_account_if_non_existent: already exists → Ok, keep Owner.
            return;
        }
        bytes32 callerColdkey = IAddressMappingPrecompile(IADDRESS_MAPPING_ADDRESS).addressMapping(msg.sender);
        ownerOf[hotkey] = callerColdkey;
        _mirrorStaking(hotkey, callerColdkey);
    }

    function _mirrorStaking(
        bytes32 hotkey,
        bytes32 coldkey
    ) private {
        // Etched staking may not expose the helper yet; ignore failures.
        try MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setHotkeyOwner(hotkey, coldkey) {} catch {}
    }
}
