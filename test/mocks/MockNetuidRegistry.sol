// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

contract MockNetuidRegistry {
    mapping(address vault => uint256 netuid) public netuidOf;

    function set(
        address vault,
        uint256 netuid
    ) external {
        netuidOf[vault] = netuid;
    }

    function vaultFor(
        uint256
    ) external pure returns (address) {
        return address(0);
    }

    function netuidFor(
        address vault
    ) external view returns (uint256) {
        return netuidOf[vault];
    }
}
