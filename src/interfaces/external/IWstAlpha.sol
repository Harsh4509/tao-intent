// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/// @notice wstAlpha entry points used by TaoAlphaSwapV2. Netuid 0 is rejected by the vault.
interface IWstAlpha {
    function hotkey() external view returns (bytes32);

    function i_netuid() external view returns (uint256);

    function taoRecoveryMode() external view returns (bool);

    function deposit(
        uint256 alphaAmount,
        address receiver,
        uint256 minUnitsOut
    ) external returns (uint256 units, uint256 alphaAdded);

    function depositFromTao(
        address receiver,
        uint256 minAlphaOut,
        uint256 minUnitsOut
    ) external payable returns (uint256 units, uint256 alphaAdded);

    function redeem(
        uint256 units,
        bytes32 receiverColdkey,
        uint256 minAlphaOut
    ) external returns (uint256 alphaOut);

    function redeemToTao(
        uint256 units,
        address receiver,
        uint256 minTaoOut
    ) external returns (uint256 taoOut, uint256 alphaUnstaked);
}
