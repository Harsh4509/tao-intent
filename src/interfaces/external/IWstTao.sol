// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/// @notice wstTao deposit and redeem used by TaoAlphaSwapV2. The proxy address is configured, not `vaultFor(0)`.
interface IWstTao {
    function deposit(
        address receiver,
        uint256 minUnitsOut
    ) external payable returns (uint256 units, uint256 stakeAdded);

    function redeem(
        uint256 units,
        address receiver,
        uint256 minStakeToUnstake,
        uint256 minTaoOut
    ) external returns (uint256 taoOut, uint256 stakeUnstaked);
}
