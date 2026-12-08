// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {SolverExecutor} from "../../src/contracts/SolverExecutor.sol";
import {SolverExecutorFactory} from "../../src/contracts/SolverExecutorFactory.sol";

contract SolverExecutorFactoryTest is Test {
    SolverExecutorFactory internal factory;
    address internal solver = makeAddr("solver");
    bytes32 internal salt = keccak256("SolverExecutor.v1");

    function setUp() public {
        factory = new SolverExecutorFactory();
    }

    function test_predict_matchesDeployAndBindsOwner() public {
        address predicted = factory.predict(solver, salt);
        address deployed = factory.deploy(solver, salt);
        assertEq(deployed, predicted);
        assertEq(SolverExecutor(payable(deployed)).owner(), solver);
    }

    function test_predict_differsByOwner() public {
        address other = makeAddr("other");
        assertTrue(factory.predict(solver, salt) != factory.predict(other, salt));
    }

    function test_deploy_revertsOnZeroOwner() public {
        vm.expectRevert(SolverExecutor.SolverExecutor__ZeroOwner.selector);
        factory.deploy(address(0), salt);
    }

    function test_deploy_revertsWhenCreate2Fails() public {
        factory.deploy(solver, salt);
        vm.expectRevert(SolverExecutorFactory.SolverExecutorFactory__DeployFailed.selector);
        factory.deploy(solver, salt);
    }
}
