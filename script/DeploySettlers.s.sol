// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";

import {DeploymentUtils} from "./utils/DeploymentUtils.s.sol";
import {RootSettler} from "../src/contracts/RootSettler.sol";
import {LayerZeroFullSettler} from "../src/contracts/bridge-specific-settlers/LayerZeroFullSettler.sol";
import {SettlementChainFullSettler} from "../src/contracts/bridge-specific-settlers/SettlementChainFullSettler.sol";
import {TaoFullSettler} from "../src/contracts/bridge-specific-settlers/TaoFullSettler.sol";

contract DeploySettlers is Script, DeploymentUtils {
    function _subtensorChainId() internal view returns (uint256) {
        uint256 subtensorChainId = vm.envUint("SUBTENSOR_CHAIN_ID");
        if (subtensorChainId == 0) revert DeploymentUtils__InvalidConfig("SUBTENSOR_CHAIN_ID");
        return subtensorChainId;
    }

    function _validateBaseConfig(
        DeploymentUtils.ChainConfig memory config
    ) internal pure {
        if (config.usdcAddress == address(0)) revert DeploymentUtils__InvalidConfig("usdcAddress");
        if (config.defaultAdmin == address(0)) revert DeploymentUtils__InvalidConfig("defaultAdmin");
    }

    function _validateRootSettlerConfig(
        DeploymentUtils.ChainConfig memory config
    ) internal pure {
        _validateBaseConfig(config);
        if (config.layerZero.layerZeroEndpoint == address(0)) {
            revert DeploymentUtils__InvalidConfig("layerZero.layerZeroEndpoint");
        }
        if (config.layerZero.trustedComposeOApp == address(0)) {
            revert DeploymentUtils__InvalidConfig("layerZero.trustedComposeOApp");
        }
    }

    function _validateFullSettlerConfig(
        DeploymentUtils.ChainConfig memory config
    ) internal pure {
        _validateBaseConfig(config);
        if (config.settlementChainUsdcAddress == address(0)) {
            revert DeploymentUtils__InvalidConfig("settlementChainUsdcAddress");
        }
        if (config.rootSettlerAddress == address(0)) revert DeploymentUtils__InvalidConfig("rootSettlerAddress");
    }

    function _validateLayerZeroConfig(
        DeploymentUtils.ChainConfig memory config
    ) internal pure {
        _validateFullSettlerConfig(config);
        if (config.layerZero.stargateAdapter == address(0)) {
            revert DeploymentUtils__InvalidConfig("layerZero.stargateAdapter");
        }
        if (config.layerZero.dstEid == 0) revert DeploymentUtils__InvalidConfig("layerZero.dstEid");
    }

    /**
     * @notice Deploys RootSettler contract using config from chains.json
     * @dev Uses the current chain ID to load configuration
     * @return rootSettler The deployed RootSettler contract address
     */
    function deployRootSettler() public returns (RootSettler rootSettler) {
        uint256 chainId = block.chainid;
        DeploymentUtils.ChainConfig memory config = loadChainConfig(chainId);

        _validateRootSettlerConfig(config);

        vm.startBroadcast(_broadcaster());
        rootSettler = new RootSettler(
            config.usdcAddress,
            config.defaultAdmin,
            config.layerZero.layerZeroEndpoint,
            config.layerZero.trustedComposeOApp
        );
        vm.stopBroadcast();

        console2.log("Chain ID:", chainId);
        console2.log("RootSettler deployed at:", address(rootSettler));
        console2.log("USDC Address:", config.usdcAddress);
        console2.log("Default Admin:", config.defaultAdmin);
        console2.log("LayerZero endpoint (lzCompose msg.sender):", config.layerZero.layerZeroEndpoint);
        console2.log("Trusted compose OApp (lzCompose from):", config.layerZero.trustedComposeOApp);
    }

    /**
     * @notice Deploys LayerZeroFullSettler contract using config from chains.json
     * @dev Uses the current chain ID to load configuration
     * @return settler The deployed LayerZeroFullSettler address
     */
    function deployLayerZeroSettler() public returns (LayerZeroFullSettler settler) {
        uint256 chainId = block.chainid;
        DeploymentUtils.ChainConfig memory config = loadChainConfig(chainId);
        uint256 subtensorChainId = _subtensorChainId();

        _validateLayerZeroConfig(config);

        vm.startBroadcast(_broadcaster());

        settler = new LayerZeroFullSettler(
            config.usdcAddress,
            config.settlementChainId,
            config.settlementChainUsdcAddress,
            config.wethAddress,
            config.defaultAdmin,
            config.rootSettlerAddress,
            subtensorChainId,
            config.layerZero.stargateAdapter,
            config.layerZero.dstEid
        );

        vm.stopBroadcast();

        console2.log("Chain ID:", chainId);
        console2.log("LayerZeroFullSettler deployed at:", address(settler));
        console2.log("USDC Address:", config.usdcAddress);
        console2.log("Settlement Chain ID:", config.settlementChainId);
        console2.log("Subtensor Chain ID:", subtensorChainId);
        console2.log("Root Settler Address:", config.rootSettlerAddress);
        console2.log("Stargate Adapter:", config.layerZero.stargateAdapter);
        console2.log("Destination EID:", config.layerZero.dstEid);
        console2.log("Slippage BPS:", config.layerZero.slippageBps);
        console2.log("Default Admin:", config.defaultAdmin);
    }

    /**
     * @notice Deploys SettlementChainFullSettler contract using config from chains.json
     * @dev Uses the current chain ID to load configuration
     * @return settler The deployed SettlementChainFullSettler address
     */
    function deploySettlementChainSettler() public returns (SettlementChainFullSettler settler) {
        uint256 chainId = block.chainid;
        DeploymentUtils.ChainConfig memory config = loadChainConfig(chainId);
        uint256 subtensorChainId = _subtensorChainId();

        _validateFullSettlerConfig(config);

        vm.startBroadcast(_broadcaster());

        settler = new SettlementChainFullSettler(
            config.usdcAddress,
            config.settlementChainId,
            config.settlementChainUsdcAddress,
            config.wethAddress,
            config.defaultAdmin,
            config.rootSettlerAddress,
            subtensorChainId
        );

        vm.stopBroadcast();

        console2.log("Chain ID:", chainId);
        console2.log("SettlementChainFullSettler deployed at:", address(settler));
        console2.log("USDC Address:", config.usdcAddress);
        console2.log("Settlement Chain ID:", config.settlementChainId);
        console2.log("Subtensor Chain ID:", subtensorChainId);
        console2.log("Root Settler Address:", config.rootSettlerAddress);
        console2.log("Default Admin:", config.defaultAdmin);
    }

    /**
     * @notice Deploys TaoFullSettler contract using config from chains.json (same config as LayerZero).
     * @dev Uses the current chain ID to load configuration. TaoFullSettler extends LayerZeroFullSettler with Bittensor staking.
     * @return settler The deployed TaoFullSettler address
     */
    function deployTaoSettler() public returns (TaoFullSettler settler) {
        uint256 chainId = block.chainid;
        DeploymentUtils.ChainConfig memory config = loadChainConfig(chainId);
        uint256 subtensorChainId = _subtensorChainId();

        _validateLayerZeroConfig(config);

        vm.startBroadcast(_broadcaster());

        settler = new TaoFullSettler(
            config.usdcAddress,
            config.settlementChainId,
            config.settlementChainUsdcAddress,
            config.wethAddress,
            config.defaultAdmin,
            config.rootSettlerAddress,
            subtensorChainId,
            config.layerZero.stargateAdapter,
            config.layerZero.dstEid
        );

        vm.stopBroadcast();

        console2.log("Chain ID:", chainId);
        console2.log("TaoFullSettler deployed at:", address(settler));
        console2.log("USDC Address:", config.usdcAddress);
        console2.log("Settlement Chain ID:", config.settlementChainId);
        console2.log("Subtensor Chain ID:", subtensorChainId);
        console2.log("Root Settler Address:", config.rootSettlerAddress);
        console2.log("Stargate Adapter:", config.layerZero.stargateAdapter);
        console2.log("Destination EID:", config.layerZero.dstEid);
        console2.log("Slippage BPS:", config.layerZero.slippageBps);
        console2.log("Default Admin:", config.defaultAdmin);
    }
}
