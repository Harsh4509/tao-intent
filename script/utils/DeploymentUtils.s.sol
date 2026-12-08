// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script} from "forge-std/Script.sol";
import {console2} from "forge-std/console2.sol";
import {stdJson} from "forge-std/StdJson.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IWETH9} from "../../src/interfaces/external/IWETH9.sol";

abstract contract DeploymentUtils is Script {
    using stdJson for string;

    error DeploymentUtils__ChainConfigNotFound(uint256 chainId);
    error DeploymentUtils__InvalidConfig(string field);

    struct ChainConfig {
        address usdcAddress;
        address wethAddress;
        uint256 settlementChainId;
        address settlementChainUsdcAddress;
        address rootSettlerAddress;
        address fullSettler;
        /// @dev V2 mesh root. Its own root, so V1 and V2 settlers on one chain each own `chainSettlers[chainId]` there.
        address rootSettlerV2Address;
        address batchExecutor;
        address routerAddress;
        uint24 defaultPoolFee;
        address wethUsdcPoolAddress;
        address defaultAdmin;
        address taoAlphaSwap;
        address taoAlphaSwapV2;
        address wstTao;
        address wstAlphaRegistry;
        address gammaHelper;
        LayerZeroConfig layerZero;
        OperationalRolesConfig operationalRoles;
    }

    struct LayerZeroConfig {
        address stargateAdapter;
        uint32 dstEid;
        uint16 slippageBps;
        /// @dev LayerZero V2 endpoint on this chain (must call `RootSettler.lzCompose`).
        address layerZeroEndpoint;
        /// @dev Trusted OFT/OApp that queues compose to RootSettler (`lzCompose` `from`).
        address trustedComposeOApp;
    }

    /// @dev Operational keys from TestnetDeploy.md (`grant_settler_roles` + deploy-time refunder).
    struct OperationalRolesConfig {
        address solver;
        address bridger;
        address refunder;
        address proposer;
        address disputeResolver;
        address pauser;
        address feeClaimer;
    }

    /**
     * @notice Loads chain configuration from JSON file based on chain ID
     * @param chainId The chain ID to load configuration for
     * @return config The loaded chain configuration
     */
    function loadChainConfig(
        uint256 chainId
    ) public view returns (ChainConfig memory config) {
        string memory root = vm.projectRoot();
        string memory configPath = string.concat(root, "/script/config/chains.json");
        string memory json = vm.readFile(configPath);
        string memory chainKey = vm.toString(chainId);

        // Check if chain config exists
        string memory chainPath = string.concat(".", chainKey);
        if (!json.keyExists(chainPath)) {
            revert DeploymentUtils__ChainConfigNotFound(chainId);
        }

        // Load common config
        config.usdcAddress = json.readAddress(string.concat(chainPath, ".usdcAddress"));
        config.wethAddress = json.readAddress(string.concat(chainPath, ".wETH"));
        config.settlementChainId = json.readUint(string.concat(chainPath, ".settlementChainId"));
        config.settlementChainUsdcAddress = json.readAddress(string.concat(chainPath, ".settlementChainUsdcAddress"));
        config.rootSettlerAddress = json.readAddress(string.concat(chainPath, ".rootSettlerAddress"));
        config.fullSettler = json.readAddress(string.concat(chainPath, ".fullSettler"));
        config.batchExecutor = json.readAddress(string.concat(chainPath, ".batchExecutor"));
        config.routerAddress = json.readAddress(string.concat(chainPath, ".uniswapV3.swapRouter"));

        string memory uniPath = string.concat(chainPath, ".uniswapV3");
        if (json.keyExists(string.concat(uniPath, ".defaultFee"))) {
            config.defaultPoolFee = uint24(json.readUint(string.concat(uniPath, ".defaultFee")));
        }
        string memory genericPool = string.concat(uniPath, ".wethUsdcPool");
        if (json.keyExists(genericPool)) {
            config.wethUsdcPoolAddress = json.readAddress(genericPool);
        } else if (config.defaultPoolFee != 0) {
            string memory feePool = string.concat(uniPath, ".wethUsdcPool", vm.toString(uint256(config.defaultPoolFee)));
            if (json.keyExists(feePool)) {
                config.wethUsdcPoolAddress = json.readAddress(feePool);
            }
        }

        config.defaultAdmin = json.readAddress(string.concat(chainPath, ".defaultAdmin"));
        config.taoAlphaSwap = json.readAddress(string.concat(chainPath, ".taoAlphaSwap"));
        config.taoAlphaSwapV2 = _readOptionalAddress(json, chainPath, ".taoAlphaSwapV2");
        config.rootSettlerV2Address = _readOptionalAddress(json, chainPath, ".rootSettlerV2Address");
        config.wstTao = _readOptionalAddress(json, chainPath, ".wstTao");
        config.wstAlphaRegistry = _readOptionalAddress(json, chainPath, ".wstAlphaRegistry");
        config.gammaHelper = _readOptionalAddress(json, chainPath, ".gammaHelper");

        // Load LayerZero config
        string memory layerZeroPath = string.concat(chainPath, ".layerZero");
        config.layerZero.stargateAdapter = json.readAddress(string.concat(layerZeroPath, ".stargateAdapter"));
        config.layerZero.dstEid = uint32(json.readUint(string.concat(layerZeroPath, ".dstEid")));
        config.layerZero.slippageBps = uint16(json.readUint(string.concat(layerZeroPath, ".slippageBps")));
        config.layerZero.layerZeroEndpoint = json.readAddress(string.concat(layerZeroPath, ".layerZeroEndpoint"));
        config.layerZero.trustedComposeOApp = json.readAddress(string.concat(layerZeroPath, ".trustedComposeOApp"));

        string memory rolesPath = string.concat(chainPath, ".operationalRoles");
        if (json.keyExists(rolesPath)) {
            address[] memory solvers = json.readAddressArray(string.concat(rolesPath, ".solver"));
            if (solvers.length == 0) revert DeploymentUtils__InvalidConfig("operationalRoles.solver");
            config.operationalRoles.solver = solvers[0];
            config.operationalRoles.bridger = json.readAddress(string.concat(rolesPath, ".bridger"));
            config.operationalRoles.refunder = json.readAddress(string.concat(rolesPath, ".refunder"));
            if (json.keyExists(string.concat(rolesPath, ".proposer"))) {
                config.operationalRoles.proposer = json.readAddress(string.concat(rolesPath, ".proposer"));
            }
            if (json.keyExists(string.concat(rolesPath, ".disputeResolver"))) {
                config.operationalRoles.disputeResolver = json.readAddress(string.concat(rolesPath, ".disputeResolver"));
            }
            if (json.keyExists(string.concat(rolesPath, ".pauser"))) {
                config.operationalRoles.pauser = json.readAddress(string.concat(rolesPath, ".pauser"));
            }
            if (json.keyExists(string.concat(rolesPath, ".feeClaimer"))) {
                config.operationalRoles.feeClaimer = json.readAddress(string.concat(rolesPath, ".feeClaimer"));
            }
        }
    }

    /// @dev Missing keys stay `address(0)`. `readAddress` reverts when the key is absent.
    function _readOptionalAddress(
        string memory json,
        string memory chainPath,
        string memory field
    ) internal view returns (address) {
        string memory path = string.concat(chainPath, field);
        if (!json.keyExists(path)) {
            return address(0);
        }
        return json.readAddress(path);
    }

    /// @notice True for known testnet chain IDs we plan to use. All other chains use msg.sender.
    /// @dev When adding a chain to chains.json, add its ID here so the script uses PRIVATE_KEY on that chain.
    function _isTestnet(
        uint256 chainId
    ) internal pure returns (bool) {
        return chainId == 31_337 || chainId == 421_614 || chainId == 11_155_111 || chainId == 11_155_420
            || chainId == 945 || chainId == 84_532;
    }

    /**
     * @notice Gets the broadcaster address based on chain ID (testnet = PRIVATE_KEY, else msg.sender).
     * @return The address to use for broadcasting transactions
     */
    function _broadcaster() internal view returns (address) {
        if (_isTestnet(block.chainid)) {
            uint256 ownerPrivateKey =
                vm.envOr("PRIVATE_KEY", uint256(0x2a871d0798f97d79848a013d4936a73bf4cc922c825d33c1cf7073dff6d409c6));
            console2.log("Runner: %s", vm.addr(ownerPrivateKey));
            return vm.addr(ownerPrivateKey);
        }
        return msg.sender;
    }

    /// @notice Wraps ETH to wETH if account's wETH balance is below required amount.
    /// @dev Call within vm.startBroadcast(account).
    function _wrapWethIfNeeded(
        address account,
        address wethAddress,
        uint256 requiredAmount
    ) internal {
        uint256 balance = IERC20(wethAddress).balanceOf(account);
        if (balance >= requiredAmount) return;
        uint256 wrapAmount = requiredAmount - balance;
        require(
            address(account).balance >= wrapAmount,
            DeploymentUtils__InvalidConfig("Not enough ETH to wrap for required wETH")
        );

        IWETH9(wethAddress).deposit{value: wrapAmount}();
        console2.log("Wrapped ETH to wETH:", wrapAmount);
    }
}
