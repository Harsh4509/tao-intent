// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {console2} from "forge-std/console2.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {DeploySettlers} from "../../script/DeploySettlers.s.sol";
import {DeploymentUtils} from "../../script/utils/DeploymentUtils.s.sol";
import {FullSettler} from "../../src/contracts/FullSettler.sol";
import {OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {SettlerCommonLib} from "../../src/libraries/SettlerCommonLib.sol";
import {ForkEnvConfig} from "./env/ForkEnvConfig.sol";

/// @dev Shared helpers for multi-env fork tests. Env binders implement `_bindForkEnv()`.
abstract contract ForkTestBase is Test {
    using SettlerCommonLib for IFullSettler.OrderData;

    ForkEnvConfig internal forkEnv;
    DeploymentUtils.ChainConfig internal originConfig;
    DeploymentUtils.ChainConfig internal destConfig;
    DeploymentUtils.ChainConfig internal rootConfig;

    DeploySettlers internal deployScript;

    uint256 internal originForkId;
    uint256 internal destForkId;
    uint256 internal rootForkId;

    /// @dev Implemented by TestnetForkConfig / MainnetForkConfig.
    function _bindForkEnv() internal virtual;

    function setUpForkBase() internal {
        deployScript = new DeploySettlers();
    }

    /// @dev Bind env matrix, then load origin/dest/root configs from chains.json.
    function setUpForkSuite() internal {
        setUpForkBase();
        _bindForkEnv();
        originConfig = _loadConfig(forkEnv.originChainId);
        destConfig = _loadConfig(forkEnv.destChainId);
        rootConfig = _loadConfig(forkEnv.rootChainId);
    }

    function _requireEnv(
        string memory envKey
    ) internal returns (string memory value) {
        value = vm.envOr(envKey, string(""));
        if (bytes(value).length == 0) {
            vm.skip(true);
        }
    }

    function _loadConfig(
        uint256 chainId
    ) internal view returns (DeploymentUtils.ChainConfig memory) {
        return deployScript.loadChainConfig(chainId);
    }

    function _requireOperationalRoles(
        DeploymentUtils.OperationalRolesConfig memory roles
    ) internal {
        if (roles.solver == address(0) || roles.bridger == address(0) || roles.refunder == address(0)) {
            if (_isTestnetForkEnv()) {
                revert("ForkTestBase: operationalRoles not configured");
            }
            console2.log("SKIP: operationalRoles not configured for mainnet fork");
            vm.skip(true);
        }
    }

    function _requireRootOperationalRoles(
        DeploymentUtils.OperationalRolesConfig memory roles
    ) internal {
        if (roles.proposer == address(0) || roles.disputeResolver == address(0)) {
            if (_isTestnetForkEnv()) {
                revert("ForkTestBase: root operationalRoles not configured");
            }
            console2.log("SKIP: root operationalRoles not configured for mainnet fork");
            vm.skip(true);
        }
    }

    function _requirePauserRole(
        DeploymentUtils.OperationalRolesConfig memory roles
    ) internal {
        if (roles.pauser == address(0)) {
            if (_isTestnetForkEnv()) {
                revert("ForkTestBase: pauser operationalRole not configured");
            }
            console2.log("SKIP: pauser operationalRole not configured for mainnet fork");
            vm.skip(true);
        }
    }

    function _isTestnetForkEnv() internal view returns (bool) {
        return forkEnv.destChainId == 945;
    }

    /// @dev Skip when chains.json has no deployed WETH/USDC pool for the origin chain.
    function _requireOriginWethUsdcPool() internal {
        address pool = originConfig.wethUsdcPoolAddress;
        if (pool == address(0) || pool.code.length == 0) {
            console2.log("SKIP: WETH/USDC pool not configured or not deployed on origin chain");
            vm.skip(true);
        }
    }

    function _fundToken(
        address token,
        address account,
        uint256 amount
    ) internal {
        (bool minted,) = token.call(abi.encodeWithSignature("mint(address,uint256)", account, amount));
        if (!minted) {
            deal(token, account, amount);
        }
    }

    function _initOriginAndDestForks() internal {
        string memory originRpc = _requireEnv(forkEnv.originRpcEnv);
        string memory destRpc = _requireEnv(forkEnv.destRpcEnv);
        originForkId = vm.createFork(originRpc);
        destForkId = vm.createFork(destRpc);
    }

    function _initDestFork() internal {
        string memory destRpc = _requireEnv(forkEnv.destRpcEnv);
        destForkId = vm.createFork(destRpc);
    }

    function _selectOriginFork() internal {
        vm.selectFork(originForkId);
    }

    function _selectDestFork() internal {
        vm.selectFork(destForkId);
    }

    function _selectRootFork() internal {
        vm.selectFork(rootForkId);
    }

    function _ensureDestinationSettler(
        FullSettler originSettler,
        DeploymentUtils.ChainConfig memory originCfg,
        DeploymentUtils.ChainConfig memory destinationCfg
    ) internal {
        bytes32 configured = originSettler.chainToDestinationSettler(forkEnv.destChainId);
        bytes32 expected = bytes32(uint256(uint160(destinationCfg.fullSettler)));
        if (configured == expected) return;

        vm.prank(originCfg.defaultAdmin);
        originSettler.setDestinationSettler(forkEnv.destChainId, expected);
    }

    function _buildInputOrderData(
        DeploymentUtils.ChainConfig memory originCfg,
        address user,
        uint256 amount,
        uint256 destinationChainId,
        address outputToken,
        bytes memory subtensorData
    ) internal pure returns (IFullSettler.InputOrderData memory) {
        return IFullSettler.InputOrderData({
            user: user,
            inputTokenToSwapFrom: address(0),
            poolFee: 0,
            inputAmountToSwapFrom: 0,
            swapDeadline: 0,
            inputToken: originCfg.usdcAddress,
            inputAmount: amount,
            outputToken: outputToken,
            outputAmount: amount,
            destinationChainId: destinationChainId,
            recipient: bytes32(uint256(uint160(user))),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: subtensorData,
            refundTo: user
        });
    }

    /// @notice Opens an origin → dest no-swap USDC intent on the origin FullSettler.
    function _openCrossChainIntent(
        FullSettler originSettler,
        DeploymentUtils.ChainConfig memory originCfg,
        DeploymentUtils.ChainConfig memory destinationCfg,
        address user,
        uint256 amount,
        uint32 fillDeadline
    ) internal returns (bytes32 orderId, IFullSettler.OrderData memory orderData) {
        _ensureDestinationSettler(originSettler, originCfg, destinationCfg);

        IFullSettler.InputOrderData memory inputOrderData =
            _buildInputOrderData(originCfg, user, amount, forkEnv.destChainId, destinationCfg.usdcAddress, "");

        OnchainCrossChainOrder memory order = OnchainCrossChainOrder({
            fillDeadline: fillDeadline,
            orderDataType: originSettler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(inputOrderData)
        });

        vm.startPrank(user);
        IERC20(originCfg.usdcAddress).approve(address(originSettler), amount);
        originSettler.open(order);
        vm.stopPrank();

        uint256 nonce = originSettler.orderNonce();
        uint16 protocolFeeBps = originSettler.protocolFeeBps();
        uint256 escrowedInput = amount - (amount * protocolFeeBps) / 10_000;

        orderData = IFullSettler.OrderData({
            user: user,
            fillDeadline: fillDeadline,
            inputToken: originCfg.usdcAddress,
            inputAmount: escrowedInput,
            outputToken: destinationCfg.usdcAddress,
            outputAmount: amount,
            originChainId: forkEnv.originChainId,
            destinationChainId: forkEnv.destChainId,
            recipient: bytes32(uint256(uint160(user))),
            destinationSettler: bytes32(uint256(uint160(destinationCfg.fullSettler))),
            subtensorData: "",
            refundTo: user,
            nonce: nonce
        });
        orderId = orderData.orderIdentifier();
    }

    function _buildFillOrderData(
        DeploymentUtils.ChainConfig memory originCfg,
        DeploymentUtils.ChainConfig memory destinationCfg,
        address user,
        address recipient,
        uint256 amount,
        uint256 nonce
    ) internal view returns (IFullSettler.OrderData memory) {
        return IFullSettler.OrderData({
            user: user,
            fillDeadline: uint32(block.timestamp + 1 days),
            inputToken: originCfg.usdcAddress,
            inputAmount: amount,
            outputToken: destinationCfg.usdcAddress,
            outputAmount: amount,
            originChainId: forkEnv.originChainId,
            destinationChainId: forkEnv.destChainId,
            recipient: bytes32(uint256(uint160(recipient))),
            destinationSettler: bytes32(uint256(uint160(destinationCfg.fullSettler))),
            subtensorData: "",
            refundTo: user,
            nonce: nonce
        });
    }

    /// @dev TaoAlphaSwap on the destination (Subtensor) chain from chains.json.
    function _resolveAlphaSwapAddress() internal view returns (address) {
        return destConfig.taoAlphaSwap;
    }
}
