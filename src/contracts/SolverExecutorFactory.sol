// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {SolverExecutor} from "./SolverExecutor.sol";

/// @title SolverExecutorFactory
/// @notice CREATE2 deployer so one solver's executor address matches across chains.
contract SolverExecutorFactory {
    event Deployed(address indexed executor, address indexed owner, bytes32 salt);

    error SolverExecutorFactory__DeployFailed();

    function deploy(
        address owner,
        bytes32 salt
    ) external returns (address executor) {
        require(owner != address(0), SolverExecutor.SolverExecutor__ZeroOwner());
        bytes memory initCode = abi.encodePacked(type(SolverExecutor).creationCode, abi.encode(owner));
        assembly {
            executor := create2(0, add(initCode, 0x20), mload(initCode), salt)
        }
        require(executor != address(0), SolverExecutorFactory__DeployFailed());
        emit Deployed(executor, owner, salt);
    }

    function predict(
        address owner,
        bytes32 salt
    ) external view returns (address) {
        bytes32 initCodeHash = keccak256(abi.encodePacked(type(SolverExecutor).creationCode, abi.encode(owner)));
        return address(uint160(uint256(keccak256(abi.encodePacked(bytes1(0xff), address(this), salt, initCodeHash)))));
    }
}
