// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {MockBridgeSettler} from "../mocks/MockBridgeSettler.sol";

/// @notice Testable version of FullSettler for reentrancy tests
contract TestableOriginSettler is MockBridgeSettler {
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

    /// @notice Allows a reentrant caller (e.g. malicious token) to reenter open() with the same order
    function openMemory(
        OnchainCrossChainOrder memory order
    ) external {
        this.open(order);
    }
}
