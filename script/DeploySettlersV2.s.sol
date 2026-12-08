// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/Script.sol";
import {stdJson} from "forge-std/StdJson.sol";

import {DeploymentUtils} from "./utils/DeploymentUtils.s.sol";
import {RootSettlerV2} from "../src/contracts/RootSettlerV2.sol";
import {OftFullSettlerV2} from "../src/contracts/bridge-specific-settlers/OftFullSettlerV2.sol";
import {SettlementChainFullSettlerV2} from "../src/contracts/bridge-specific-settlers/SettlementChainFullSettlerV2.sol";

/// @notice Deploys the V2 mesh from `script/config/chains.json`.
/// @dev The V2 mesh has its own root (`rootSettlerV2Address`). A root registers one settler per origin chain
///      (`chainSettlers`), and `lzCompose` only accepts funds from that settler, so V1 and V2 settlers on the same
///      chain cannot share a root. `TaoFullSettlerV2` on Subtensor is deployed by `script/deploy-tao-settler-v2.sh`,
///      because `forge script` fails there (no prevrandao in block headers).
contract DeploySettlersV2 is DeploymentUtils {
    using stdJson for string;

    function _subtensorChainId() internal view returns (uint256) {
        uint256 subtensorChainId = vm.envUint("SUBTENSOR_CHAIN_ID");
        if (subtensorChainId == 0) revert DeploymentUtils__InvalidConfig("SUBTENSOR_CHAIN_ID");
        return subtensorChainId;
    }

    /// @dev The settlement-chain settler never bridges, but the V2 constructor rejects a zero `dstEid`. V1 records
    ///      `dstEid` 0 there, so fall back to the chain's own LayerZero EID from `chains.meta.json`.
    function _dstEid(
        uint256 chainId,
        uint32 configured
    ) internal view returns (uint32) {
        if (configured != 0) return configured;
        string memory meta = vm.readFile(string.concat(vm.projectRoot(), "/script/config/chains.meta.json"));
        uint256 lzEid = meta.readUint(string.concat(".chains.", vm.toString(chainId), ".lzEid"));
        if (lzEid == 0) revert DeploymentUtils__InvalidConfig("chains.meta lzEid");
        return uint32(lzEid);
    }

    function _validateSettlerV2Config(
        DeploymentUtils.ChainConfig memory config
    ) internal pure {
        if (config.usdcAddress == address(0)) revert DeploymentUtils__InvalidConfig("usdcAddress");
        if (config.defaultAdmin == address(0)) revert DeploymentUtils__InvalidConfig("defaultAdmin");
        if (config.settlementChainUsdcAddress == address(0)) {
            revert DeploymentUtils__InvalidConfig("settlementChainUsdcAddress");
        }
        if (config.rootSettlerV2Address == address(0)) revert DeploymentUtils__InvalidConfig("rootSettlerV2Address");
        if (config.layerZero.stargateAdapter == address(0)) {
            revert DeploymentUtils__InvalidConfig("layerZero.stargateAdapter");
        }
        // Both set, or both unset on a chain with no wst OFTs.
        if ((config.wstTao == address(0)) != (config.wstAlphaRegistry == address(0))) {
            revert DeploymentUtils__InvalidConfig("wstTao / wstAlphaRegistry");
        }
    }

    /**
     * @notice Deploys the V2 root on the settlement chain.
     * @dev Bond token is `usdcAddress`; the trusted compose OApp is `layerZero.trustedComposeOApp` (the OFT).
     */
    function deployRootSettlerV2() public returns (RootSettlerV2 rootSettler) {
        uint256 chainId = block.chainid;
        DeploymentUtils.ChainConfig memory config = loadChainConfig(chainId);

        if (config.usdcAddress == address(0)) revert DeploymentUtils__InvalidConfig("usdcAddress");
        if (config.defaultAdmin == address(0)) revert DeploymentUtils__InvalidConfig("defaultAdmin");
        if (config.layerZero.layerZeroEndpoint == address(0)) {
            revert DeploymentUtils__InvalidConfig("layerZero.layerZeroEndpoint");
        }
        if (config.layerZero.trustedComposeOApp == address(0)) {
            revert DeploymentUtils__InvalidConfig("layerZero.trustedComposeOApp");
        }

        vm.startBroadcast(_broadcaster());
        rootSettler = new RootSettlerV2(
            config.usdcAddress,
            config.defaultAdmin,
            config.layerZero.layerZeroEndpoint,
            config.layerZero.trustedComposeOApp
        );
        vm.stopBroadcast();

        console2.log("Chain ID:", chainId);
        console2.log("RootSettlerV2 deployed at:", address(rootSettler));
        console2.log("USDC Address:", config.usdcAddress);
        console2.log("Default Admin:", config.defaultAdmin);
        console2.log("LayerZero endpoint (lzCompose msg.sender):", config.layerZero.layerZeroEndpoint);
        console2.log("Trusted compose OApp (lzCompose from):", config.layerZero.trustedComposeOApp);
    }

    /**
     * @notice Deploys `OftFullSettlerV2` on an origin chain that bridges to the settlement chain over the OFT.
     */
    function deployOftSettlerV2() public returns (OftFullSettlerV2 settler) {
        uint256 chainId = block.chainid;
        DeploymentUtils.ChainConfig memory config = loadChainConfig(chainId);
        uint256 subtensorChainId = _subtensorChainId();

        _validateSettlerV2Config(config);
        if (config.layerZero.dstEid == 0) revert DeploymentUtils__InvalidConfig("layerZero.dstEid");

        vm.startBroadcast(_broadcaster());
        settler = new OftFullSettlerV2(
            config.usdcAddress,
            config.settlementChainId,
            config.settlementChainUsdcAddress,
            config.wethAddress,
            config.defaultAdmin,
            config.rootSettlerV2Address,
            subtensorChainId,
            config.layerZero.stargateAdapter,
            config.layerZero.dstEid,
            config.wstTao,
            config.wstAlphaRegistry
        );
        vm.stopBroadcast();

        _logSettler("OftFullSettlerV2", address(settler), config, subtensorChainId, config.layerZero.dstEid);
    }

    /**
     * @notice Deploys `SettlementChainFullSettlerV2` on the settlement chain. It credits the root locally.
     */
    function deploySettlementChainSettlerV2() public returns (SettlementChainFullSettlerV2 settler) {
        uint256 chainId = block.chainid;
        DeploymentUtils.ChainConfig memory config = loadChainConfig(chainId);
        uint256 subtensorChainId = _subtensorChainId();

        _validateSettlerV2Config(config);
        if (config.settlementChainId != chainId) revert DeploymentUtils__InvalidConfig("settlementChainId");
        uint32 dstEid = _dstEid(chainId, config.layerZero.dstEid);

        vm.startBroadcast(_broadcaster());
        settler = new SettlementChainFullSettlerV2(
            config.usdcAddress,
            config.settlementChainId,
            config.settlementChainUsdcAddress,
            config.wethAddress,
            config.defaultAdmin,
            config.rootSettlerV2Address,
            subtensorChainId,
            config.layerZero.stargateAdapter,
            dstEid,
            config.wstTao,
            config.wstAlphaRegistry
        );
        vm.stopBroadcast();

        _logSettler("SettlementChainFullSettlerV2", address(settler), config, subtensorChainId, dstEid);
    }

    function _logSettler(
        string memory name,
        address settler,
        DeploymentUtils.ChainConfig memory config,
        uint256 subtensorChainId,
        uint32 dstEid
    ) internal view {
        console2.log("Chain ID:", block.chainid);
        console2.log(string.concat(name, " deployed at:"), settler);
        console2.log("USDC Address:", config.usdcAddress);
        console2.log("Settlement Chain ID:", config.settlementChainId);
        console2.log("Subtensor Chain ID:", subtensorChainId);
        console2.log("Root Settler V2 Address:", config.rootSettlerV2Address);
        console2.log("Stargate Adapter:", config.layerZero.stargateAdapter);
        console2.log("Destination EID:", dstEid);
        console2.log("wstTao:", config.wstTao);
        console2.log("wstAlphaRegistry:", config.wstAlphaRegistry);
        console2.log("Default Admin:", config.defaultAdmin);
    }
}
