// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

/// @dev Chain ID + RPC env-key matrix for a fork-test environment (testnet or mainnet).
struct ForkEnvConfig {
    uint256 originChainId;
    uint256 destChainId;
    uint256 rootChainId;
    string originRpcEnv;
    string destRpcEnv;
    string rootRpcEnv;
}
