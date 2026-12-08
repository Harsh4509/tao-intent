// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "../Base.sol";
import {Properties} from "../Properties.sol";

/// @notice Handles the interaction with SolverExecutor
abstract contract SolverExecutorHandler is Properties {
    function solverExecutor_execute_clamped() public {
        if (actor != solverExecutor.owner()) return;
        SolverExecutor.Call[] memory calls = new SolverExecutor.Call[](0);
        solverExecutor_execute(calls);
    }

    function solverExecutor_sweep_clamped(
        uint256 amount
    ) public {
        _donateUsdc(address(solverExecutor), amount);
        solverExecutor_sweep(address(usdc));
    }

    function solverExecutor_sweepNative_clamped(
        uint256 amount
    ) public {
        _donateEth(address(solverExecutor), amount);
        solverExecutor_sweepNative();
    }

    function solverExecutor_execute(
        SolverExecutor.Call[] memory calls
    ) public payable asActor {
        solverExecutor.execute{value: msg.value}(calls);
    }

    function solverExecutor_sweep(
        address token
    ) public asActor {
        solverExecutor.sweep(token);
    }

    function solverExecutor_sweepNative() public asActor {
        solverExecutor.sweepNative();
    }
}
