// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ForkTestBase} from "../ForkTestBase.sol";
import {ForkEnvConfig} from "./ForkEnvConfig.sol";

/// @dev Sepolia → Subtensor 945, RootSettler on Arbitrum Sepolia.
abstract contract TestnetForkConfig is ForkTestBase {
    function _bindForkEnv() internal override {
        forkEnv = ForkEnvConfig({
            originChainId: 11_155_111,
            destChainId: 945,
            rootChainId: 421_614,
            originRpcEnv: "SEPOLIA_RPC_URL",
            destRpcEnv: "SUBTENSOR_EVM_TESTNET_RPC_URL",
            rootRpcEnv: "ARBITRUM_SEPOLIA_RPC_URL"
        });
    }
}
