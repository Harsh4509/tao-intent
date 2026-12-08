// SPDX-License-Identifier: GPL-2.0-or-later
pragma solidity >=0.7.5;

/**
 * @title Router token swapping functionality
 * @notice Functions for swapping tokens via Uniswap V3
 */
interface IV3SwapRouter {
    struct ExactInputSingleParams {
        /// @notice Input token for the swap.
        address tokenIn;
        /// @notice Output token for the swap.
        address tokenOut;
        /// @notice Pool fee tier (hundredths of a bip).
        uint24 fee;
        /// @notice Address that receives the output tokens.
        address recipient;
        /// @notice Exact input amount (0 uses the router balance).
        uint256 amountIn;
        /// @notice Minimum output required or the call reverts.
        uint256 amountOutMinimum;
        /// @notice Price limit for the swap; 0 disables the limit.
        uint160 sqrtPriceLimitX96;
    }

    /**
     * @notice Swaps `amountIn` of one token for as much as possible of another token
     * @dev Setting `amountIn` to 0 will cause the contract to look up its own balance,
     * and swap the entire amount, enabling contracts to send tokens before calling this function.
     * @param params The parameters necessary for the swap, encoded as `ExactInputSingleParams` in calldata
     * @return amountOut The amount of the received token
     */
    function exactInputSingle(
        ExactInputSingleParams calldata params
    ) external payable returns (uint256 amountOut);

    struct ExactOutputSingleParams {
        /// @notice Input token for the swap.
        address tokenIn;
        /// @notice Output token for the swap.
        address tokenOut;
        /// @notice Pool fee tier (hundredths of a bip).
        uint24 fee;
        /// @notice Address that receives the output tokens.
        address recipient;
        /// @notice Exact output amount to obtain.
        uint256 amountOut;
        /// @notice Maximum input that may be spent; excess is refunded per router behavior.
        uint256 amountInMaximum;
        /// @notice Price limit for the swap; 0 disables the limit.
        uint160 sqrtPriceLimitX96;
    }

    /**
     * @notice Swaps as little as possible of one token for `amountOut` of another token
     * that may remain in the router after the swap.
     * @param params The parameters necessary for the swap, encoded as `ExactOutputSingleParams` in calldata
     * @return amountIn The amount of the input token
     */
    function exactOutputSingle(
        ExactOutputSingleParams calldata params
    ) external payable returns (uint256 amountIn);
}
