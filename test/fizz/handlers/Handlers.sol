// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

import "../Base.sol";
import {BatchExecutorHandler} from "./BatchExecutorHandler.sol";
import {RootSettlerHandler} from "./RootSettlerHandler.sol";
import {SolverExecutorHandler} from "./SolverExecutorHandler.sol";
import {SolverExecutorFactoryHandler} from "./SolverExecutorFactoryHandler.sol";
import {TaoAlphaSwapHandler} from "./TaoAlphaSwapHandler.sol";
import {TaoAlphaSwapV2Handler} from "./TaoAlphaSwapV2Handler.sol";
import {OftFullSettlerV2Handler} from "./OftFullSettlerV2Handler.sol";
import {SettlementChainFullSettlerHandler} from "./SettlementChainFullSettlerHandler.sol";
import {SettlementChainFullSettlerV2Handler} from "./SettlementChainFullSettlerV2Handler.sol";
import {TaoFullSettlerHandler} from "./TaoFullSettlerHandler.sol";
import {TaoFullSettlerV2Handler} from "./TaoFullSettlerV2Handler.sol";

/// @notice Inherits from all the handlers to expose all entry points in a single contract.
///         Manages environment changes (e.g. current actor, current token, mocks setup, etc.).
abstract contract Handlers is
    BatchExecutorHandler,
    RootSettlerHandler,
    SolverExecutorHandler,
    SolverExecutorFactoryHandler,
    TaoAlphaSwapHandler,
    TaoAlphaSwapV2Handler,
    OftFullSettlerV2Handler,
    SettlementChainFullSettlerHandler,
    SettlementChainFullSettlerV2Handler,
    TaoFullSettlerHandler,
    TaoFullSettlerV2Handler
{
    function setCurrentActor(
        uint256 entropy
    ) public {
        actor = actors[entropy % actors.length];
    }
}
