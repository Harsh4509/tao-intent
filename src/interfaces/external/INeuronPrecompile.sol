// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

// Neuron precompile. Tests etch a mock here.
address constant INEURON_ADDRESS = 0x0000000000000000000000000000000000000804;

/// @title INeuronPrecompile
/// @author tao.com
/// @notice Neuron precompile used to claim Owner of a pool hotkey at deploy.
/// @dev Slim surface; tests etch a mock at `INEURON_ADDRESS`.
interface INeuronPrecompile {
    /// @notice Associates `hotkey` with the caller's mapped coldkey when unowned.
    /// @param hotkey Hotkey public key (32 bytes) to associate.
    function tryAssociateHotkey(
        bytes32 hotkey
    ) external;
}
