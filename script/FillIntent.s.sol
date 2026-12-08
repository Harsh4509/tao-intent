// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Script, console2} from "forge-std/Script.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {FullSettler} from "../src/contracts/FullSettler.sol";
import {IFullSettler} from "../src/interfaces/IFullSettler.sol";
import {SettlerCommonLib} from "../src/libraries/SettlerCommonLib.sol";
import {DeploymentUtils} from "./utils/DeploymentUtils.s.sol";

/**
 * @title FillIntent
 * @notice Script to fill an intent on the destination (settlement) chain.
 * @dev Run on the DESTINATION chain.
 *      To prepare orderId and originData: use runPrepareOrderData(...) (no broadcast) and copy the logged values.
 *      Then call runNoSwap(orderId, originData) or runWithSwap(orderId, originData, fillerData).
 *      Solver = broadcaster; must have output token (no swap) or input token (swap) and approve the settler.
 */
contract FillIntent is Script, DeploymentUtils {
    using SettlerCommonLib for IFullSettler.OrderData;

    uint256 public constant SWAP_DEADLINE_OFFSET_SECONDS = 5 minutes;

    /// @notice Build orderId and originData from order fields and log them. Use to prepare args for runNoSwap/runWithSwap.
    /// @param user Order user (origin chain).
    /// @param fillDeadline Unix timestamp after which the order cannot be filled.
    /// @param inputToken Input token on origin (e.g. origin USDC).
    /// @param inputAmount Input amount (6 decimals typical for USDC).
    /// @param outputToken Output token on destination (e.g. destination USDC).
    /// @param outputAmount Output amount to send to recipient.
    /// @param originChainId Origin chain id (e.g. 421614 Arbitrum Sepolia).
    /// @param destinationChainId Destination (settlement) chain id (e.g. 11155111 Sepolia).
    /// @param recipient Recipient address as bytes32: bytes32(uint256(uint160(recipientAddress))).
    /// @param destinationSettlerAddress FullSettler contract address on destination.
    function runPrepareOrderData(
        address user,
        uint32 fillDeadline,
        address inputToken,
        uint256 inputAmount,
        address outputToken,
        uint256 outputAmount,
        uint256 originChainId,
        uint256 destinationChainId,
        bytes32 recipient,
        address destinationSettlerAddress
    ) public pure {
        IFullSettler.OrderData memory orderData = IFullSettler.OrderData({
            user: user,
            fillDeadline: fillDeadline,
            inputToken: inputToken,
            inputAmount: inputAmount,
            outputToken: outputToken,
            outputAmount: outputAmount,
            originChainId: originChainId,
            destinationChainId: destinationChainId,
            recipient: recipient,
            destinationSettler: bytes32(uint256(uint160(destinationSettlerAddress))),
            subtensorData: "",
            refundTo: user,
            nonce: 0
        });
        bytes memory originData = abi.encode(orderData);
        bytes32 orderId = orderData.orderIdentifier();
        console2.log("orderId (bytes32, use as first arg):");
        console2.logBytes32(orderId);
        console2.log("originData (bytes, use as second arg):");
        console2.logBytes(originData);
    }

    /// @notice Fill without swap: solver transfers output token to recipient.
    /// @param orderId Order id (from origin Open event / orderIdentifier).
    /// @param originData ABI-encoded OrderData (from origin fillInstruction.originData).
    function runNoSwap(
        bytes32 orderId,
        bytes memory originData
    ) external {
        uint256 chainId = block.chainid;
        (FullSettler settler, address solver,) = _requireFillConfig(chainId);
        _logFillPreamble("FillIntent (no swap)", chainId, settler, orderId, solver);

        (address outputToken, uint256 outputAmount) = _decodeOrderData(originData);
        require(outputToken != address(0) && outputAmount != 0, "invalid originData");

        vm.startBroadcast(solver);
        _ensureSolverHasToken(solver, outputToken, outputAmount);
        IERC20(outputToken).approve(address(settler), outputAmount);
        settler.fill(orderId, originData, "");
        vm.stopBroadcast();
    }

    /// @notice Encode SwapData for runWithSwap and log it. Same layout as IFullSettler.SwapData.
    /// @param poolFee Uniswap V3 pool fee (e.g. 10000 = 1%).
    /// @param inputToken Token solver sends (e.g. WETH).
    /// @param inputAmount Amount to swap.
    /// @param refundAddress Address to refund leftover input to.
    function runPrepareFillerData(
        uint24 poolFee,
        address inputToken,
        uint256 inputAmount,
        address refundAddress
    ) public view {
        bytes memory fillerData = abi.encode(
            IFullSettler.SwapData({
                poolFee: poolFee,
                inputToken: inputToken,
                inputAmount: inputAmount,
                swapDeadline: uint32(block.timestamp + _swapDeadlineOffsetFromEnv()),
                refundAddress: refundAddress
            })
        );
        console2.log("fillerData (bytes, use as third arg for runWithSwap):");
        console2.logBytes(fillerData);
    }

    /// @notice Fill with swap: solver sends input token, settler swaps to output for recipient.
    /// @param orderId Order id (from origin Open event).
    /// @param originData ABI-encoded OrderData.
    /// @param fillerData ABI-encoded IFullSettler.SwapData (poolFee, inputToken, inputAmount, refundAddress).
    ///                   To prepare: run runPrepareFillerData(poolFee, inputToken, inputAmount, refundAddress) or paste script/chisel-filler-data.sol into Chisel.
    function runWithSwap(
        bytes32 orderId,
        bytes memory originData,
        bytes memory fillerData
    ) external {
        uint256 chainId = block.chainid;
        (FullSettler settler, address solver, address wethAddress) = _requireFillConfig(chainId);
        if (settler.router() == address(0)) {
            revert DeploymentUtils__InvalidConfig("Settler router not set");
        }
        _logFillPreamble("FillIntent (with swap)", chainId, settler, orderId, solver);

        IFullSettler.SwapData memory swapData = abi.decode(fillerData, (IFullSettler.SwapData));
        require(swapData.inputToken != address(0) && swapData.inputAmount != 0, "invalid fillerData");

        vm.startBroadcast(solver);
        if (swapData.inputToken == wethAddress) {
            _wrapWethIfNeeded(solver, swapData.inputToken, swapData.inputAmount);
        }
        _ensureSolverHasToken(solver, swapData.inputToken, swapData.inputAmount);
        IERC20(swapData.inputToken).approve(address(settler), swapData.inputAmount);
        settler.fill(orderId, originData, fillerData);
        vm.stopBroadcast();
    }

    function _requireFillConfig(
        uint256 chainId
    ) internal view returns (FullSettler settler, address solver, address wethAddress) {
        DeploymentUtils.ChainConfig memory config = loadChainConfig(chainId);
        if (config.fullSettler == address(0)) {
            revert DeploymentUtils__InvalidConfig("fullSettler not set for this chain");
        }
        settler = FullSettler(payable(config.fullSettler));
        solver = config.defaultAdmin;
        wethAddress = config.wethAddress;
    }

    function _logFillPreamble(
        string memory mode,
        uint256 chainId,
        FullSettler settler,
        bytes32 orderId,
        address solver
    ) internal pure {
        console2.log(mode);
        console2.log("Chain ID:", chainId);
        console2.log("Destination settler:", address(settler));
        console2.log("Order ID:", uint256(orderId));
        console2.log("Solver:", solver);
    }

    function _ensureSolverHasToken(
        address solver,
        address token,
        uint256 amount
    ) internal {
        (bool minted,) = token.call(abi.encodeWithSignature("mint(address,uint256)", solver, amount));
        if (!minted) { /* optional mint (e.g. WETH has no mint) */ }
        uint256 balance = IERC20(token).balanceOf(solver);
        if (balance < amount) {
            revert DeploymentUtils__InvalidConfig("Solver does not have enough token");
        }
    }

    function _decodeOrderData(
        bytes memory originData
    ) internal pure returns (address outputToken, uint256 outputAmount) {
        (,,,, outputToken, outputAmount,,,,,) = abi.decode(
            originData, (address, uint32, address, uint256, address, uint256, uint256, uint256, bytes32, bytes32, bytes)
        );
    }

    function _swapDeadlineOffsetFromEnv() internal view returns (uint256) {
        return vm.envOr("OPEN_INTENT_SWAP_DEADLINE_OFFSET_SECONDS", SWAP_DEADLINE_OFFSET_SECONDS);
    }
}
