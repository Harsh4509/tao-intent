// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IWstAlphaRegistry} from "../../src/interfaces/external/IWstAlphaRegistry.sol";

/// @notice Registry mock that answers both `vaultFor` and `netuidFor`.
///         The shared `MockWstAlphaRegistry` returns zero from `netuidFor`, which makes OftFullSettlerV2
///         treat every alpha vault as a non-OFT.
contract FuzzWstRegistry is IWstAlphaRegistry {
    mapping(uint256 netuid => address vault) public vaults;
    mapping(address vault => uint256 netuid) public netuids;

    function setVault(
        uint256 netuid,
        address vault
    ) external {
        vaults[netuid] = vault;
        netuids[vault] = netuid;
    }

    function vaultFor(
        uint256 netuid
    ) external view returns (address) {
        return vaults[netuid];
    }

    function netuidFor(
        address vault
    ) external view returns (uint256) {
        return netuids[vault];
    }
}
