// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {IV3SwapRouter} from "../../src/interfaces/external/IV3SwapRouter.sol";

/// @notice Mock V3 swap router for testing. Pulls tokenIn from caller and sends tokenOut to recipient.
contract MockRouter is IV3SwapRouter {
    using SafeERC20 for IERC20;

    /// @notice Amount of tokenOut to send to recipient (configurable for tests)
    uint256 public amountOutToReturn;

    /// @notice Amount of tokenIn to return from exactOutputSingle (amount "used" in swap, <= amountInMaximum)
    uint256 public amountInToReturn;

    /// @notice When non-zero, exactOutputSingle transfers this instead of params.amountOut (under-delivery tests)
    uint256 public amountOutDelivered;

    /// @notice When non-zero, exactInputSingle transfers this instead of `amountOutToReturn`.
    uint256 public amountOutToSend;

    /// @notice Set the amount to return from exactInputSingle (must have tokenOut balance >= this)
    function setAmountOutToReturn(
        uint256 _amountOutToReturn
    ) external {
        amountOutToReturn = _amountOutToReturn;
    }

    /// @notice Set the tokenOut amount transferred by exactInputSingle (0 = transfer `amountOutToReturn`).
    function setAmountOutToSend(
        uint256 _amountOutToSend
    ) external {
        amountOutToSend = _amountOutToSend;
    }

    /// @notice Set the amount to return from exactOutputSingle (amount of tokenIn used)
    function setAmountInToReturn(
        uint256 _amountInToReturn
    ) external {
        amountInToReturn = _amountInToReturn;
    }

    /// @notice Set tokenOut amount to deliver from exactOutputSingle (0 = use params.amountOut)
    function setAmountOutDelivered(
        uint256 _amountOutDelivered
    ) external {
        amountOutDelivered = _amountOutDelivered;
    }

    /// @inheritdoc IV3SwapRouter
    function exactInputSingle(
        ExactInputSingleParams calldata params
    ) external payable override returns (uint256 amountOut) {
        IERC20(params.tokenIn).transferFrom(msg.sender, address(this), params.amountIn);
        amountOut = amountOutToReturn;
        uint256 sendAmount = amountOutToSend == 0 ? amountOut : amountOutToSend;
        IERC20(params.tokenOut).transfer(params.recipient, sendAmount);
    }

    /// @inheritdoc IV3SwapRouter
    function exactOutputSingle(
        ExactOutputSingleParams calldata params
    ) external payable override returns (uint256 amountIn) {
        amountIn = amountInToReturn;
        IERC20(params.tokenIn).transferFrom(msg.sender, address(this), amountIn);
        uint256 outAmount = amountOutDelivered == 0 ? params.amountOut : amountOutDelivered;
        IERC20(params.tokenOut).transfer(params.recipient, outAmount);
    }
}
