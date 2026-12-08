// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {RootSettler} from "./RootSettler.sol";

/// @title RootSettlerV2
/// @notice V2 root settler. Custody and claim match `RootSettler`; this deploy does not forward roots.
/// @dev Inherits because nothing in the V1 contract has to change. A later story can replace this
///      contract if the leaf must name `payTo` without editing the deployed V1.
contract RootSettlerV2 is RootSettler {
    constructor(
        address usdcAddress,
        address defaultAdmin,
        address layerZeroEndpoint,
        address trustedComposeOApp
    ) RootSettler(usdcAddress, defaultAdmin, layerZeroEndpoint, trustedComposeOApp) {}
}
