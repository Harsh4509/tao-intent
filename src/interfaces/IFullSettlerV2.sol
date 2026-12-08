// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

// --------------------------------- INTERNAL -----------------------------------
import {IOriginSettler, IDestinationSettler} from "./external/ERC7683.sol";

/**
 * @title IFullSettlerV2
 * @notice V2 settler order, fill, and errors. Independent of `IFullSettler`.
 */
interface IFullSettlerV2 is IOriginSettler, IDestinationSettler {
    // ============================================================================
    //                               Errors
    // ============================================================================

    // --- Origin ---
    error FullSettler__DestinationSettlerNotSet();
    error FullSettler__InsufficientEscrowedBalance();
    error FullSettler__InvalidCall();
    error FullSettler__InvalidConfig();
    error FullSettler__InvalidInputToken();
    error FullSettler__InvalidOrderDataType();
    error FullSettler__InvalidOrderStatus();
    error FullSettler__InvalidOrderUser();
    error FullSettler__InvalidRefundTo();
    error FullSettler__NonCanonicalRecipient();
    error FullSettler__NotSupported();
    error FullSettler__ProtocolFeeExceedsMax();

    // --- Destination ---
    error FullSettler__FillAlreadyExecuted();
    error FullSettler__InvalidOrderId();
    error FullSettlerV2__InvalidNonce();
    error FullSettlerV2__InvalidOutputToken();
    error FullSettler__InvalidRecipient();
    error FullSettler__InvalidSwapData();
    error FullSettler__InvalidSwapWethOutput(uint256 receivedWeth, uint256 expectedWeth);
    error FullSettler__TransferFailed();

    // --- Common ---
    error FullSettler__DeadlineNotPassed();
    error FullSettler__FillDeadlineTooFar();
    error FullSettler__InvalidAmount();
    error FullSettler__SwapAmountTooLow();
    error FullSettler__SwapRouterNotSet();
    error FullSettler__TimestampPassed();
    error FullSettler__WrongChain(uint256 givenChainId);
    error FullSettlerV2__InvalidDelivery();
    error FullSettlerV2__InvalidSignature();
    error FullSettlerV2__InvalidPayTo();
    error FullSettlerV2__InsufficientNativeFee();
    error FullSettlerV2__RefundFailed();

    // ============================================================================
    //                               Events
    // ============================================================================

    /// @notice Emitted when an intent is filled on the destination chain
    /// @param solver The address of the solver who filled the intent
    /// @param payTo Settlement-chain account that `claim` pays for this fill
    /// @param order The order data that was filled
    event IntentFilled(address indexed solver, address indexed payTo, OrderData order);

    /// @notice Emitted when an unfilled intent is refunded in the escrow token
    /// @param orderId The identifier of the refunded order
    /// @param user The order owner
    /// @param recipient The address that received the escrow token
    /// @param amount The amount of input tokens refunded
    event Refunded(bytes32 indexed orderId, address indexed user, address indexed recipient, uint256 amount);

    // ============================================================================
    //                               Structs
    // ============================================================================

    /// @notice Data for a swap to be performed by the destination settler.
    ///         The output token is defined by the OrderData.
    struct SwapData {
        /// @notice The pool fee to be used for the swap
        uint24 poolFee;
        /// @notice The input token to be swapped from
        address inputToken;
        /// @notice The input amount to be swapped from
        uint256 inputAmount;
        /// @notice Deadline for executing this swap
        uint32 swapDeadline;
        /// @notice The address to refund the leftover input amount to
        address refundAddress;
    }

    /// @notice `fillerData` for an ERC-7683 `fill`. `swapData` is empty, or `abi.encode(SwapData)`.
    struct FillData {
        /// @notice Settlement-chain account that `claim` pays. A dirty high half is rejected.
        address payTo;
        bytes swapData;
    }

    /// @notice User-supplied fields for `open()` before resolution (decoded from `OnchainCrossChainOrder.orderData`).
    struct InputOrderData {
        /// @notice Order owner; tokens are pulled from this address on the origin.
        address user;
        /// @notice Token to swap from when using the router path; native sentinel when wrapping.
        address inputTokenToSwapFrom;
        /// @notice Uniswap V3 pool fee tier for the input swap.
        uint24 poolFee;
        /// @notice Amount of `inputTokenToSwapFrom` to swap (or native amount when using wrap path).
        uint256 inputAmountToSwapFrom;
        /// @notice Latest time the origin-side swap is valid.
        uint32 swapDeadline;
        /// @notice Escrow token after swap (expected USDC on this deployment).
        address inputToken;
        /// @notice Escrow amount after swap (post-fee on collect path).
        uint256 inputAmount;
        /// @notice Desired output token on the destination.
        address outputToken;
        /// @notice Desired output amount on the destination.
        uint256 outputAmount;
        /// @notice Chain ID where the order should be filled.
        uint256 destinationChainId;
        /// @notice Padded destination recipient (e.g. EVM address in lower 20 bytes).
        bytes32 recipient;
        /// @notice Max protocol fee (bps) the user accepts at open time; `type(uint16).max` means no limit.
        uint16 maxProtocolFeeBps;
        /// @notice Opaque subtensorData payload (Bittensor metadata on Subtensor paths).
        bytes subtensorData;
        /// @notice USDC refund destination committed at open and covered by `orderId`.
        ///         `address(0)` and the settler address are rejected. `refund` pays `user` instead
        ///         when this address is USDC-blacklisted and `user` is not.
        address refundTo;
        /// @notice Account that receives an OFT on a slow buy. Empty on every other order.
        bytes32 deliveryBeneficiary;
        /// @notice LayerZero endpoint id for `deliveryBeneficiary`. Zero when the beneficiary is empty.
        uint32 deliveryEid;
    }

    /// @notice Canonical order carried through resolution, events, and destination `fill`.
    struct OrderData {
        /// @notice Order owner.
        address user;
        /// @notice Latest time the fill must execute on the destination.
        uint32 fillDeadline;
        /// @notice Escrowed input token on the origin (USDC).
        address inputToken;
        /// @notice Escrowed input amount corresponding to solver liability.
        uint256 inputAmount;
        /// @notice Token the user receives on the destination.
        address outputToken;
        /// @notice Amount the user receives on the destination.
        uint256 outputAmount;
        /// @notice Chain where the order was opened.
        uint256 originChainId;
        /// @notice Chain where the order is filled.
        uint256 destinationChainId;
        /// @notice Padded destination recipient.
        bytes32 recipient;
        /// @notice Padded destination settler contract for this fill leg.
        bytes32 destinationSettler;
        /// @notice Opaque subtensorData payload (Bittensor metadata on Subtensor paths).
        bytes subtensorData;
        /// @notice Nonce for the order.
        uint256 nonce;
        /// @notice USDC refund destination copied from `InputOrderData.refundTo` and covered by `orderId`.
        ///         `address(0)` and the settler address are rejected at open. `refund` pays `user`
        ///         when this address is USDC-blacklisted and `user` is not.
        address refundTo;
        /// @notice Copied from `InputOrderData.deliveryBeneficiary` and covered by `orderId`.
        bytes32 deliveryBeneficiary;
        /// @notice Copied from `InputOrderData.deliveryEid` and covered by `orderId`.
        uint32 deliveryEid;
    }

    enum OrderStatus {
        None,
        Deposited,
        Claimed,
        Refunded
    }
}
