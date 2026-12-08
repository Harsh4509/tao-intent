// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

// -------------------------------- OPENZEPPELIN --------------------------------
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

// --------------------------------- INTERNAL -----------------------------------
import {LayerZeroFullSettler} from "./LayerZeroFullSettler.sol";
import {SubtensorStakingLib} from "../../libraries/SubtensorStakingLib.sol";

/**
 * @title TaoFullSettler
 * @notice Extends FullSettler with Bittensor-specific subnet staking and substrate payout logic.
 */
contract TaoFullSettler is LayerZeroFullSettler {
    using SafeERC20 for IERC20;

    enum SubtensorOperation {
        None,
        AlphaStake,
        TransferTao
    }

    /**
     * @notice Bittensor metadata encoded in `subtensorData` for origin and destination flows.
     * @dev Field semantics depend on `operationType`; see migration guide.
     */
    struct SubtensorData {
        SubtensorOperation operationType;
        uint32 netuid;
        bytes32 delegatorHotkey;
        bytes32 recipientColdkey; // Used only on fill: stake owner or substrate payout destination
        uint256 amount;
    }

    /// @param _usdcAddress The USDC token address used for orders.
    /// @param _settlementChainId The chain ID where settlements occur.
    /// @param _settlementChainUsdcAddress The USDC token address on the settlement chain.
    /// @param _wethAddress The wrapped native token address (e.g. WTAO).
    /// @param _defaultAdmin The address that will have the DEFAULT_ADMIN_ROLE.
    /// @param _rootSettlerAddress The address of the root settler to bridge funds to.
    /// @param _subtensorChainId The Subtensor destination chain ID for stake-intent output constraints.
    /// @param _stargateAdapter The address of the Stargate adapter for bridging.
    /// @param _dstEid The LayerZero destination endpoint ID for the settlement chain.
    constructor(
        address _usdcAddress,
        uint256 _settlementChainId,
        address _settlementChainUsdcAddress,
        address _wethAddress,
        address _defaultAdmin,
        address _rootSettlerAddress,
        uint256 _subtensorChainId,
        address _stargateAdapter,
        uint32 _dstEid
    )
        LayerZeroFullSettler(
            _usdcAddress,
            _settlementChainId,
            _settlementChainUsdcAddress,
            _wethAddress,
            _defaultAdmin,
            _rootSettlerAddress,
            _subtensorChainId,
            _stargateAdapter,
            _dstEid
        )
    {}

    /// @notice Accept native from WTAO unwrap and from this contract (stake+swap unwrap-to-self).
    /// @dev Base FullSettler only allows `i_WETH`; we also allow `address(this)` for `_swapTokens(..., address(this), ...)`.
    receive() external payable override {
        require(msg.sender == address(i_WETH) || msg.sender == address(this), FullSettler__InvalidCall());
    }

    /**
     * @notice Collects the input tokens for a given order data.
     * @dev Overrides FullSettler to handle stake-as-input when `operationType == AlphaStake`.
     */
    function _transferInputTokens(
        InputOrderData memory orderData
    ) internal override {
        if (orderData.subtensorData.length == 0) {
            super._transferInputTokens(orderData);
            return;
        }
        SubtensorData memory subtensorData = abi.decode(orderData.subtensorData, (SubtensorData));
        if (subtensorData.operationType != SubtensorOperation.AlphaStake) {
            if (subtensorData.operationType == SubtensorOperation.None) {
                revert FullSettler__InvalidCall();
            }
            super._transferInputTokens(orderData);
            return;
        }

        require(msg.value == 0, FullSettler__InvalidCall());

        uint256 produced = SubtensorStakingLib.unstakeAndMeasureProceeds(
            address(this),
            msg.sender,
            subtensorData.delegatorHotkey,
            subtensorData.netuid,
            subtensorData.amount,
            orderData.inputAmountToSwapFrom
        );

        orderData.inputAmountToSwapFrom = produced;
        i_WETH.deposit{value: produced}();
        _swapOnRouter(address(i_WETH), orderData);
    }

    /**
     * @notice Executes the fill with Bittensor-specific staking or substrate payout logic.
     */
    function _executeFill(
        OrderData memory order,
        address solver,
        address recipientAddress,
        bytes calldata _fillerData
    ) internal override {
        SubtensorData memory subtensorData;
        if (order.subtensorData.length != 0) {
            subtensorData = abi.decode(order.subtensorData, (SubtensorData));
        }

        if (subtensorData.operationType == SubtensorOperation.AlphaStake) {
            uint256 receivedNativeAmount = _collectNativeOutputAmount(order, solver, _fillerData);
            subtensorData.amount = SubtensorStakingLib.addStakeOnBehalf(
                address(this),
                subtensorData.delegatorHotkey,
                subtensorData.netuid,
                subtensorData.recipientColdkey,
                receivedNativeAmount,
                subtensorData.amount
            );
            order.subtensorData = abi.encode(subtensorData);
        } else if (subtensorData.operationType == SubtensorOperation.TransferTao) {
            require(order.outputToken == NATIVE_TOKEN, FullSettler__InvalidCall());
            uint256 receivedNativeAmount = _collectNativeOutputAmount(order, solver, _fillerData);
            _transferTaoToSubstrate(subtensorData.recipientColdkey, receivedNativeAmount);
        } else {
            super._executeFill(order, solver, recipientAddress, _fillerData);
        }
    }

    /// @dev Collects native TAO for AlphaStake / TransferTao fills (direct value or swap→unwrap).
    function _collectNativeOutputAmount(
        OrderData memory order,
        address solver,
        bytes calldata fillerData
    ) private returns (uint256 receivedNativeAmount) {
        receivedNativeAmount = msg.value;
        if (fillerData.length > 0) {
            require(msg.value == 0, FullSettler__InvalidAmount());
            uint256 wtaoBefore = i_WETH.balanceOf(address(this));
            _swapTokens(order, solver, address(this), fillerData);
            receivedNativeAmount = i_WETH.balanceOf(address(this)) - wtaoBefore;
            i_WETH.withdraw(receivedNativeAmount);
        }
        require(receivedNativeAmount == order.outputAmount, FullSettler__InvalidAmount());
    }

    /// @dev Sends native TAO to a Substrate coldkey free balance via the balance-transfer precompile.
    function _transferTaoToSubstrate(
        bytes32 recipientColdkey,
        uint256 amount
    ) private {
        require(recipientColdkey != bytes32(0), FullSettler__InvalidRecipient());
        SubtensorStakingLib.transferTaoToSubstrate(recipientColdkey, amount);
    }
}
