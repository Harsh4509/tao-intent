// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ForkTestBase} from "../ForkTestBase.sol";
import {ForkEnvConfig} from "./ForkEnvConfig.sol";

/// @dev Ethereum → Subtensor 964, RootSettler on Base.
abstract contract MainnetForkConfig is ForkTestBase {
    function _bindForkEnv() internal override {
        forkEnv = ForkEnvConfig({
            originChainId: 1,
            destChainId: 964,
            rootChainId: 8453,
            originRpcEnv: "ETH_RPC_URL",
            destRpcEnv: "SUBTENSOR_EVM_RPC_URL",
            rootRpcEnv: "BASE_RPC_URL"
        });
    }
}
