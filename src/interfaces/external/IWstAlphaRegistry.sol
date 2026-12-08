// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/// @notice Current wstAlpha vault for a subnet. Does not index wstTao.
interface IWstAlphaRegistry {
    function vaultFor(
        uint256 netuid
    ) external view returns (address);

    /// @notice Netuid of the current vault or OFT, or zero when `vault` is not current.
    function netuidFor(
        address vault
    ) external view returns (uint256);
}
