// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import {BatchExecutor} from "../src/contracts/BatchExecutor.sol";
import {FullSettler} from "../src/contracts/FullSettler.sol";
import {IFullSettler} from "../src/interfaces/IFullSettler.sol";
import {OnchainCrossChainOrder} from "../src/interfaces/external/ERC7683.sol";
import {OpenIntent} from "./OpenIntent.s.sol";
import {DeploymentUtils} from "./utils/DeploymentUtils.s.sol";

/// @notice Opens multiple no-swap intents in one EIP-7702 batch transaction.
contract OpenIntentBurstBatch is OpenIntent {
    using MessageHashUtils for bytes32;

    function runNoSwapBatch() public {
        uint256 userPrivateKey = vm.envUint("PRIVATE_KEY");
        address user = vm.addr(userPrivateKey);

        uint256 chainId = block.chainid;
        uint256 destinationChainId = _getDestinationChainId();
        (
            DeploymentUtils.ChainConfig memory config,
            DeploymentUtils.ChainConfig memory destinationConfig,
            FullSettler settler
        ) = _requireOriginConfig(chainId, destinationChainId, false);

        uint256 intentCount = vm.envOr("OPEN_INTENT_BATCH_COUNT", uint256(10));
        require(intentCount > 0, DeploymentUtils__InvalidConfig("OPEN_INTENT_BATCH_COUNT"));

        uint256 amount = vm.envOr("OPEN_INTENT_AMOUNT", DEFAULT_OPEN_AMOUNT);
        uint256 totalAmount = amount * intentCount;
        OrderBuildContext memory ctx = _orderBuildContext(config, destinationConfig, destinationChainId, user);
        OnchainCrossChainOrder memory order = _buildOnchainOrder(settler, _buildOrderNoSwap(ctx, amount));

        console2.log("Mode: no swap burst batch (USDC)");
        console2.log("Chain ID:", chainId);
        console2.log("Origin settler:", address(settler));
        console2.log("Batch executor user:", user);
        console2.log("Intent count:", intentCount);
        console2.log("Amount per intent:", amount);
        console2.log("Total USDC required:", totalAmount);

        BatchExecutor executor = _loadOrDeployExecutor(userPrivateKey, config);
        BatchExecutor.Call[] memory calls = _buildCalls(config, settler, order, intentCount, totalAmount);

        vm.recordLogs();
        _executeBatch(userPrivateKey, user, executor, calls);
        _logRecordedOrderIds();

        console2.log("Submitted one 7702 batch transaction with open calls:", intentCount);
    }

    function _executeBatch(
        uint256 userPrivateKey,
        address user,
        BatchExecutor executor,
        BatchExecutor.Call[] memory calls
    ) internal {
        // Read BatchExecutor nonce before attaching delegation. Fresh EOAs have no code yet.
        uint256 expectedNonce = _batchNonce(user);
        uint256 deadline = block.timestamp + vm.envOr("OPEN_INTENT_BATCH_DEADLINE_SECONDS", uint256(1 hours));
        bytes memory signature = _signBatch(executor, userPrivateKey, user, calls, expectedNonce, deadline);

        // Delegation must be attached while broadcast is active. Foundry only treats auth nonce as
        // tx.nonce + 1 when the authority is the active broadcast sender; attaching beforehand
        // expects the current nonce and fails with: invalid nonce for <eoa>: expected N, got N+1.
        vm.startBroadcast(userPrivateKey);
        _prepareDelegation(userPrivateKey, user, address(executor));
        BatchExecutor(payable(user)).executeBatch(calls, expectedNonce, deadline, signature);
        vm.stopBroadcast();
    }

    function _loadOrDeployExecutor(
        uint256 userPrivateKey,
        DeploymentUtils.ChainConfig memory config
    ) internal returns (BatchExecutor executor) {
        address executorAddress = vm.envOr("BATCH_EXECUTOR_ADDRESS", config.batchExecutor);
        if (executorAddress != address(0)) {
            require(executorAddress.code.length > 0, DeploymentUtils__InvalidConfig("BatchExecutor has no code"));
            console2.log("BatchExecutor:", executorAddress);
            return BatchExecutor(payable(executorAddress));
        }

        bool deployExecutor = vm.envOr("OPEN_INTENT_DEPLOY_BATCH_EXECUTOR", false);
        require(deployExecutor, DeploymentUtils__InvalidConfig("batchExecutor not set"));

        vm.startBroadcast(userPrivateKey);
        executor = new BatchExecutor();
        vm.stopBroadcast();

        console2.log("BatchExecutor deployed at:", address(executor));
        console2.log("Update script/config/chains.json batchExecutor for this chain.");
    }

    function _prepareDelegation(
        uint256 userPrivateKey,
        address user,
        address executor
    ) internal {
        if (_hasDelegation(user, executor)) {
            console2.log("EIP-7702 BatchExecutor already attached:", executor);
            return;
        }

        console2.log("Attaching EIP-7702 BatchExecutor delegate:", executor);
        // Let Foundry pick auth nonce (account_nonce + 1 while this EOA is broadcasting).
        vm.signAndAttachDelegation(executor, userPrivateKey);
    }

    /// @dev EIP-7702 designation bytecode is `0xef0100 || address` (23 bytes).
    function _hasDelegation(
        address user,
        address executor
    ) internal view returns (bool) {
        bytes memory code = user.code;
        if (code.length != 23) return false;
        if (uint8(code[0]) != 0xef || uint8(code[1]) != 0x01 || uint8(code[2]) != 0x00) {
            return false;
        }

        address delegated;
        assembly {
            delegated := shr(96, mload(add(code, 35)))
        }
        return delegated == executor;
    }

    function _buildCalls(
        DeploymentUtils.ChainConfig memory config,
        FullSettler settler,
        OnchainCrossChainOrder memory order,
        uint256 intentCount,
        uint256 totalAmount
    ) internal returns (BatchExecutor.Call[] memory calls) {
        uint256 setupCallCount = 1;
        bool needsMint = _needsMint(config.usdcAddress, totalAmount);

        if (needsMint) setupCallCount++;

        calls = new BatchExecutor.Call[](setupCallCount + intentCount);
        uint256 callIndex;

        if (needsMint) {
            calls[callIndex++] = BatchExecutor.Call({
                target: config.usdcAddress,
                value: 0,
                data: abi.encodeWithSignature("mint(address,uint256)", _orderUser(order), totalAmount)
            });
        }

        calls[callIndex++] = BatchExecutor.Call({
            target: config.usdcAddress, value: 0, data: abi.encodeCall(IERC20.approve, (address(settler), totalAmount))
        });

        for (uint256 i = 0; i < intentCount; i++) {
            calls[callIndex++] = BatchExecutor.Call({
                target: address(settler), value: 0, data: abi.encodeCall(FullSettler.open, (order))
            });
        }
    }

    function _needsMint(
        address token,
        uint256 totalAmount
    ) internal returns (bool) {
        address user = vm.addr(vm.envUint("PRIVATE_KEY"));
        uint256 balance = IERC20(token).balanceOf(user);
        if (balance >= totalAmount) return false;

        vm.prank(user);
        (bool mintSucceeds,) = token.call(abi.encodeWithSignature("mint(address,uint256)", user, totalAmount));
        require(mintSucceeds, DeploymentUtils__InvalidConfig("User does not have enough USDC"));
        return true;
    }

    function _batchNonce(
        address user
    ) internal view returns (uint256) {
        // Read the EOA's storage, not `nonces()`: clearing the 7702 delegation empties the code
        // but keeps the nonce, so an EOA without code is not necessarily at nonce 0.
        bytes32 nonceSlot = 0xaaa83d7c43e8d687163774877527a0b10674bbec3d50b37c0062c75922f01300;
        return uint256(vm.load(user, keccak256(abi.encode(user, nonceSlot))));
    }

    function _signBatch(
        BatchExecutor executor,
        uint256 userPrivateKey,
        address user,
        BatchExecutor.Call[] memory calls,
        uint256 expectedNonce,
        uint256 deadline
    ) internal view returns (bytes memory signature) {
        bytes32 digest = executor.computeDigest(user, calls, expectedNonce, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(userPrivateKey, digest.toEthSignedMessageHash());
        signature = abi.encodePacked(r, s, v);
    }

    function _orderUser(
        OnchainCrossChainOrder memory order
    ) internal pure returns (address user) {
        IFullSettler.InputOrderData memory data = abi.decode(order.orderData, (IFullSettler.InputOrderData));
        return data.user;
    }
}
