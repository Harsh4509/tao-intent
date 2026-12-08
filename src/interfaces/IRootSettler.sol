// SPDX-License-Identifier: MIT
pragma solidity ^0.8.0;

/// @title IRootSettler
/// @notice Interface for the root-chain settler: fund ingestion, root bundle lifecycle, disputes, solver claims, and fee withdrawal.
/// @dev Implementations typically use USDC for bonds and repayments and integrate LayerZero compose for cross-chain receipts.
interface IRootSettler {
    error RootSettler__AlreadyAccounted();
    error RootSettler__AlreadyClaimed();
    error RootSettler__AlreadyDisputed();
    error RootSettler__BundleInDispute();
    error RootSettler__NotInDispute();
    error RootSettler__ChallengePeriodEnded();
    error RootSettler__ChallengePeriodNotEnded();
    error RootSettler__DuplicateDisputeRoot();
    error RootSettler__InsufficientBundleFunds();
    error RootSettler__InvalidConfig();
    error RootSettler__InvalidLzComposeFrom();
    error RootSettler__InvalidMerkleProof();
    error RootSettler__InvalidRootBundle();
    error RootSettler__InvalidValue();
    error RootSettler__NothingToWithdraw();
    /// @dev `accountOrphanFunds` requested more than the unaccounted on-chain balance.
    error RootSettler__NotEnoughUnaccountedBalance(uint256 unaccountedBalance);
    /// @dev `lzCompose` caller is not the configured LayerZero endpoint.
    error RootSettler__InvalidLayerZeroEndpoint();
    /// @dev `lzCompose` `from` is not the trusted OApp / OFT that queued the compose.
    error RootSettler__InvalidComposeFrom();

    /// @notice Emitted when the protocol bond amount is updated by admin.
    /// @param newBondAmount New required proposer/disputer bond amount.
    event BondSet(uint256 newBondAmount);

    /// @notice Emitted when a solver successfully claims repayment for a bundle.
    /// @param solver Solver recipient that received tokens.
    /// @param bundleId Bundle ID from which the claim was paid.
    /// @param amount Claimed token amount.
    event Claim(address indexed solver, uint256 indexed bundleId, uint256 amount);

    /// @notice Emitted when an active dispute is resolved by admin.
    /// @param proposer Original proposer of the disputed bundle.
    /// @param disputer Address that opened the dispute.
    /// @param bundleId Bundle ID whose dispute was resolved.
    /// @param rootBundle Final root bundle state after resolution.
    event DisputeResolved(
        address indexed proposer, address indexed disputer, uint256 indexed bundleId, RootBundle rootBundle
    );

    /// @notice Emitted whenever RootSettler accounts incoming settlement funds.
    /// @param fromChain Origin chain ID reported by the sender/compose payload.
    /// @param bundleId Bundle identifier these funds are attributed to.
    /// @param sentAtTimestamp Timestamp from the origin-side send context.
    /// @param paymentAmount Expected payment amount for solver claims in this message.
    /// @param feeAmount Expected fee-buffer amount included in this message.
    /// @param actualReceivedAmount Actual token amount observed by RootSettler for this receive path.
    event FundsReceived(
        bytes32 indexed transferKey,
        uint256 indexed fromChain,
        uint256 indexed bundleId,
        uint256 sentAtTimestamp,
        uint256 paymentAmount,
        uint256 feeAmount,
        uint256 actualReceivedAmount
    );

    /// @notice Emitted when bundle challenge liveness is updated by admin.
    /// @param newLiveness New challenge period in seconds.
    event LivenessSet(uint32 newLiveness);

    /// @notice Emitted when fees are withdrawn from the root settler.
    /// @param recipient The address that receives the withdrawn fees.
    /// @param amount The amount of fees withdrawn.
    event Withdrawn(address indexed recipient, uint256 amount);

