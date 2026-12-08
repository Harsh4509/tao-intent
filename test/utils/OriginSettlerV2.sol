// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MockBridgeSettler} from "../mocks/MockBridgeSettler.sol";

/// @notice Mock V2 implementation of FullSettler for testing upgrades

contract OriginSettlerV2 is MockBridgeSettler {
    constructor(
        address _usdcAddress,
        uint256 _settlementChainId,
        address _settlementChainUsdcAddress,
        address _wethAddress,
        address _defaultAdmin,
        address _rootSettlerAddress,
        uint256 _subtensorChainId
    )
        MockBridgeSettler(
            _usdcAddress,
            _settlementChainId,
            _settlementChainUsdcAddress,
            _wethAddress,
            _defaultAdmin,
            _rootSettlerAddress,
            _subtensorChainId
        )
    {}

    /// @notice New function to verify upgrade worked
    function getVersion() external pure returns (uint256) {
        return 2;
    }
}
