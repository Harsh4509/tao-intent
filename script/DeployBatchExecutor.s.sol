// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/Script.sol";

import {BatchExecutor} from "../src/contracts/BatchExecutor.sol";
import {DeploymentUtils} from "./utils/DeploymentUtils.s.sol";

contract DeployBatchExecutor is DeploymentUtils {
    function deployBatchExecutor() public returns (BatchExecutor executor) {
        vm.startBroadcast(_broadcaster());
        executor = new BatchExecutor();
        vm.stopBroadcast();

        console2.log("Chain ID:", block.chainid);
        console2.log("BatchExecutor deployed at:", address(executor));
        console2.log("Update script/config/chains.json batchExecutor for this chain.");
    }
}
