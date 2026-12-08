// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

// -------------------------------- OPENZEPPELIN --------------------------------
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/interfaces/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {MerkleProof} from "@openzeppelin/contracts/utils/cryptography/MerkleProof.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

// --------------------------------- LAYERZERO ----------------------------------
import {OFTMsgCodec} from "@layerzerolabs/lz-evm-oapp-v2/contracts/oft/libs/OFTMsgCodec.sol";
import {ILayerZeroComposer} from "@layerzerolabs/lz-evm-protocol-v2/contracts/interfaces/ILayerZeroComposer.sol";
import {OFTComposeMsgCodec} from "@layerzerolabs/lz-evm-oapp-v2/contracts/oft/libs/OFTComposeMsgCodec.sol";

// --------------------------------- INTERNAL -----------------------------------
import {IRootSettler} from "../interfaces/IRootSettler.sol";
import {AddressToBytes32} from "../libraries/AddressConversion.sol";
import {IBlacklistable} from "../interfaces/external/IBlacklistable.sol";

/// @title RootSettler
/// @notice Settlement hub on the root chain: receives USDC from settlers, tracks root bundle proposals, disputes, and solver repayments.
/// @dev Holds `i_bondToken` (USDC) for bonds, claims, and fee withdrawals. Access control gates admin ops, `fundsReceived`, and `lzCompose`.
contract RootSettler is AccessControl, Pausable, ReentrancyGuard, IRootSettler, ILayerZeroComposer {
    using SafeERC20 for IERC20;
    using AddressToBytes32 for address;
    using OFTMsgCodec for bytes32;

    // ============================================================================
    //                         Constants & Immutables
    // ============================================================================

    /// @notice Minimum allowed value when admin sets `bondAmount` (650 USDC, 6 decimals).
    uint256 public constant MIN_BOND_AMOUNT = 650e6; // 650 USDC
    uint256 public constant MAX_BOND_AMOUNT = 10_000e6; // 10_000 USDC

    uint32 public constant MIN_LIVENESS = 10 minutes;
    uint32 public constant MAX_LIVENESS = 1 days;

    /// @notice Role allowed to call fundsReceived (same-chain settler).
    bytes32 public constant FUNDS_RECEIVED_CALLER = keccak256("FUNDS_RECEIVED_CALLER");

    /// @notice Role allowed to propose root bundles (`proposeRootBundle`).
    bytes32 public constant PROPOSER_ROLE = keccak256("PROPOSER_ROLE");

    /// @notice Role allowed to resolve disputes (`resolveDispute`).
    bytes32 public constant DISPUTE_RESOLVER_ROLE = keccak256("DISPUTE_RESOLVER_ROLE");

    /// @notice Role allowed to pause (`pause`). Intended for a fast-reacting EOA or low-threshold
    ///         multisig; unpausing stays with `DEFAULT_ADMIN_ROLE` so a compromised pauser can only
    ///         cause downtime, never resume a broken system.
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    /// @notice Role allowed to withdraw accrued protocol fees (`withdrawFees`).
    /// @dev Not granted in the constructor; `DEFAULT_ADMIN_ROLE` must grant it post-deploy.
    bytes32 public constant FEE_CLAIMER_ROLE = keccak256("FEE_CLAIMER_ROLE");

    /// @notice ERC-20 used for bonds, solver claims, and fee accounting (USDC in production).
    IERC20 public immutable i_bondToken;
    /// @notice LayerZero V2 endpoint; must be `msg.sender` for `lzCompose` (see `MessagingComposer`).
    address public immutable i_layerZeroEndpoint;
    /// @notice Trusted OApp / OFT that calls `sendCompose` toward this composer; must match `lzCompose` `from`.
    address public immutable i_trustedComposeOApp;

    // ============================================================================
    //                            State Variables
    // ============================================================================

    /// @notice Bond token amount currently held from the active proposer (reset when superseded or on resolution).
    uint256 public currentBondAmount = 0;
    /// @notice Bond token balance accrued to the protocol treasury (e.g. slashed bonds), withdrawable by admin.
    uint256 public treasuryAmount = 0;
    /// @notice Required bond size for proposing a root bundle or opening a dispute (6-decimal USDC units by convention).
    uint256 public bondAmount = 1000e6;
    /// @notice ID of the latest root bundle proposal; incremented before each successful `proposeRootBundle`.
    uint256 public bundleId = 0;
    /// @notice USDC liquidity available to pay solver claims (credited from incoming funds, debited on `claim`).
    uint256 public totalAvailablePayment;
    /// @notice USDC liquidity treated as protocol/bridge fees (credited from incoming funds, debited on `withdrawFees`).
    uint256 public totalAvailableFees;
    mapping(uint256 chainId => address settler) public chainSettlers;

    /// @notice Challenge window in seconds; claims and execution are blocked until `challengePeriodEndTimestamp` elapses unless disputed.
    uint32 public liveness = 7200;

    /// @notice Chain IDs treated as supported for attribution and admin configuration (e.g. origin chains).
    uint256[] public supportedChains = [1, 964];

    /// @notice Alternative root bundle submitted while a proposal is under dispute; used when resolving the dispute.
    RootBundle public disputeRootBundle;
    /// @notice Per-bundle proposal state: roots, proposer, challenge end time, and dispute status.
    mapping(uint256 bundleId => RootBundle rootBundleProposal) public rootBundleProposals;
    /// @notice Whether a solver has already claimed repayment for a given bundle and recipient address.
    mapping(uint256 bundleId => mapping(address solver => bool claimed)) public claims;
    /// @notice Whether incoming settlement funds for a transfer key (LayerZero GUID or same-chain hash) were credited.
    mapping(bytes32 transferKey => bool accounted) public accountedTransfers;

    // ============================================================================
    //                             Modifiers
    // ============================================================================

    modifier notZeroAddress(
        address account
    ) {
        if (account == address(0)) revert RootSettler__InvalidValue();
        _;
    }

    // ============================================================================
    //                             Constructor
    // ============================================================================

    /// @notice Sets `i_bondToken` and grants `DEFAULT_ADMIN_ROLE` to `defaultAdmin`.
    /// @param usdcAddress USDC (or test) token used as `i_bondToken`.
    /// @param defaultAdmin Initial admin for roles and parameter updates.
    /// @param layerZeroEndpoint LayerZero endpoint address.
    /// @param trustedComposeOApp Trusted OApp address.
    constructor(
        address usdcAddress,
        address defaultAdmin,
        address layerZeroEndpoint,
        address trustedComposeOApp
    )
        notZeroAddress(usdcAddress)
        notZeroAddress(defaultAdmin)
        notZeroAddress(layerZeroEndpoint)
        notZeroAddress(trustedComposeOApp)
    {
        i_bondToken = IERC20(usdcAddress);
        i_layerZeroEndpoint = layerZeroEndpoint;
        i_trustedComposeOApp = trustedComposeOApp;
        _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        _grantRole(PROPOSER_ROLE, defaultAdmin);
        _grantRole(DISPUTE_RESOLVER_ROLE, defaultAdmin);
        _grantRole(PAUSER_ROLE, defaultAdmin);
    }

    // ============================================================================
    //                    fundsReceived & lzCompose (notification)
    // ============================================================================

    /// @inheritdoc IRootSettler
    function fundsReceived(
        uint256 fromChain,
        uint256 bundleId_,
        uint256 sentAtTimestamp,
        uint256 paymentAmount,
        uint256 feeAmount
    ) external override onlyRole(FUNDS_RECEIVED_CALLER) {
        bytes32 transferKey =
            keccak256(abi.encode(msg.sender, fromChain, bundleId_, sentAtTimestamp, paymentAmount, feeAmount));
        _accountIncomingFunds(
            transferKey,
            fromChain,
            bundleId_,
            sentAtTimestamp,
            paymentAmount,
            feeAmount,
            paymentAmount + feeAmount,
            true
        );
    }

    /// @inheritdoc ILayerZeroComposer
    /// @dev `_message` uses the OFT compose layout: `OFTComposeMsgCodec.amountLD(_message)` is the actual received amount;
    ///       the inner compose payload is `abi.encode(fromChain, bundleId, sentAtTimestamp, paymentAmount, feeAmount)`.
    /// @dev `OFTComposeMsgCodec.composeFrom(_message)` must equal `chainSettlers[fromChain]` (source FullSettler).
    /// @dev `msg.sender` must be `i_layerZeroEndpoint`.
    /// @dev `_from` must be `i_trustedComposeOApp` (see `MessagingComposer`).
    /// @dev Not gated by pause: in-flight bridge deliveries must still credit accounting while claims are frozen.
    function lzCompose(
        address from_,
        bytes32 _guid,
        bytes calldata _message,
        address,
        bytes calldata
    ) external payable override(ILayerZeroComposer) {
        if (msg.sender != i_layerZeroEndpoint) revert RootSettler__InvalidLayerZeroEndpoint();
        if (from_ != i_trustedComposeOApp) revert RootSettler__InvalidComposeFrom();

        uint256 actualReceived = OFTComposeMsgCodec.amountLD(_message);
        // Msg.sender in the context of stargate.send(), that is, the source FullSettler:
        address composeFrom = OFTComposeMsgCodec.composeFrom(_message).bytes32ToAddress();
        bytes memory composeMsg = OFTComposeMsgCodec.composeMsg(_message);
        _processCompose(_guid, composeFrom, composeMsg, actualReceived);
    }

    // ============================================================================
    //                          External Functions
    // ============================================================================

    /**
     * @notice Publish a new root bundle along with all of the block numbers that the merkle roots are relevant for.
     * This is used to aid off-chain validators in evaluating the correctness of this bundle. Caller stakes a bond that
     * can be slashed if the root bundle proposal is invalid, and they will receive it back if accepted.
     * @notice After proposeRootBundle is called, if the any props are wrong then this proposal can be challenged.
     * Once the challenge period passes, then the roots are no longer disputable.
     * @param bundleEvaluationInitBlockNumbers should contain the earliest block number for all chains, even if there
     * are no relays contained on some of them.
     * @param bundleEvaluationEndBlockNumbers should contain the latest block number for all chains, even if there are
     * no relays contained on some of them.
     * @notice The caller of this function must approve this contract to spend bondAmount of i_bondToken.
     * @notice The bond will be returned when the next bundle is proposed.
     * @param repaymentRoot The repayment root for this bundle.
     * @param slowRelayRoot The slow relay root for this bundle.
     */
    function proposeRootBundle(
        uint256[] calldata bundleEvaluationInitBlockNumbers,
        uint256[] calldata bundleEvaluationEndBlockNumbers,
        bytes32 repaymentRoot,
        bytes32 slowRelayRoot
    ) external nonReentrant onlyRole(PROPOSER_ROLE) whenNotPaused {
        uint32 challengePeriodEndTimestamp = uint32(block.timestamp) + liveness;

        require(
            uint32(block.timestamp) > rootBundleProposals[bundleId].challengePeriodEndTimestamp,
            RootSettler__ChallengePeriodNotEnded()
        );

        require(rootBundleProposals[bundleId].disputeStatus != Dispute.IN_DISPUTE, RootSettler__BundleInDispute());

        require(
            bundleEvaluationInitBlockNumbers.length == supportedChains.length
                && bundleEvaluationEndBlockNumbers.length == supportedChains.length && repaymentRoot != bytes32(0),
            RootSettler__InvalidValue()
        );

        address previousProposer = rootBundleProposals[bundleId].proposer;

        unchecked {
            rootBundleProposals[++bundleId] = RootBundle({
                repaymentRoot: repaymentRoot,
                slowRelayRoot: slowRelayRoot,
                proposer: msg.sender,
                challengePeriodEndTimestamp: challengePeriodEndTimestamp,
                disputeStatus: Dispute.NOT_DISPUTED
            });
        }
        i_bondToken.safeTransferFrom(msg.sender, address(this), bondAmount);
        if (currentBondAmount != 0 && previousProposer != address(0)) {
            i_bondToken.safeTransfer(previousProposer, currentBondAmount);
        }
        currentBondAmount = bondAmount;

        emit ProposeRootBundle(
            challengePeriodEndTimestamp,
            bundleId,
            bundleEvaluationInitBlockNumbers,
            bundleEvaluationEndBlockNumbers,
            repaymentRoot,
            slowRelayRoot,
            msg.sender
        );
    }

    /**
     * @notice Execute a claim for a solver if they are included in the current root bundle's claimers merkle root.
     * Can only be called after the root bundle's challenge period has passed.
     * @param amount The amount the solver is claiming.
     * @param bundleId_ Root bundle ID whose challenge period, dispute status, and repayment merkle root apply to this claim.
     * @param recipient The address of the solver claiming the amount.
     * @param proof The merkle proof showing that the solver is included in the claimers merkle root.
     */
    function claim(
        uint256 amount,
        uint256 bundleId_,
        address recipient,
        bytes32[] calldata proof
    ) external nonReentrant whenNotPaused {
        require(
            uint32(block.timestamp) > rootBundleProposals[bundleId_].challengePeriodEndTimestamp,
            RootSettler__ChallengePeriodNotEnded()
        );

        require(rootBundleProposals[bundleId_].disputeStatus != Dispute.IN_DISPUTE, RootSettler__BundleInDispute());

        require(!claims[bundleId_][recipient], RootSettler__AlreadyClaimed());

        bytes32 leaf;
        // We are assuming bond token is same payment address. This is valid only on V1
        bytes32 bondTokenBytes = address(i_bondToken).toBytes32();

        assembly {
            let ptr := mload(0x40)

            mstore(ptr, recipient)
            mstore(add(ptr, 0x20), bondTokenBytes)
            mstore(add(ptr, 0x40), amount)

            leaf := keccak256(ptr, 0x60)
        }

        require(
            MerkleProof.verify(proof, rootBundleProposals[bundleId_].repaymentRoot, leaf),
            RootSettler__InvalidMerkleProof()
        );
        require(totalAvailablePayment >= amount, RootSettler__InsufficientBundleFunds());

        claims[bundleId_][recipient] = true;
        totalAvailablePayment -= amount;
        i_bondToken.safeTransfer(recipient, amount);

        emit Claim(recipient, bundleId_, amount);
    }

    /**
     * @notice Caller stakes a bond to dispute the current root bundle proposal assuming it has not passed liveness
     * yet. The new proposed bundle is read by an off-chain worker to make sure it's correct
     * @param rootBundle the new root bundle to be proposed.
     * @notice The caller of this function must approve this contract to spend bondAmount.
     * @dev Reverts if `rootBundle.repaymentRoot` equals the active bundle's repayment root: `resolveDispute` would
     * classify that as original-wins first, incorrectly slashing the disputer bond.
     */
    function createDisputeRootBundle(
        RootBundle calldata rootBundle
    ) external nonReentrant whenNotPaused {
        uint32 currentTime = uint32(block.timestamp);

        require(
            currentTime <= rootBundleProposals[bundleId].challengePeriodEndTimestamp,
            RootSettler__ChallengePeriodEnded()
        );

        require(rootBundleProposals[bundleId].disputeStatus == Dispute.NOT_DISPUTED, RootSettler__AlreadyDisputed());

        require(
            rootBundle.repaymentRoot != rootBundleProposals[bundleId].repaymentRoot, RootSettler__DuplicateDisputeRoot()
        );

        rootBundleProposals[bundleId].disputeStatus = Dispute.IN_DISPUTE;
        i_bondToken.safeTransferFrom(msg.sender, address(this), bondAmount);
        unchecked {
            currentBondAmount += bondAmount;
        }

        disputeRootBundle = rootBundle;
        disputeRootBundle.proposer = msg.sender;
        require(disputeRootBundle.repaymentRoot != bytes32(0), RootSettler__InvalidRootBundle());
        emit RootBundleDispute(msg.sender, disputeRootBundle);
    }

    // ============================================================================
    //                      External Functions - Admin
    // ============================================================================

    /**
     * @notice Called specifically by the admin to resolve a dispute. An off-chain worker will pick-up the
     * RootBundleDispute event, validate both bundles off-chain, and the admin resolves accordingly.
     * The resolution is derived automatically by comparing correctBundle against the original proposal
     * and the dispute bundle. This prevents the admin from slashing both bonds while pushing an
     * already-correct root.
     * @param correctBundle The bundle the admin considers correct. If it matches the original proposal,
     * ORIGINAL_WINS. If it matches the dispute bundle, DISPUTE_WINS. Otherwise, BOTH_WRONG and this
     * bundle becomes the new final bundle.
     */
    function resolveDispute(
        RootBundle calldata correctBundle
    ) external nonReentrant onlyRole(DISPUTE_RESOLVER_ROLE) {
        require(rootBundleProposals[bundleId].disputeStatus == Dispute.IN_DISPUTE, RootSettler__NotInDispute());
        require(correctBundle.repaymentRoot != bytes32(0), RootSettler__InvalidRootBundle());

        address proposer = rootBundleProposals[bundleId].proposer;

        // TODO(V2): when slowRelayRoot is used on-chain, also validate that correctBundle.slowRelayRoot
        // matches the selected bundle's slowRelayRoot before accepting it.
        bool matchesOriginal = correctBundle.repaymentRoot == rootBundleProposals[bundleId].repaymentRoot;
        bool matchesDispute = correctBundle.repaymentRoot == disputeRootBundle.repaymentRoot;

        if (matchesOriginal) {
            rootBundleProposals[bundleId].disputeStatus = Dispute.DISPUTE_LOST;
        } else if (matchesDispute) {
            rootBundleProposals[bundleId] = disputeRootBundle;
            // Zero out the timestamp so that claims and new proposals are unblocked immediately
            // after the admin accepts the dispute, regardless of what the disputer put in their bundle.
            // Prevents a malicious disputer from setting a very long challenge period in their dispute bundle and
            // blocking claims and new proposals for a long time after the dispute is accepted.
            rootBundleProposals[bundleId].challengePeriodEndTimestamp = 0;
            rootBundleProposals[bundleId].disputeStatus = Dispute.DISPUTE_WON;
        } else {
            // BOTH_WRONG: slash both bonds into the treasury and invalidate the bad bundle.
            treasuryAmount += currentBondAmount;
            currentBondAmount = 0;
            // Store the admin-provided correct bundle immediately as final. No bond or liveness period is needed
            // since the admin is already the trusted party making this resolution. challengePeriodEndTimestamp = 0
            // makes it claimable right away and non-disputable.
            rootBundleProposals[bundleId] = RootBundle({
                repaymentRoot: correctBundle.repaymentRoot,
                slowRelayRoot: correctBundle.slowRelayRoot,
                proposer: msg.sender,
                challengePeriodEndTimestamp: 0,
                disputeStatus: Dispute.BOTH_WRONG
            });
        }

        emit DisputeResolved(proposer, disputeRootBundle.proposer, bundleId, rootBundleProposals[bundleId]);
        delete disputeRootBundle;
    }

    /**
     * @notice Withdraws slashed bond funds accumulated in the treasury. Callable only by admin.
     * @param recipient Address to send the treasury funds to.
     */
    function withdraw(
        address recipient
    ) external nonReentrant onlyRole(DEFAULT_ADMIN_ROLE) {
        require(treasuryAmount > 0, RootSettler__NothingToWithdraw());

        uint256 amount = treasuryAmount;
        treasuryAmount = 0;
        i_bondToken.safeTransfer(recipient, amount);

        emit Withdrawn(recipient, amount);
    }

    /**
     * @notice Withdraws the currently staked bond for the active bundle.
     * @dev Can be called either by the current bundle proposer or by an admin (e.g. if proposer is blacklisted).
     *      In both cases, the current bundle's challenge period must have passed and it must not be in dispute.
     * @param recipient Address to receive the withdrawn bond.
     */
    function withdrawFunds(
        address recipient
    ) external nonReentrant {
        require(recipient != address(0), RootSettler__InvalidValue());

        RootBundle memory currentBundle = rootBundleProposals[bundleId];
        require(currentBundle.proposer != address(0), RootSettler__InvalidRootBundle());
        require(currentBundle.disputeStatus != Dispute.IN_DISPUTE, RootSettler__BundleInDispute());

        uint32 endTs = currentBundle.challengePeriodEndTimestamp;
        if (endTs != 0) {
            require(uint32(block.timestamp) > endTs, RootSettler__ChallengePeriodNotEnded());
        }

        uint256 bondToWithdraw = currentBondAmount;
        require(bondToWithdraw != 0, RootSettler__NothingToWithdraw());

        if (msg.sender != currentBundle.proposer) {
            _checkRole(DEFAULT_ADMIN_ROLE);
            // Admin override is only allowed when the current bundle proposer is USDC-blacklisted.
            require(
                IBlacklistable(address(i_bondToken)).isBlacklisted(currentBundle.proposer), RootSettler__InvalidValue()
            );
        }

        currentBondAmount = 0;
        i_bondToken.safeTransfer(recipient, bondToWithdraw);
    }

    /**
     * @notice Sets root bundle proposal liveness period. Callable only by DEFAULT_ADMIN_ROLE.
     * @param newLiveness New liveness period.
     */
    function setLiveness(
        uint32 newLiveness
    ) external nonReentrant onlyRole(DEFAULT_ADMIN_ROLE) {
        require(newLiveness > MIN_LIVENESS && newLiveness <= MAX_LIVENESS, RootSettler__InvalidValue());
        liveness = newLiveness;
        emit LivenessSet(newLiveness);
    }

    /**
     * @notice Sets amount. Callable only by admin.
     * @param newBondAmount New bond amount.
     */
    function setBond(
        uint256 newBondAmount
    ) external nonReentrant onlyRole(DEFAULT_ADMIN_ROLE) {
        require(newBondAmount >= MIN_BOND_AMOUNT && newBondAmount < MAX_BOND_AMOUNT, RootSettler__InvalidValue());

        bondAmount = newBondAmount;
        emit BondSet(bondAmount);
    }

    /**
     * @notice Withdraws available fees from RootSettler.
     * @dev Only callable by `FEE_CLAIMER_ROLE` (not granted at construct).
     * @param recipient The address receiving withdrawn fees.
     * @param amount The fee amount to withdraw.
     */
    function withdrawFees(
        address recipient,
        uint256 amount
    ) external onlyRole(FEE_CLAIMER_ROLE) {
        require(amount <= totalAvailableFees, RootSettler__InvalidValue());
        totalAvailableFees -= amount;
        i_bondToken.safeTransfer(recipient, amount);
    }

    /**
     * @notice Sets the list of supported chains. Callable only by admin.
     * @param newSupportedChains The new list of supported chain IDs.
     */
    function setSupportedChains(
        uint256[] calldata newSupportedChains
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(newSupportedChains.length > 0, RootSettler__InvalidValue());

        supportedChains = newSupportedChains;
        emit SupportedChainsSet(newSupportedChains);
    }

    /// @notice Pauses all critical functions. Only callable by `PAUSER_ROLE`.
    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    /// @notice Unpauses all critical functions. Only callable by admin.
    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }

    /**
     * @notice Registers the trusted source-chain FullSettler for a logical origin chain ID.
     * @param chainId Source chain ID encoded in the inner compose payload (`abi.encode(fromChain, ...)`).
     * @param settler Expected `composeFrom` from OFT (address that was `msg.sender` on `send` on the source chain).
     * @dev settler can be address(0) to remove a settler for a chain.
     */
    function setChainSettler(
        uint256 chainId,
        address settler
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(chainId != 0, RootSettler__InvalidValue());
        chainSettlers[chainId] = settler;
    }

    /**
     * @notice Credits orphan USDC (on-chain balance not yet in accounting buckets) into payment/fee liquidity.
     * @param guid LayerZero message GUID for this transfer; reverts if already accounted.
     * @param fromChain Origin chain ID for audit attribution (e.g. failed `lzCompose` recovery).
     * @param bundleId_ Bundle ID for audit attribution.
     * @param sentAtTimestamp Timestamp from the origin-side send context.
     * @param paymentAmount Expected payment amount for solver claims in this message.
     * @param feeAmount Expected fee-buffer amount included in this message.
     * @param actualReceived Actual token amount observed on-chain for this recovery.
     */
    function accountOrphanFunds(
        bytes32 guid,
        uint256 fromChain,
        uint256 bundleId_,
        uint256 sentAtTimestamp,
        uint256 paymentAmount,
        uint256 feeAmount,
        uint256 actualReceived
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(actualReceived > 0, RootSettler__InvalidValue());

        uint256 unaccounted = unaccountedBalance();
        require(actualReceived <= unaccounted, RootSettler__NotEnoughUnaccountedBalance(unaccounted));

        _accountIncomingFunds(
            guid, fromChain, bundleId_, sentAtTimestamp, paymentAmount, feeAmount, actualReceived, true
        );

        emit OrphanFundsAccounted(guid, fromChain, bundleId_, paymentAmount, feeAmount);
    }

    // ============================================================================
    //                       External Functions - View
    // ============================================================================

    /// @inheritdoc IRootSettler
    function unaccountedBalance() public view returns (uint256) {
        uint256 balance = i_bondToken.balanceOf(address(this));
        uint256 accounted = totalAvailablePayment + totalAvailableFees + currentBondAmount + treasuryAmount;
        if (balance <= accounted) {
            return 0;
        }
        return balance - accounted;
    }

    /**
     * @notice Gets the list of supported chains.
     * @return chains Chain IDs the root settler treats as supported for settlement attribution.
     */
    function getSupportedChains() external view returns (uint256[] memory) {
        return supportedChains;
    }

    // ============================================================================
    //                             Private Functions
    // ============================================================================

    /**
     * @notice Processes a LayerZero compose message and records the incoming funds.
     * @param transferKey Unique key for this transfer (LayerZero GUID or same-chain hash).
     * @param composeFrom The address of the caller initiating the stargate send.
     * @param composeMsg The encoded compose message.
     * @param actualReceived The actual amount received.
     * @dev Required to split into multiple functions to bypass stack too deep error.
     */
    function _processCompose(
        bytes32 transferKey,
        address composeFrom,
        bytes memory composeMsg,
        uint256 actualReceived
    ) private {
        (uint256 fromChain, uint256 bundleId_, uint256 sentAtTimestamp, uint256 paymentAmount, uint256 feeAmount) =
            abi.decode(composeMsg, (uint256, uint256, uint256, uint256, uint256));
        address chainSettler = chainSettlers[fromChain];
        require(chainSettler != address(0) && composeFrom == chainSettler, RootSettler__InvalidLzComposeFrom());
        _accountIncomingFunds(
            transferKey, fromChain, bundleId_, sentAtTimestamp, paymentAmount, feeAmount, actualReceived, false
        );
    }

    /**
     * @notice Credits incoming settlement funds and marks the transfer key as accounted.
     * @param transferKey Unique key for this transfer (LayerZero GUID or same-chain hash).
     * @param fromChain The chain ID of the origin chain.
     * @param bundleId_ The bundle ID.
     * @param sentAtTimestamp The timestamp of the send.
     * @param expectedPaymentAmount The expected payment amount.
     * @param expectedFeeAmount The expected fee amount.
     * @param actualReceivedAmount The actual amount received.
     * @param revertOnDuplicate When true, reverts if `transferKey` was already accounted; otherwise no-ops.
     */
    function _accountIncomingFunds(
        bytes32 transferKey,
        uint256 fromChain,
        uint256 bundleId_,
        uint256 sentAtTimestamp,
        uint256 expectedPaymentAmount,
        uint256 expectedFeeAmount,
        uint256 actualReceivedAmount,
        bool revertOnDuplicate
    ) internal {
        if (accountedTransfers[transferKey]) {
            if (revertOnDuplicate) revert RootSettler__AlreadyAccounted();
            return;
        }

        uint256 expectedTotalAmount = expectedPaymentAmount + expectedFeeAmount;
        uint256 paymentCredit = expectedPaymentAmount;
        uint256 feeCredit;

        if (actualReceivedAmount >= expectedTotalAmount) {
            // Any excess is conservatively tracked as additional fee liquidity.
            feeCredit = expectedFeeAmount + (actualReceivedAmount - expectedTotalAmount);
        } else {
            uint256 shortfall = expectedTotalAmount - actualReceivedAmount;
            // With protocol fee policy expected to stay >= bridge fee, shortfalls must be absorbable by message fees.
            require(shortfall <= expectedFeeAmount, RootSettler__InvalidValue());
            feeCredit = expectedFeeAmount - shortfall;
        }

        accountedTransfers[transferKey] = true;
        totalAvailablePayment += paymentCredit;
        totalAvailableFees += feeCredit;

        emit FundsReceived(
            transferKey,
            fromChain,
            bundleId_,
            sentAtTimestamp,
            expectedPaymentAmount,
            expectedFeeAmount,
            actualReceivedAmount
        );
    }
}
