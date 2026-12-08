// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "../Base.sol";
import {Properties} from "../Properties.sol";

/// @notice Handles the interaction with SolverExecutorFactory
abstract contract SolverExecutorFactoryHandler is Properties {
    function solverExecutorFactory_secondary(
        uint8 selector,
        uint256 arg0,
        address arg1
    ) public {
        selector = uint8(selector % 1);
        if (selector == 0) _solverExecutorFactory_deploy(arg1, arg0);
    }

    function _solverExecutorFactory_deploy(
        address owner,
        uint256 saltWord
    ) internal {
        if (owner == address(0)) owner = actor;
        solverExecutorFactory.deploy(owner, keccak256(abi.encode(owner, saltWord, block.timestamp)));
    }
}
