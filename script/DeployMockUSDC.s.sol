// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";

import {DeploymentUtils} from "./utils/DeploymentUtils.s.sol";
import {MockUSDC} from "../test/mocks/MockUSDC.sol";

contract DeployMockUSDC is Script, DeploymentUtils {
    uint256 public constant MINT_AMOUNT = 100_000 * 1e6; // 100k USDC (6 decimals)

    /**
     * @notice Deploys MockUSDC, mints 100k USDC to config.defaultAdmin, and logs the address.
     * @dev Reads chain config from script/config/chains.json for the current chain ID.
     * @return mockUsdc The deployed MockUSDC contract
     */
    function run() public returns (MockUSDC mockUsdc) {
        uint256 chainId = block.chainid;
        DeploymentUtils.ChainConfig memory config = loadChainConfig(chainId);

        if (config.defaultAdmin == address(0)) {
            revert DeploymentUtils__InvalidConfig("defaultAdmin");
        }

        vm.startBroadcast(_broadcaster());

        mockUsdc = new MockUSDC();
        mockUsdc.mint(config.defaultAdmin, MINT_AMOUNT);

        vm.stopBroadcast();

        console2.log("Chain ID:", chainId);
        console2.log("MockUSDC deployed at:", address(mockUsdc));
        console2.log("Minted", MINT_AMOUNT / 1e6, "USDC to defaultAdmin:", config.defaultAdmin);
    }
}
