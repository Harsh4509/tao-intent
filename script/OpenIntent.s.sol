// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {Vm} from "forge-std/Vm.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";

import {DeploymentUtils} from "./utils/DeploymentUtils.s.sol";
import {FullSettler} from "../src/contracts/FullSettler.sol";
import {TaoFullSettler} from "../src/contracts/bridge-specific-settlers/TaoFullSettler.sol";
import {IOriginSettler, OnchainCrossChainOrder} from "../src/interfaces/external/ERC7683.sol";
import {IFullSettler} from "../src/interfaces/IFullSettler.sol";

/**
 * @title OpenIntent
 * @notice Script to open one intent on an origin settler (Scenario 2: real chain).
 * @dev Call with the desired entrypoint: --sig "runNoSwap()" or --sig "runWithSwap()".
 *      Set OPEN_INTENT_DESTINATION_CHAIN_ID (default 421614) for the settlement chain.
 *      Set OPEN_INTENT_OUTPUT_TOKEN to override the destination output token (defaults to destination chain USDC).
 *      Set OPEN_INTENT_OUTPUT_AMOUNT to override the destination output amount (defaults to input amount - 3%).
 *      runNoSwap: user pays USDC. Set OPEN_INTENT_AMOUNT (USDC, 6 decimals). Ensure setDestinationSettler was called.
 *      runWithSwap: user pays an input token, settler swaps to USDC. Set OPEN_INTENT_AMOUNT, OPEN_INTENT_SWAP_INPUT_AMOUNT (from script/js/quote-v3.js),
 *        OPEN_INTENT_INPUT_TOKEN (address of token to swap from, e.g. wETH), and optionally OPEN_INTENT_POOL_FEE (default 10000).
 *        If input token is the chain wETH and balance < required, wraps ETH. Chain config must have uniswapV3.swapRouter (and wETH in config when using wETH).
 *      runWithNativeSwap: like runWithSwap but inputTokenToSwapFrom is NATIVE_TOKEN; sends native value with open().
 *      Optional: OPEN_INTENT_MAX_PROTOCOL_FEE_BPS (default 65535), OPEN_INTENT_ALPHA_* for stake subtensorData.
 *      Optional: OPEN_INTENT_FILL_DEADLINE_OFFSET_SECONDS (default 1 day) — seconds after block.timestamp for fillDeadline.
 *      Optional: OPEN_INTENT_SWAP_DEADLINE_OFFSET_SECONDS (default 5 minutes) — seconds after block.timestamp for swapDeadline in order data.
 *      Optional: OPEN_INTENT_REFUND_TO — USDC refund recipient committed at open (default: opener/`user`). Must be non-zero;
 *        `open` also rejects the settler address.
 */