    /// @notice Emitted when a new root bundle is proposed.
    /// @param challengePeriodEndTimestamp Timestamp after which this bundle can be executed/claimed.
    /// @param bundleId Newly assigned bundle ID.
    /// @param bundleEvaluationInitBlockNumbers Lower bound block numbers used for off-chain validation per chain.
    /// @param bundleEvaluationEndBlockNumbers Upper bound block numbers used for off-chain validation per chain.
    /// @param repaymentRoot Merkle root used for solver repayments.
    /// @param slowRelayRoot Reserved slow-relay root for compatibility.
    /// @param proposer Proposer address for this bundle.
    event ProposeRootBundle(
        uint32 challengePeriodEndTimestamp,
        uint256 bundleId,
        uint256[] bundleEvaluationInitBlockNumbers,
        uint256[] bundleEvaluationEndBlockNumbers,
        bytes32 repaymentRoot,
        bytes32 slowRelayRoot,
        address proposer
    );
    /// @notice Emitted when a disputer opens a dispute with an alternative root bundle.
    /// @param disputer Address that created the dispute.
    /// @param rootBundle Alternative root bundle submitted for dispute resolution.
    event RootBundleDispute(address indexed disputer, RootBundle rootBundle);

    /// @notice Emitted when supported chain IDs are replaced by admin.
    /// @param newSupportedChains Full updated list of supported chain IDs.
    event SupportedChainsSet(uint256[] newSupportedChains);

    /// @notice Emitted when admin credits orphan USDC into payment/fee accounting.
    /// @param guid LayerZero message GUID for this transfer; must not already be accounted.
    /// @param fromChain Origin chain ID attributed to the recovery (for audit trail).
    /// @param bundleId Bundle ID attributed to the recovery (for audit trail).
    /// @param paymentAmount Amount credited to `totalAvailablePayment`.
    /// @param feeAmount Amount credited to `totalAvailableFees`.
    event OrphanFundsAccounted(
        bytes32 indexed guid,
        uint256 indexed fromChain,
        uint256 indexed bundleId,
        uint256 paymentAmount,
        uint256 feeAmount
    );

    struct RootBundle {
        // Repayment merkle root
        bytes32 repaymentRoot;
        // Slow relay merkle root
        bytes32 slowRelayRoot;
        // Proposer of this root bundle.
        address proposer;
        // When root bundle challenge period passes and this root bundle becomes executable.
        uint32 challengePeriodEndTimestamp;
        // Whether this root bundle is disputed.
        Dispute disputeStatus;
    }

    enum Dispute {
        NOT_DISPUTED,
        IN_DISPUTE,
        DISPUTE_WON,
        DISPUTE_LOST,
        BOTH_WRONG
    }

    /**
     * @notice Notifies the root settler that funds were sent to it. Callable only by addresses with FUNDS_RECEIVED_CALLER role.
     * @dev It's expected to be called by the FullSettler on the same chain as the root settler.
     * @param fromChain Origin chain ID reported by the caller for attribution and indexing.
     * @param bundleId Bundle identifier these funds are attributed to.
     * @param sentAtTimestamp Timestamp from the origin-side send context.
     * @param paymentAmount Expected payment portion credited toward solver claim liquidity.
     * @param feeAmount Expected fee-buffer portion credited toward withdrawable fee liquidity (subject to actual received amount).
     */
    function fundsReceived(
        uint256 fromChain,
        uint256 bundleId,
        uint256 sentAtTimestamp,
        uint256 paymentAmount,
        uint256 feeAmount
    ) external;

    /// @notice Withdraws part of the currently available fee liquidity.
    /// @param recipient Address that receives withdrawn fees.
    /// @param amount Amount of fees to withdraw.
    function withdrawFees(
        address recipient,
        uint256 amount
    ) external;

    /// @notice USDC balance not tracked in payment, fee, bond, or treasury buckets.
    function unaccountedBalance() external view returns (uint256);

    /// @notice Credits orphan USDC into payment and fee accounting. Admin only.
    /// @param guid LayerZero message GUID for this transfer; must not already be accounted.
    /// @param fromChain Origin chain ID for audit attribution.
    /// @param bundleId Bundle ID for audit attribution.
    /// @param sentAtTimestamp Timestamp from the origin-side send context.
    /// @param paymentAmount Expected payment amount for solver claims in this message.
    /// @param feeAmount Expected fee-buffer amount included in this message.
    /// @param actualReceived Actual token amount observed on-chain for this recovery.
    function accountOrphanFunds(
        bytes32 guid,
        uint256 fromChain,
        uint256 bundleId,
        uint256 sentAtTimestamp,
        uint256 paymentAmount,
        uint256 feeAmount,
        uint256 actualReceived
    ) external;
}
