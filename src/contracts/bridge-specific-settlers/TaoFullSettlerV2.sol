// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

// -------------------------------- OPENZEPPELIN --------------------------------
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

// --------------------------------- INTERNAL -----------------------------------
import {FullSettlerV2} from "../FullSettlerV2.sol";
import {IOAppCore} from "@layerzerolabs/lz-evm-oapp-v2/contracts/oapp/interfaces/IOAppCore.sol";
import {IOFT, SendParam, MessagingFee} from "@layerzerolabs/lz-evm-oapp-v2/contracts/oft/interfaces/IOFT.sol";
import {IWstAlpha} from "../../interfaces/external/IWstAlpha.sol";
import {IWstAlphaRegistry} from "../../interfaces/external/IWstAlphaRegistry.sol";
import {IWstTao} from "../../interfaces/external/IWstTao.sol";
import {TaoGammaMintHelper} from "../TaoGammaMintHelper.sol";
import {SubtensorStakingLib} from "../../libraries/SubtensorStakingLib.sol";

/**
 * @title TaoFullSettlerV2
 * @notice Subtensor V2 settler. Staking and substrate payout sit on `FullSettlerV2`.
 * @dev A copy of `TaoFullSettler`, not a child of it.
 */
contract TaoFullSettlerV2 is FullSettlerV2 {
    using SafeERC20 for IERC20;

    enum SubtensorOperation {
        None,
        AlphaStake,
        TransferTao,
        GammaMint
    }

    /**
     * @notice Bittensor metadata encoded in `subtensorData` for origin and destination flows.
     * @dev Field semantics depend on `operationType`; see migration guide.
     */
    struct SubtensorData {
        SubtensorOperation operationType;
        uint32 netuid;
        bytes32 delegatorHotkey;
        bytes32 recipientColdkey; // Stake owner or substrate payout; required at open for AlphaStake/TransferTao
        uint256 amount;
    }

    /// @dev ERC-20 wei per vault unit. The vault burns units and the token balance is `units * 1e9`.
    uint256 private constant UNIT_SCALE = 1e9;

    /// @dev Packed so coverage (no via-IR / optimizer) does not hit stack-too-deep on the constructor.
    struct TaoDeps {
        address wstTao;
        address wstAlphaRegistry;
        address gammaHelper;
    }

    IWstTao public immutable i_wstTao;
    IWstAlphaRegistry public immutable i_wstAlphaRegistry;
    TaoGammaMintHelper public immutable i_gammaHelper;

    /// @dev Vault allowed to send native during the in-flight redeem.
    address private _nativeFrom;

    /// @param _usdcAddress The USDC token address used for orders.
    /// @param _settlementChainId The chain ID where settlements occur.
    /// @param _settlementChainUsdcAddress The USDC token address on the settlement chain.
    /// @param _wethAddress The wrapped native token address (e.g. WTAO).
    /// @param _defaultAdmin The address that will have the DEFAULT_ADMIN_ROLE.
    /// @param _rootSettlerAddress The address of the root settler to bridge funds to.
    /// @param _subtensorChainId The Subtensor destination chain ID for stake-intent output constraints.
    /// @param _stargateAdapter The address of the Stargate adapter for bridging.
    /// @param _dstEid The LayerZero destination endpoint ID for the settlement chain.
    /// @param _deps wstTao, wstAlphaRegistry, and the CALL gamma helper (bind via `setSettler` after deploy).
    constructor(
        address _usdcAddress,
        uint256 _settlementChainId,
        address _settlementChainUsdcAddress,
        address _wethAddress,
        address _defaultAdmin,
        address _rootSettlerAddress,
        uint256 _subtensorChainId,
        address _stargateAdapter,
        uint32 _dstEid,
        TaoDeps memory _deps
    )
        FullSettlerV2(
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
    {
        require(
            _deps.wstTao != address(0) && _deps.wstAlphaRegistry != address(0) && _deps.gammaHelper != address(0),
            FullSettler__InvalidConfig()
        );
        i_wstTao = IWstTao(_deps.wstTao);
        i_wstAlphaRegistry = IWstAlphaRegistry(_deps.wstAlphaRegistry);
        i_gammaHelper = TaoGammaMintHelper(payable(_deps.gammaHelper));
    }

    /// @notice Accept native from WTAO unwrap, from this contract, or from the vault being redeemed.
    receive() external payable override {
        require(
            msg.sender == address(i_WETH) || msg.sender == address(this) || msg.sender == _nativeFrom,
            FullSettler__InvalidCall()
        );
    }

    /**
     * @notice Collects the input tokens for a given order data.
     * @dev Overrides FullSettler to handle stake-as-input when `operationType == AlphaStake`.
     */
    function _transferInputTokens(
        InputOrderData memory orderData
    ) internal override {
        if (_isWstVault(orderData.inputTokenToSwapFrom)) {
            _redeemWstToUsdc(orderData);
            return;
        }
        if (orderData.subtensorData.length == 0) {
            super._transferInputTokens(orderData);
            return;
        }
        SubtensorData memory subtensorData = abi.decode(orderData.subtensorData, (SubtensorData));
        // GammaMint falls through with TransferTao: open already requires USDC escrow.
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
        bytes memory _fillerData
    ) internal override {
        if (order.deliveryBeneficiary != bytes32(0)) {
            _sendVaultOft(order, solver, _fillerData);
            return;
        }

        SubtensorData memory subtensorData;
        if (order.subtensorData.length != 0) {
            subtensorData = abi.decode(order.subtensorData, (SubtensorData));
        }

        if (subtensorData.operationType == SubtensorOperation.AlphaStake) {
            require(subtensorData.recipientColdkey != bytes32(0), FullSettler__InvalidRecipient());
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
        } else if (subtensorData.operationType == SubtensorOperation.GammaMint) {
            _mintGamma(order, subtensorData, solver, _fillerData);
        } else if (subtensorData.operationType == SubtensorOperation.TransferTao) {
            require(order.outputToken == NATIVE_TOKEN, FullSettler__InvalidCall());
            uint256 receivedNativeAmount = _collectNativeOutputAmount(order, solver, _fillerData);
            _transferTaoToSubstrate(subtensorData.recipientColdkey, receivedNativeAmount);
        } else {
            super._executeFill(order, solver, recipientAddress, _fillerData);
        }
    }

    /// @dev Collects the order's TAO, forwards exact `amountRao * 1e9` to `i_gammaHelper` (CALL),
    ///      which mints gamma into the helper's pool-hotkey deposit then transfers into
    ///      `recipientColdkey`'s deposit at `delegatorHotkey`. Sub-rao dust stays on this settler.
    ///      The stored amount is the measured deposit delta (must equal the mint credit).
    function _mintGamma(
        OrderData memory order,
        SubtensorData memory subtensorData,
        address solver,
        bytes memory fillerData
    ) private {
        require(subtensorData.netuid != 0, FullSettler__InvalidCall());
        require(subtensorData.netuid <= type(uint16).max, FullSettler__InvalidCall());
        require(subtensorData.delegatorHotkey != bytes32(0), FullSettler__InvalidCall());
        require(subtensorData.recipientColdkey != bytes32(0), FullSettler__InvalidRecipient());

        uint256 receivedNativeAmount = _collectNativeOutputAmount(order, solver, fillerData);
        uint256 amountRao = receivedNativeAmount / 1e9;
        require(amountRao != 0 && amountRao <= type(uint64).max, FullSettler__InvalidAmount());
        require(subtensorData.amount != 0 && subtensorData.amount <= type(uint64).max, FullSettler__InvalidAmount());

        // Sub-rao dust stays on the settler; helper takes exact amountRao * 1e9.
        uint256 mintValue = amountRao * 1e9;
        uint256 delta = i_gammaHelper.mintTaoAndTransfer{value: mintValue}(
            uint16(subtensorData.netuid),
            uint64(amountRao),
            uint64(subtensorData.amount),
            subtensorData.delegatorHotkey,
            subtensorData.recipientColdkey
        );
        subtensorData.amount = delta;
        order.subtensorData = abi.encode(subtensorData);
    }

    /// @dev Collects native TAO for AlphaStake / TransferTao / GammaMint fills (direct value or swap→unwrap).
    function _collectNativeOutputAmount(
        OrderData memory order,
        address solver,
        bytes memory fillerData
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

    /// @dev Send the vault output to `deliveryBeneficiary`. Dust below `sharedDecimals` returns to the solver.
    function _sendVaultOft(
        OrderData memory order,
        address solver,
        bytes memory fillerData
    ) private {
        require(fillerData.length == 0, FullSettler__InvalidCall());
        address vault = order.outputToken;
        require(_isWstVault(vault), FullSettler__InvalidCall());
        require(IOAppCore(vault).peers(order.deliveryEid) != bytes32(0), FullSettler__InvalidCall());

        IERC20(vault).safeTransferFrom(solver, address(this), order.outputAmount);

        uint256 rate = 10 ** uint256(IERC20Metadata(vault).decimals() - IOFT(vault).sharedDecimals());
        uint256 amountSent = (order.outputAmount / rate) * rate;
        require(amountSent != 0, FullSettler__InvalidAmount());

        SendParam memory sendParam = SendParam({
            dstEid: order.deliveryEid,
            to: order.deliveryBeneficiary,
            amountLD: order.outputAmount,
            minAmountLD: amountSent,
            extraOptions: bytes(""),
            composeMsg: bytes(""),
            oftCmd: bytes("")
        });
        MessagingFee memory fee = IOFT(vault).quoteSend(sendParam, false);
        require(msg.value >= fee.nativeFee, FullSettlerV2__InsufficientNativeFee());
        IOFT(vault).send{value: fee.nativeFee}(sendParam, fee, solver);

        uint256 dust = order.outputAmount - amountSent;
        if (dust != 0) IERC20(vault).safeTransfer(solver, dust);
        if (msg.value > fee.nativeFee) {
            (bool ok,) = payable(solver).call{value: msg.value - fee.nativeFee}("");
            require(ok, FullSettlerV2__RefundFailed());
        }
    }

    /// @dev Redeem wst to TAO, wrap, and swap to USDC. `inputAmount` stays the USDC floor.
    function _redeemWstToUsdc(
        InputOrderData memory orderData
    ) private {
        require(msg.value == 0, FullSettler__InvalidCall());

        uint256 weiIn = orderData.inputAmountToSwapFrom;
        require(weiIn != 0 && weiIn % UNIT_SCALE == 0, FullSettler__InvalidAmount());
        uint256 units = weiIn / UNIT_SCALE;
        address vault = orderData.inputTokenToSwapFrom;

        IERC20(vault).safeTransferFrom(_tokenPayer(), address(this), weiIn);

        uint256 nativeBefore = address(this).balance;
        _nativeFrom = vault;
        if (vault == address(i_wstTao)) {
            i_wstTao.redeem(units, address(this), 0, 0);
        } else {
            require(!IWstAlpha(vault).taoRecoveryMode(), FullSettler__InvalidCall());
            IWstAlpha(vault).redeemToTao(units, address(this), 0);
        }
        _nativeFrom = address(0);

        uint256 taoOut = address(this).balance - nativeBefore;
        i_WETH.deposit{value: taoOut}();
        orderData.inputAmountToSwapFrom = taoOut;
        _swapOnRouter(address(i_WETH), orderData);
    }

    /// @dev wstTao matches the configured proxy. wstAlpha matches the registry vault for its own netuid.
    function _isWstVault(
        address token
    ) private view returns (bool) {
        if (token == address(0) || token == NATIVE_TOKEN) return false;
        if (token == address(i_wstTao)) return true;
        try IWstAlpha(token).i_netuid() returns (uint256 netuid) {
            return netuid != 0 && i_wstAlphaRegistry.vaultFor(netuid) == token;
        } catch {
            return false;
        }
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