contract OpenIntent is Script, DeploymentUtils {
    uint256 public constant DEFAULT_OPEN_AMOUNT = 10 * 1e6; // 10 USDC (6 decimals)
    uint256 public constant FILL_DEADLINE_OFFSET_SECONDS = 5 minutes;
    uint256 public constant SWAP_DEADLINE_OFFSET_SECONDS = 5 minutes;
    address public constant NATIVE_TOKEN = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    struct OrderBuildContext {
        DeploymentUtils.ChainConfig origin;
        DeploymentUtils.ChainConfig destination;
        uint256 destinationChainId;
        address user;
    }

    struct SwapParams {
        address inputTokenToSwapFrom;
        uint256 inputAmountToSwapFrom;
        uint24 poolFee;
        uint256 usdcAmount;
    }

    function _getDestinationChainId() internal view returns (uint256) {
        return vm.envOr("OPEN_INTENT_DESTINATION_CHAIN_ID", uint256(421_614));
    }

    /// @notice Intent opener key: PRIVATE_KEY (exported by the open-intent shell scripts), else the
    /// INTENTS_PRIVATE_KEY_(TESTNET|MAINNET) CI secret selected by INTENT_ENV. Never the chain admin:
    /// chains.json defaultAdmin is the deployer on mainnet and must not sign CI opens.
    function _openerPrivateKey() internal view returns (uint256) {
        uint256 pk = vm.envOr("PRIVATE_KEY", uint256(0));
        if (pk != 0) {
            return pk;
        }
        string memory env = vm.envOr("INTENT_ENV", string("testnet"));
        if (keccak256(bytes(env)) == keccak256("mainnet")) {
            return vm.envUint("INTENTS_PRIVATE_KEY_MAINNET");
        }
        return vm.envUint("INTENTS_PRIVATE_KEY_TESTNET");
    }

    function _openerAddress() internal view returns (address) {
        return vm.addr(_openerPrivateKey());
    }

    /// @notice Open intent with USDC only (no swap).
    function runNoSwap() public {
        uint256 chainId = block.chainid;
        uint256 destinationChainId = _getDestinationChainId();
        (
            DeploymentUtils.ChainConfig memory config,
            DeploymentUtils.ChainConfig memory destinationConfig,
            FullSettler settler
        ) = _requireOriginConfig(chainId, destinationChainId, false);

        uint256 amount = vm.envOr("OPEN_INTENT_AMOUNT", DEFAULT_OPEN_AMOUNT);
        address user = _openerAddress();
        OrderBuildContext memory ctx = _orderBuildContext(config, destinationConfig, destinationChainId, user);
        OnchainCrossChainOrder memory order = _buildOnchainOrder(settler, _buildOrderNoSwap(ctx, amount));

        console2.log("Mode: no swap (USDC)");
        console2.log("Chain ID:", chainId);
        console2.log("Origin settler:", address(settler));
        console2.log("USDC Address:", config.usdcAddress);
        console2.log("Amount:", amount);
        console2.log("Fill deadline:", order.fillDeadline);
        console2.log("User:", user);

        // Try mint without broadcasting so we never broadcast a tx that reverts (e.g. FiatToken "caller is not a minter").
        uint256 balance = IERC20(config.usdcAddress).balanceOf(user);

        bool mintSucceeds;
        if (balance < amount) {
            vm.prank(user);
            // Mint 100x to avoid having to mint too often
            (mintSucceeds,) =
                config.usdcAddress.call(abi.encodeWithSignature("mint(address,uint256)", user, amount * 100));
        }

        vm.startBroadcast(_openerPrivateKey());
        _ensureDestinationSettler(settler, destinationChainId, destinationConfig);

        if (balance < amount && mintSucceeds) {
            (bool mintMoreSucceeds,) =
                config.usdcAddress.call(abi.encodeWithSignature("mint(address,uint256)", user, amount));
            mintSucceeds = mintMoreSucceeds;
        }
        balance = IERC20(config.usdcAddress).balanceOf(user);
        console2.log("User USDC balance:", balance);
        if (balance < amount) {
            revert DeploymentUtils__InvalidConfig("User does not have enough USDC");
        }

        IERC20(config.usdcAddress).approve(address(settler), amount);
        _openAndLog(settler, order, 0);
        vm.stopBroadcast();
    }

    /// @notice Open intent with native-token sentinel input -> USDC swap (msg.value = swap input).
    function runWithNativeSwap() public {
        uint256 chainId = block.chainid;
        uint256 destinationChainId = _getDestinationChainId();
        (
            DeploymentUtils.ChainConfig memory config,
            DeploymentUtils.ChainConfig memory destinationConfig,
            FullSettler settler
        ) = _requireOriginConfig(chainId, destinationChainId, true);

        uint256 amount = vm.envOr("OPEN_INTENT_AMOUNT", DEFAULT_OPEN_AMOUNT);
        uint256 inputAmount = vm.envOr("OPEN_INTENT_SWAP_INPUT_AMOUNT", uint256(0));
        if (inputAmount == 0) {
            revert DeploymentUtils__InvalidConfig("OPEN_INTENT_SWAP_INPUT_AMOUNT required for native swap (run script/js/quote-v3.js first)");
        }
        address user = _openerAddress();
        OrderBuildContext memory ctx = _orderBuildContext(config, destinationConfig, destinationChainId, user);
        SwapParams memory swap = SwapParams({
            inputTokenToSwapFrom: NATIVE_TOKEN,
            inputAmountToSwapFrom: inputAmount,
            poolFee: uint24(vm.envOr("OPEN_INTENT_POOL_FEE", uint256(10_000))),
            usdcAmount: amount
        });
        OnchainCrossChainOrder memory order = _buildOnchainOrder(settler, _buildOrderWithSwap(ctx, swap));

        console2.log("Mode: native swap (native -> USDC)");
        console2.log("Chain ID:", chainId);
        console2.log("Native input amount:", inputAmount);

        vm.startBroadcast(_openerPrivateKey());
        if (settler.router() == address(0)) {
            settler.setRouter(config.routerAddress);
        }
        _ensureDestinationSettler(settler, destinationChainId, destinationConfig);
        _openAndLog(settler, order, inputAmount);
        vm.stopBroadcast();
    }

    /// @notice Open intent with input-token -> USDC swap. If input token is chain wETH, wraps ETH when balance is below required.
    function runWithSwap() public {
        uint256 chainId = block.chainid;
        uint256 destinationChainId = _getDestinationChainId();
        (
            DeploymentUtils.ChainConfig memory config,
            DeploymentUtils.ChainConfig memory destinationConfig,
            FullSettler settler
        ) = _requireOriginConfig(chainId, destinationChainId, true);

        (OnchainCrossChainOrder memory order, address user, address inputToken, uint256 inputAmount, uint256 amount) =
            _buildOnchainOrderWithSwap(settler, config, destinationConfig, destinationChainId);

        console2.log("Mode: swap (input token -> USDC)");
        console2.log("Chain ID:", chainId);
        console2.log("Origin settler:", address(settler));
        console2.log("Input token:", inputToken);
        console2.log("Input amount:", inputAmount);
        console2.log("USDC amount (min out):", amount);
        console2.log("Pool fee:", vm.envOr("OPEN_INTENT_POOL_FEE", uint256(10_000)));
        console2.log("User:", user);

        vm.startBroadcast(_openerPrivateKey());

        if (settler.router() == address(0)) {
            settler.setRouter(config.routerAddress);
            console2.log("Router set:", config.routerAddress);
        }
        _ensureDestinationSettler(settler, destinationChainId, destinationConfig);
        if (inputToken == config.wethAddress && config.wethAddress != address(0)) {
            _wrapWethIfNeeded(user, config.wethAddress, inputAmount);
        }

        IERC20(inputToken).approve(address(settler), inputAmount);
        _openAndLog(settler, order, 0);
        vm.stopBroadcast();
    }

    function _openAndLog(
        FullSettler settler,
        OnchainCrossChainOrder memory order,
        uint256 value
    ) internal {
        address settlerAddr = address(settler);
        vm.recordLogs();
        settler.open{value: value}(order);

        bytes32 orderId;
        Vm.Log[] memory entries = vm.getRecordedLogs();
        for (uint256 i = entries.length; i > 0; i--) {
            Vm.Log memory entry = entries[i - 1];
            if (entry.emitter != settlerAddr || entry.topics.length < 2) continue;
            orderId = entry.topics[1];
            break;
        }

        // Tx hash is parsed post-broadcast by the calling script (forge stdout or broadcast/run-*.json).
        // vm.getBroadcasts reads from disk and is not available during script execution.
        console2.log("INTENT_OPEN_RESULT orderId=%s", vm.toString(orderId));
    }

    function _maxProtocolFeeBpsFromEnv() internal view returns (uint16) {
        return uint16(vm.envOr("OPEN_INTENT_MAX_PROTOCOL_FEE_BPS", type(uint16).max));
    }

    /// @dev `OPEN_INTENT_REFUND_TO` when set; otherwise the order `user`. Rejects address(0).
    function _refundToFromEnv(
        address user
    ) internal view returns (address) {
        address refundTo = vm.envOr("OPEN_INTENT_REFUND_TO", user);
        if (refundTo == address(0)) revert DeploymentUtils__InvalidConfig("OPEN_INTENT_REFUND_TO");
        return refundTo;
    }

    function _subtensorDataFromEnv() internal view returns (bytes memory) {
        TaoFullSettler.SubtensorOperation operation = _subtensorOperationFromEnv();
        if (operation == TaoFullSettler.SubtensorOperation.None) {
            return "";
        }

        if (operation == TaoFullSettler.SubtensorOperation.AlphaStake) {
            TaoFullSettler.SubtensorData memory asd = TaoFullSettler.SubtensorData({
                operationType: TaoFullSettler.SubtensorOperation.AlphaStake,
                netuid: uint32(_envUintOrLegacy("OPEN_INTENT_SUBTENSOR_NETUID", "OPEN_INTENT_ALPHA_NETUID")),
                delegatorHotkey: _envBytes32OrLegacy(
                    "OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY", "OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY"
                ),
                recipientColdkey: _envBytes32OrLegacy(
                    "OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY", "OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY"
                ),
                amount: _envUintOrLegacy("OPEN_INTENT_SUBTENSOR_AMOUNT", "OPEN_INTENT_ALPHA_AMOUNT")
            });
            return abi.encode(asd);
        }

        TaoFullSettler.SubtensorData memory transferData = TaoFullSettler.SubtensorData({
            operationType: TaoFullSettler.SubtensorOperation.TransferTao,
            netuid: 0,
            delegatorHotkey: bytes32(0),
            recipientColdkey: _envBytes32OrLegacy(
                "OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY", "OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY"
            ),
            amount: 0
        });
        return abi.encode(transferData);
    }

    function _subtensorOperationFromEnv() internal view returns (TaoFullSettler.SubtensorOperation) {
        string memory raw = _envStringOrLegacy("OPEN_INTENT_SUBTENSOR_OPERATION", "OPEN_INTENT_ALPHA_IS_STAKE");
        bytes memory lower = bytes(raw);
        if (lower.length == 0) {
            return TaoFullSettler.SubtensorOperation.None;
        }
        if (
            keccak256(lower) == keccak256("alpha_stake") || keccak256(lower) == keccak256("stake")
                || keccak256(lower) == keccak256("true") || keccak256(lower) == keccak256("TRUE")
                || keccak256(lower) == keccak256("1")
        ) {
            return TaoFullSettler.SubtensorOperation.AlphaStake;
        }
        if (keccak256(lower) == keccak256("transfer_tao") || keccak256(lower) == keccak256("2")) {
            return TaoFullSettler.SubtensorOperation.TransferTao;
        }
        if (
            keccak256(lower) == keccak256("none") || keccak256(lower) == keccak256("false")
                || keccak256(lower) == keccak256("FALSE") || keccak256(lower) == keccak256("0")
        ) {
            return TaoFullSettler.SubtensorOperation.None;
        }
        revert DeploymentUtils__InvalidConfig("OPEN_INTENT_SUBTENSOR_OPERATION invalid");
    }

    function _envUintOrLegacy(
        string memory primary,
        string memory legacy
    ) internal view returns (uint256) {
        try vm.envUint(primary) returns (uint256 value) {
            return value;
        } catch {
            return vm.envUint(legacy);
        }
    }

    function _envBytes32OrLegacy(
        string memory primary,
        string memory legacy
    ) internal view returns (bytes32) {
        try vm.envBytes32(primary) returns (bytes32 value) {
            return value;
        } catch {
            return vm.envBytes32(legacy);
        }
    }

    function _envStringOrLegacy(
        string memory primary,
        string memory legacy
    ) internal view returns (string memory) {
        try vm.envString(primary) returns (string memory value) {
            return value;
        } catch {
            try vm.envString(legacy) returns (string memory legacyValue) {
                return legacyValue;
            } catch {
                return "";
            }
        }
    }

    /// @dev Builds onchain order for swap path; reads env inside to avoid stack-too-deep in runWithSwap.
    function _buildOnchainOrderWithSwap(
        FullSettler settler,
        DeploymentUtils.ChainConfig memory config,
        DeploymentUtils.ChainConfig memory destinationConfig,
        uint256 destinationChainId
    )
        internal
        view
        returns (
            OnchainCrossChainOrder memory order,
            address user,
            address inputToken,
            uint256 inputAmount,
            uint256 amount
        )
    {
        amount = vm.envOr("OPEN_INTENT_AMOUNT", DEFAULT_OPEN_AMOUNT);
        user = _openerAddress();
        OrderBuildContext memory ctx = _orderBuildContext(config, destinationConfig, destinationChainId, user);
        SwapParams memory swap = _swapParamsFromEnv(amount);
        inputToken = swap.inputTokenToSwapFrom;
        inputAmount = swap.inputAmountToSwapFrom;
        order = _buildOnchainOrder(settler, _buildOrderWithSwap(ctx, swap));
    }

    function _requireOriginConfig(
        uint256 chainId,
        uint256 destinationChainId,
        bool requireSwapConfig
    )
        internal
        view
        returns (
            DeploymentUtils.ChainConfig memory config,
            DeploymentUtils.ChainConfig memory destinationConfig,
            FullSettler settler
        )
    {
        if (chainId == destinationChainId) {
            revert DeploymentUtils__InvalidConfig("Destination chain ID is the same as the origin chain ID");
        }
        config = loadChainConfig(chainId);
        destinationConfig = loadChainConfig(destinationChainId);

        if (destinationConfig.usdcAddress == address(0)) {
            revert DeploymentUtils__InvalidConfig("destination chain usdcAddress not set");
        }
        // Settlement-only chains have no FullSettler, so nothing can fill there.
        if (destinationConfig.fullSettler == address(0)) {
            revert DeploymentUtils__InvalidConfig("destination chain fullSettler not set");
        }
        if (config.usdcAddress == address(0)) {
            revert DeploymentUtils__InvalidConfig("usdcAddress");
        }
        if (requireSwapConfig && config.routerAddress == address(0)) {
            revert DeploymentUtils__InvalidConfig("uniswapV3.swapRouter not set for swap mode");
        }
        if (config.fullSettler == address(0)) {
            revert DeploymentUtils__InvalidConfig("fullSettler");
        }

        settler = FullSettler(payable(config.fullSettler));
        if (settler.i_usdcAddress() != config.usdcAddress) {
            revert DeploymentUtils__InvalidConfig("FullSettler usdcAddress does not match chain usdcAddress");
        }
    }

    function _ensureDestinationSettler(
        FullSettler settler,
        uint256 destinationChainId,
        DeploymentUtils.ChainConfig memory destinationConfig
    ) internal {
        if (settler.chainToDestinationSettler(destinationChainId) == bytes32(0)) {
            settler.setDestinationSettler(destinationChainId, bytes32(uint256(uint160(destinationConfig.fullSettler))));
            console2.log("Destination settler set:", destinationConfig.fullSettler);
        }
    }

    function _getOutputToken(
        address defaultOutputToken
    ) internal view returns (address) {
        return vm.envOr("OPEN_INTENT_OUTPUT_TOKEN", defaultOutputToken);
    }

    function _getOutputAmount(
        uint256 inputAmount
    ) internal view returns (uint256) {
        uint256 defaultOutputAmount = Math.mulDiv(inputAmount, 9700, 10_000); // 3% room for fees and solver profit
        return vm.envOr("OPEN_INTENT_OUTPUT_AMOUNT", defaultOutputAmount);
    }

    function _orderBuildContext(
        DeploymentUtils.ChainConfig memory origin,
        DeploymentUtils.ChainConfig memory destination,
        uint256 destinationChainId,
        address user
    ) internal pure returns (OrderBuildContext memory) {
        return OrderBuildContext({
            origin: origin, destination: destination, destinationChainId: destinationChainId, user: user
        });
    }

    function _swapParamsFromEnv(
        uint256 usdcAmount
    ) internal view returns (SwapParams memory swap) {
        swap.inputAmountToSwapFrom = vm.envOr("OPEN_INTENT_SWAP_INPUT_AMOUNT", uint256(0));
        if (swap.inputAmountToSwapFrom == 0) {
            revert DeploymentUtils__InvalidConfig("OPEN_INTENT_SWAP_INPUT_AMOUNT required for swap (run script/js/quote-v3.js first)");
        }
        swap.inputTokenToSwapFrom = vm.envAddress("OPEN_INTENT_INPUT_TOKEN");
        swap.poolFee = uint24(vm.envOr("OPEN_INTENT_POOL_FEE", uint256(10_000)));
        swap.usdcAmount = usdcAmount;
    }

    function _buildOrderNoSwap(
        OrderBuildContext memory ctx,
        uint256 amount
    ) internal view returns (IFullSettler.InputOrderData memory) {
        uint256 outputAmount = _getOutputAmount(amount);
        address outputToken = _getOutputToken(ctx.destination.usdcAddress);
        IFullSettler.InputOrderData memory data = IFullSettler.InputOrderData({
            user: ctx.user,
            inputTokenToSwapFrom: address(0),
            poolFee: 0,
            inputAmountToSwapFrom: 0,
            swapDeadline: 0,
            inputToken: ctx.origin.usdcAddress,
            inputAmount: amount,
            outputToken: outputToken,
            outputAmount: outputAmount,
            destinationChainId: ctx.destinationChainId,
            recipient: bytes32(uint256(uint160(ctx.user))),
            maxProtocolFeeBps: _maxProtocolFeeBpsFromEnv(),
            subtensorData: _subtensorDataFromEnv(),
            refundTo: _refundToFromEnv(ctx.user)
        });
        console2.log("InputOrderData (no swap):");
        console2.log("  user:", data.user);
        console2.log("  inputTokenToSwapFrom:", data.inputTokenToSwapFrom);
        console2.log("  poolFee:", data.poolFee);
        console2.log("  inputAmountToSwapFrom:", data.inputAmountToSwapFrom);
        console2.log("  inputToken:", data.inputToken);
        console2.log("  inputAmount:", data.inputAmount);
        console2.log("  outputToken:", data.outputToken);
        console2.log("  outputAmount:", data.outputAmount);
        console2.log("  destinationChainId:", data.destinationChainId);
        console2.log("  refundTo:", data.refundTo);
        return data;
    }

    function _buildOrderWithSwap(
        OrderBuildContext memory ctx,
        SwapParams memory swap
    ) internal view returns (IFullSettler.InputOrderData memory) {
        uint256 outputAmount = _getOutputAmount(swap.usdcAmount);
        address outputToken = _getOutputToken(ctx.destination.usdcAddress);
        IFullSettler.InputOrderData memory data = IFullSettler.InputOrderData({
            user: ctx.user,
            inputTokenToSwapFrom: swap.inputTokenToSwapFrom,
            poolFee: swap.poolFee,
            inputAmountToSwapFrom: swap.inputAmountToSwapFrom,
            swapDeadline: uint32(block.timestamp + _swapDeadlineOffsetFromEnv()),
            inputToken: ctx.origin.usdcAddress,
            inputAmount: swap.usdcAmount,
            outputToken: outputToken,
            outputAmount: outputAmount,
            destinationChainId: ctx.destinationChainId,
            recipient: bytes32(uint256(uint160(ctx.user))),
            maxProtocolFeeBps: _maxProtocolFeeBpsFromEnv(),
            subtensorData: _subtensorDataFromEnv(),
            refundTo: _refundToFromEnv(ctx.user)
        });
        console2.log("InputOrderData (with swap):");
        console2.log("  user:", data.user);
        console2.log("  inputTokenToSwapFrom:", data.inputTokenToSwapFrom);
        console2.log("  poolFee:", data.poolFee);
        console2.log("  inputAmountToSwapFrom:", data.inputAmountToSwapFrom);
        console2.log("  inputToken:", data.inputToken);
        console2.log("  inputAmount:", data.inputAmount);
        console2.log("  outputToken:", data.outputToken);
        console2.log("  outputAmount:", data.outputAmount);
        console2.log("  destinationChainId:", data.destinationChainId);
        console2.log("  refundTo:", data.refundTo);
        return data;
    }

    function _fillDeadlineOffsetFromEnv() internal view returns (uint256) {
        return vm.envOr("OPEN_INTENT_FILL_DEADLINE_OFFSET_SECONDS", FILL_DEADLINE_OFFSET_SECONDS);
    }

    function _swapDeadlineOffsetFromEnv() internal view returns (uint256) {
        return vm.envOr("OPEN_INTENT_SWAP_DEADLINE_OFFSET_SECONDS", SWAP_DEADLINE_OFFSET_SECONDS);
    }

    function _buildOnchainOrder(
        FullSettler settler,
        IFullSettler.InputOrderData memory inputOrderData
    ) internal view returns (OnchainCrossChainOrder memory) {
        return OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + _fillDeadlineOffsetFromEnv()),
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(inputOrderData)
        });
    }

    /// @dev Logs order IDs from Open events captured during simulation (call vm.recordLogs() before open()).
    ///      The on-chain orderId includes the settler's global orderNonce at execution time, so if another
    ///      open() lands between simulation and broadcast the actual ID differs; the broadcast receipt
    ///      (parsed by the calling shell script) is authoritative.
    function _logRecordedOrderIds() internal view {
        Vm.Log[] memory logs = vm.getRecordedLogs();
        bool found;
        for (uint256 i = 0; i < logs.length; i++) {
            if (logs[i].topics[0] == IOriginSettler.Open.selector) {
                console2.log("Order ID (simulated):", vm.toString(logs[i].topics[1]));
                found = true;
            }
        }
        if (!found) {
            console2.log("Order ID: no Open event recorded in simulation");
        }
    }
}
