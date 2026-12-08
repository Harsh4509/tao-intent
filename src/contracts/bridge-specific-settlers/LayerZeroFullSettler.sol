// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

// -------------------------------- OPENZEPPELIN --------------------------------
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

// --------------------------------- LAYERZERO ----------------------------------
import {SendParam, MessagingFee} from "@layerzerolabs/lz-evm-oapp-v2/contracts/oft/interfaces/IOFT.sol";
import {IStargate} from "@stargate-v2/interfaces/IStargate.sol";

// --------------------------------- INTERNAL -----------------------------------
import {FullSettler} from "../FullSettler.sol";
import {AddressToBytes32} from "../../libraries/AddressConversion.sol";
import {LZComposeOptions} from "../../libraries/LZComposeOptions.sol";

/// @title LayerZeroFullSettler
/// @notice Full settler variant that bridges escrowed USDC to the root settler via Stargate / LayerZero V2.
/// @dev Encodes compose metadata for `RootSettler.lzCompose` and charges native gas via `quoteSend`/`send`.
contract LayerZeroFullSettler is FullSettler {
    using SafeERC20 for IERC20;
    using AddressToBytes32 for address;

    error LayerZeroFullSettler__InsufficientNativeFee();
    error LayerZeroFullSettler__RefundFailed();

    /// @notice LayerZero destination endpoint ID
    uint32 public immutable i_bridgeDstEid;
    /// @notice Stargate adapter address
    address public immutable i_stargateAdapter;

    /// @notice Gas limit for the lzCompose() call on the destination chain. Default 200k.
    uint128 public lzComposeGasLimit = 200_000;

    constructor(
        address usdcAddress,
        uint256 settlementChainId,
        address settlementChainUsdcAddress,
        address wethAddress,
        address defaultAdmin,
        address rootSettlerAddress,
        uint256 subtensorChainId,
        address stargateAdapter,
        uint32 dstEid
    )
        FullSettler(
            usdcAddress,
            settlementChainId,
            settlementChainUsdcAddress,
            wethAddress,
            defaultAdmin,
            rootSettlerAddress,
            subtensorChainId
        )
    {
        require(stargateAdapter != address(0), FullSettler__InvalidConfig());
        require(dstEid != 0, FullSettler__InvalidConfig());
        i_stargateAdapter = stargateAdapter;
        i_bridgeDstEid = dstEid;
    }

    /**
     * @notice Sets the gas limit for the lzCompose callback on the destination chain. Admin only.
     * @param newLzComposeGasLimit New gas limit (e.g. 200_000).
     */
    function setLzComposeGasLimit(
        uint128 newLzComposeGasLimit
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(newLzComposeGasLimit != 0, FullSettler__InvalidConfig());
        lzComposeGasLimit = newLzComposeGasLimit;
    }

    /**
     * @inheritdoc FullSettler
     * @dev Bridges funds to the settlement chain via Stargate/LayerZero.
     */
    function _bridgeFundsToSettlementChain(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount
    ) internal override {
        IStargate stargate = IStargate(i_stargateAdapter);
        uint256 totalAmount = paymentAmount + feeAmount;

        // Check if approval is required and approve if needed
        bool approvalRequired = stargate.approvalRequired();
        if (approvalRequired) {
            IERC20(i_usdcAddress).forceApprove(i_stargateAdapter, totalAmount);
        }

        bytes memory composeMsg = abi.encode(block.chainid, bundleId_, block.timestamp, paymentAmount, feeAmount);
        bytes memory extraOptions = LZComposeOptions.buildComposeOptions(lzComposeGasLimit);

        SendParam memory sendParam = SendParam({
            dstEid: i_bridgeDstEid,
            to: i_rootSettlerAddress.toBytes32(),
            amountLD: totalAmount,
            minAmountLD: paymentAmount,
            extraOptions: extraOptions,
            composeMsg: composeMsg,
            oftCmd: "" // Taxi mode for immediate transfer
        });

        MessagingFee memory fee = stargate.quoteSend(sendParam, false);

        // Execute the crosschain transfer
        // Use msg.value for native fee payment, allowing caller to send ETH
        require(msg.value >= fee.nativeFee, LayerZeroFullSettler__InsufficientNativeFee());
        stargate.send{value: fee.nativeFee}(sendParam, fee, payable(msg.sender));

        if (approvalRequired) {
            IERC20(i_usdcAddress).forceApprove(i_stargateAdapter, 0);
        }

        // Refund excess native tokens if any
        if (msg.value > fee.nativeFee) {
            uint256 refundAmount = msg.value - fee.nativeFee;
            // Use gas limit to prevent gas griefing attacks
            (bool success,) = payable(msg.sender).call{value: refundAmount}("");
            require(success, LayerZeroFullSettler__RefundFailed());
        }
    }
}
