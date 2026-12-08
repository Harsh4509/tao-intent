// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {SolverExecutor} from "../../src/contracts/SolverExecutor.sol";
import {EthRejecter} from "../../test/utils/EthRejecter.sol";

contract SolverExecutorTest is Test {
    SolverExecutor internal exec;
    ERC20Mock internal token;
    address internal solver = makeAddr("solver");
    address internal keeper = makeAddr("keeper");

    function setUp() public {
        exec = new SolverExecutor(solver);
        token = new ERC20Mock();
    }

    function test_constructor_revertsOnZeroOwner() public {
        vm.expectRevert(SolverExecutor.SolverExecutor__ZeroOwner.selector);
        new SolverExecutor(address(0));
    }

    function test_execute_onlyOwner() public {
        SolverExecutor.Call[] memory calls = new SolverExecutor.Call[](0);
        vm.prank(keeper);
        vm.expectRevert(SolverExecutor.SolverExecutor__NotOwner.selector);
        exec.execute(calls);
    }

    function test_execute_runsCallsAndForwardsValue() public {
        vm.deal(solver, 1 ether);
        Recorder recorder = new Recorder();
        SolverExecutor.Call[] memory calls = new SolverExecutor.Call[](1);
        calls[0] = SolverExecutor.Call({
            target: address(recorder), value: 0.25 ether, data: abi.encodeCall(Recorder.record, (42))
        });
        vm.prank(solver);
        exec.execute{value: 0.25 ether}(calls);
        assertEq(recorder.lastCaller(), address(exec));
        assertEq(recorder.lastValue(), 42);
        assertEq(address(recorder).balance, 0.25 ether);
    }

    function test_execute_bubblesRevertIndex() public {
        SolverExecutor.Call[] memory calls = new SolverExecutor.Call[](1);
        calls[0] = SolverExecutor.Call({target: address(token), value: 0, data: hex"12345678"});
        vm.prank(solver);
        vm.expectRevert(abi.encodeWithSelector(SolverExecutor.SolverExecutor__CallFailed.selector, 0, hex""));
        exec.execute(calls);
    }

    function test_sweep_sendsTokenToOwnerFromAnyone() public {
        token.mint(address(exec), 100);
        vm.prank(keeper);
        exec.sweep(address(token));
        assertEq(token.balanceOf(solver), 100);
        assertEq(token.balanceOf(address(exec)), 0);
        vm.prank(keeper);
        exec.sweep(address(token));
    }

    function test_sweepNative_sendsToOwner() public {
        vm.deal(address(exec), 1 ether);
        vm.prank(keeper);
        exec.sweepNative();
        assertEq(solver.balance, 1 ether);
        assertEq(address(exec).balance, 0);
    }

    function test_sweepNative_revertsWhenOwnerRejects() public {
        EthRejecter rejecter = new EthRejecter();
        SolverExecutor owned = new SolverExecutor(address(rejecter));
        vm.deal(address(owned), 1 ether);
        vm.expectRevert(SolverExecutor.SolverExecutor__NativeTransferFailed.selector);
        owned.sweepNative();
    }

    function test_sweep_revertsWhileExecuting() public {
        Reentering reentering = new Reentering(exec, address(token));
        token.mint(address(exec), 100);
        SolverExecutor.Call[] memory calls = new SolverExecutor.Call[](1);
        calls[0] =
            SolverExecutor.Call({target: address(reentering), value: 0, data: abi.encodeCall(Reentering.swipe, ())});
        vm.prank(solver);
        vm.expectRevert(
            abi.encodeWithSelector(
                SolverExecutor.SolverExecutor__CallFailed.selector,
                0,
                abi.encodeWithSelector(ReentrancyGuard.ReentrancyGuardReentrantCall.selector)
            )
        );
        exec.execute(calls);
        assertEq(token.balanceOf(address(exec)), 100);
    }
}

contract Recorder {
    address public lastCaller;
    uint256 public lastValue;

    function record(
        uint256 value
    ) external payable {
        lastCaller = msg.sender;
        lastValue = value;
    }
}

contract Reentering {
    SolverExecutor internal exec;
    address internal token;

    constructor(
        SolverExecutor exec_,
        address token_
    ) {
        exec = exec_;
        token = token_;
    }

    function swipe() external {
        exec.sweep(token);
    }
}
