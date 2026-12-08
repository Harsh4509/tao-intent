// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

/// @title SolverExecutor
/// @notice Per-solver account that becomes the filler for batched calls.
/// @dev Owner is immutable. Sweep is permissionless and always pays `owner`.
contract SolverExecutor is ReentrancyGuard {
    using SafeERC20 for IERC20;

    struct Call {
        address target;
        uint256 value;
        bytes data;
    }

    address public immutable owner;

    error SolverExecutor__ZeroOwner();
    error SolverExecutor__NotOwner();
    error SolverExecutor__CallFailed(uint256 index, bytes reason);
    error SolverExecutor__NativeTransferFailed();

    modifier onlyOwner() {
        require(msg.sender == owner, SolverExecutor__NotOwner());
        _;
    }

    constructor(
        address owner_
    ) {
        require(owner_ != address(0), SolverExecutor__ZeroOwner());
        owner = owner_;
    }

    receive() external payable {}

    /// @notice Run `calls` in order. msg.sender of each inner call is this contract.
    function execute(
        Call[] calldata calls
    ) external payable nonReentrant onlyOwner {
        uint256 length = calls.length;
        for (uint256 i = 0; i < length; ++i) {
            (bool ok, bytes memory ret) = calls[i].target.call{value: calls[i].value}(calls[i].data);
            require(ok, SolverExecutor__CallFailed(i, ret));
        }
    }

    /// @notice Send this contract's full balance of `token` to `owner`.
    function sweep(
        address token
    ) external nonReentrant {
        uint256 balance = IERC20(token).balanceOf(address(this));
        if (balance == 0) return;
        IERC20(token).safeTransfer(owner, balance);
    }

    /// @notice Send this contract's full native balance to `owner`.
    function sweepNative() external nonReentrant {
        uint256 balance = address(this).balance;
        if (balance == 0) return;
        (bool ok,) = owner.call{value: balance}("");
        require(ok, SolverExecutor__NativeTransferFailed());
    }
}
