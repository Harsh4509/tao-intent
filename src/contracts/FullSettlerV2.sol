// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

// -------------------------------- OPENZEPPELIN --------------------------------
import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

// --------------------------------- INTERNAL -----------------------------------
import {
    IOriginSettler,
    IDestinationSettler,
    GaslessCrossChainOrder,
    OnchainCrossChainOrder,
    ResolvedCrossChainOrder,
    Output,
    FillInstruction
} from "../interfaces/external/ERC7683.sol";
import {IBlacklistable} from "../interfaces/external/IBlacklistable.sol";
import {IV3SwapRouter} from "../interfaces/external/IV3SwapRouter.sol";
import {IWETH9} from "../interfaces/external/IWETH9.sol";
import {IFullSettlerV2} from "../interfaces/IFullSettlerV2.sol";
import {SendParam, MessagingFee} from "@layerzerolabs/lz-evm-oapp-v2/contracts/oft/interfaces/IOFT.sol";
import {IStargate} from "@stargate-v2/interfaces/IStargate.sol";
import {LZComposeOptions} from "../libraries/LZComposeOptions.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {AddressToBytes32} from "../libraries/AddressConversion.sol";
import {SettlerCommonLib} from "../libraries/SettlerCommonLib.sol";

/**
 * @title FullSettlerV2
 * @notice V2 origin and destination settler. Escrowed USDC bridges to the root settler through Stargate.
 * @dev A copy of the V1 settler, not a child of it, so a hotfix of the deployed V1 does not change this bytecode.
 *      `TaoFullSettlerV2` may override `_transferInputTokens` and `_executeFill`.
 */
contract FullSettlerV2 is IFullSettlerV2, AccessControl, Pausable, ReentrancyGuard {
    using AddressToBytes32 for address;
    using AddressToBytes32 for bytes32;
    using SafeERC20 for IERC20;

    // ============================================================================
    //                         Constants & Immutables
    // ============================================================================

    /// @notice Sentinel address representing the native token (ETH / TAO / etc.)
    address public constant NATIVE_TOKEN = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    /// @notice Maximum time after `block.timestamp` until `fillDeadline` when opening an intent (`open` / `resolve`).
    uint256 public constant MAX_FILL_DEADLINE_DURATION = 1 days;

    /// @notice Role allowed to bridge escrowed USDC to the settlement chain (`sendFundsToSettlementChain`).
    bytes32 public constant BRIDGER_ROLE = keccak256("BRIDGER_ROLE");

    /// @notice Role allowed to refund escrowed tokens for unfilled orders (`refund`).
    bytes32 public constant REFUNDER_ROLE = keccak256("REFUNDER_ROLE");

    /// @notice Role allowed to fill orders on the destination chain (`fill`).
    bytes32 public constant SOLVER_ROLE = keccak256("SOLVER_ROLE");

    /// @notice Role allowed to pause (`pause`). Intended for a fast-reacting EOA or low-threshold
    ///         multisig; unpausing stays with `DEFAULT_ADMIN_ROLE` so a compromised pauser can only
    ///         cause downtime, never resume a broken system.
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    /// @notice EIP-712 type hash for a gasless order.
    bytes32 private constant GASLESS_ORDER_TYPEHASH = keccak256(
        "GaslessCrossChainOrder(address originSettler,address user,uint256 nonce,uint256 originChainId,uint32 openDeadline,uint32 fillDeadline,bytes32 orderDataType,bytes orderData)"
    );
    bytes32 private constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    /// @notice EIP-712 type hash for onchain order data
    bytes32 public constant ONCHAIN_ORDER_DATA_TYPEHASH = keccak256(
        "InputOrderData(address user,address inputTokenToSwapFrom,uint24 poolFee,uint256 inputAmountToSwapFrom,uint32 swapDeadline,address inputToken,uint256 inputAmount,address outputToken,uint256 outputAmount,uint256 destinationChainId,bytes32 recipient,uint16 maxProtocolFeeBps,bytes subtensorData,address refundTo,bytes32 deliveryBeneficiary,uint32 deliveryEid)"
    );

    /// @notice The USDC token address used for orders
    address public immutable i_usdcAddress;
    /// @notice The chain ID where settlements occur
    uint256 public immutable i_settlementChainId;
    /// @notice The USDC token address on the settlement chain
    address public immutable i_settlementChainUsdcAddress;
    /// @notice The wrapped native token (e.g. WETH / WTAO)
    IWETH9 public immutable i_WETH;
    /// @notice The root settler contract address
    address public immutable i_rootSettlerAddress;
    /// @notice Destination chain where stake-intent output token constraints apply (Subtensor EVM chain).
    uint256 public immutable i_subtensorChainId;
    /// @notice LayerZero destination endpoint ID for the settlement-chain bridge.
    uint32 public immutable i_bridgeDstEid;
    /// @notice Stargate adapter address.
    address public immutable i_stargateAdapter;

    /// @notice Gas limit for the lzCompose() call on the destination chain. Default 200k.
    uint128 public lzComposeGasLimit = 200_000;

    // ============================================================================
    //                            State Variables
    // ============================================================================

    /// @notice Order status indexed by order ID
    mapping(bytes32 orderId => OrderStatus) public orderStatus;
    /// @notice Destination settler address indexed by chain ID
    mapping(uint256 chainId => bytes32 destinationSettler) public chainToDestinationSettler;
    /// @notice Fill record hash indexed by order ID, set when an order is filled
    mapping(bytes32 orderId => bytes32 fillRecordHash) public fillRecords;
    /// @notice Protocol fee charged at open time for each order ID
    mapping(bytes32 orderId => uint256 feeAmount) public orderFee;

    /// @notice Global nonce incremented for each newly opened order.
    ///         Included in the orderId computation so that two orders with
    ///         identical parameters still receive distinct identifiers.
    uint256 public orderNonce;
    /// @notice Next nonce `openFor` accepts for `user`. `open` does not move it.
    mapping(address user => uint256 nonce) public userNonce;
    /// @dev Set for the duration of an `openFor` pull. Zero means the caller pays.
    address private _openForUser;

    /// @notice The protocol fee in basis points
    uint16 public protocolFeeBps;
    /// @notice Cross-chain protocol fees not yet bridged.
    uint256 public balanceInFees;
    /// @notice Cross-chain USDC escrow. `sendFundsToSettlementChain` draws this balance.
    uint256 public balanceEscrowed;
    /// @notice Same-chain protocol fees from filled orders, per escrow token. `withdrawSameChainFees` releases them.
    mapping(address token => uint256 amount) public balanceSameChainFees;
    /// @notice Same-chain fees on orders that are still Deposited. A fill moves them into `balanceSameChainFees`.
    mapping(address token => uint256 amount) public pendingSameChainFees;
    /// @notice Same-chain escrow, per input token. Not bridgeable. A fill pays this to `payTo`.
    mapping(address token => uint256 amount) public balanceSameChain;
    /// @notice The V3 swap router used for token swaps
    address public router;

    // ============================================================================
    //                             Constructor
    // ============================================================================

    /**
     * @notice Initializes immutables, grants admin and bridger roles, and wires USDC/WETH and root settler addresses.
     * @param usdcAddress             The USDC token address used for orders.
     * @param settlementChainId       The chain ID where settlements occur.
     * @param settlementChainUsdcAddress The USDC token address on the settlement chain.
     * @param wethAddress             The wrapped native token address (e.g. WETH / WTAO).
     * @param defaultAdmin            The address granted DEFAULT_ADMIN_ROLE.
     * @param rootSettlerAddress      The root settler contract address.
     * @param subtensorChainId        The Subtensor destination chain ID for stake-intent output constraints.
     * @param stargateAdapter         Stargate pool used to bridge escrowed USDC.
     * @param dstEid                  LayerZero endpoint id of the settlement chain.
     */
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
    ) {
        require(usdcAddress != address(0), FullSettler__InvalidConfig());
        require(settlementChainUsdcAddress != address(0), FullSettler__InvalidConfig());
        require(settlementChainId != 0, FullSettler__InvalidConfig());
        require(wethAddress != address(0), FullSettler__InvalidConfig());
        require(defaultAdmin != address(0), FullSettler__InvalidConfig());
        require(rootSettlerAddress != address(0), FullSettler__InvalidConfig());
        require(subtensorChainId != 0, FullSettler__InvalidConfig());
        require(stargateAdapter != address(0), FullSettler__InvalidConfig());
        require(dstEid != 0, FullSettler__InvalidConfig());

        i_usdcAddress = usdcAddress;
        i_settlementChainUsdcAddress = settlementChainUsdcAddress;
        i_settlementChainId = settlementChainId;
        i_WETH = IWETH9(wethAddress);
        i_rootSettlerAddress = rootSettlerAddress;
        i_subtensorChainId = subtensorChainId;
        i_stargateAdapter = stargateAdapter;
        i_bridgeDstEid = dstEid;
        _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        _grantRole(BRIDGER_ROLE, defaultAdmin);
        _grantRole(REFUNDER_ROLE, defaultAdmin);
        _grantRole(PAUSER_ROLE, defaultAdmin);
    }

    // ============================================================================
    //                               Receive
    // ============================================================================

    /// @notice Only the wrapped native token contract may push ETH here (e.g. on WETH.withdraw).
    /// @dev Virtual so TaoFullSettler can allow native from `address(this)` after swap unwrap to self.
    receive() external payable virtual {
        require(msg.sender == address(i_WETH), FullSettler__InvalidCall());
    }

    // ============================================================================
    //            External Functions - IOriginSettler Implementation
    // ============================================================================

    /// @inheritdoc IOriginSettler
    function openFor(
        GaslessCrossChainOrder calldata order,
        bytes calldata signature,
        bytes calldata originFillerData
    ) external override nonReentrant whenNotPaused {
        _verifyGaslessSignature(order, signature);
        (InputOrderData memory inputOrderData, bytes32 destinationSettler_) = _decodeGasless(order, originFillerData);

        OrderData memory orderData =
            _mapInputOrderDataToOrderData(inputOrderData, destinationSettler_, order.fillDeadline);

        orderData.nonce = order.nonce;
        userNonce[order.user] = order.nonce + 1;
        _openForUser = order.user;
        uint256 earnedProtocolFee = _collectInputTokens(inputOrderData);
        _openForUser = address(0);

        orderData.inputAmount = inputOrderData.inputAmount;
        bytes32 orderId = _orderId(orderData);
        require(orderStatus[orderId] == OrderStatus.None, FullSettler__InvalidOrderId());

        orderStatus[orderId] = OrderStatus.Deposited;
        orderFee[orderId] = earnedProtocolFee;

        emit Open(orderId, _getResolvedOrder(orderData, orderId, destinationSettler_, order.openDeadline));
    }

    /// @inheritdoc IOriginSettler
    function open(
        OnchainCrossChainOrder calldata order
    ) external payable virtual nonReentrant whenNotPaused {
        (InputOrderData memory inputOrderData, bytes32 destinationSettler_) = _decodeAndValidateOrder(order);

        // This check is done outside _decodeAndValidateOrder so we can reuse the validation on resolve.
        require(inputOrderData.user == msg.sender, FullSettler__InvalidOrderUser());

        OrderData memory orderData =
            _mapInputOrderDataToOrderData(inputOrderData, destinationSettler_, order.fillDeadline);

        uint256 earnedProtocolFee = _collectInputTokens(inputOrderData);

        orderData.inputAmount = inputOrderData.inputAmount;
        orderNonce++;
        orderData.nonce = orderNonce;
        bytes32 orderId = _orderId(orderData);
        require(orderStatus[orderId] == OrderStatus.None, FullSettler__InvalidOrderId());

        orderStatus[orderId] = OrderStatus.Deposited;
        orderFee[orderId] = earnedProtocolFee;

        emit Open(orderId, _getResolvedOrder(orderData, orderId, destinationSettler_, type(uint32).max));
    }

    /// @inheritdoc IOriginSettler
    function resolveFor(
        GaslessCrossChainOrder calldata order,
        bytes calldata originFillerData
    ) external view returns (ResolvedCrossChainOrder memory) {
        (InputOrderData memory inputOrderData, bytes32 destinationSettler_) = _decodeGasless(order, originFillerData);

        OrderData memory orderData =
            _mapInputOrderDataToOrderData(inputOrderData, destinationSettler_, order.fillDeadline);
        if (protocolFeeBps != 0) {
            uint256 fee = (orderData.inputAmount * protocolFeeBps) / 10_000;
            orderData.inputAmount -= fee;
        }
        orderData.nonce = order.nonce;
        // The id matches openFor only for a direct pull. A swap or a redeem replaces
        // inputAmount with the amount received, so the id to index is the one in Open.
        return _getResolvedOrder(orderData, _orderId(orderData), destinationSettler_, order.openDeadline);
    }

    /// @inheritdoc IOriginSettler
    function resolve(
        OnchainCrossChainOrder calldata order
    ) external view returns (ResolvedCrossChainOrder memory) {
        (InputOrderData memory inputOrderData, bytes32 destinationSettler_) = _decodeAndValidateOrder(order);

        OrderData memory orderData =
            _mapInputOrderDataToOrderData(inputOrderData, destinationSettler_, order.fillDeadline);

        // Mirror the same protocol fee semantics used in open(): orderData.inputAmount
        // represents the net amount after protocol fee deduction when protocolFeeBps > 0.
        if (protocolFeeBps != 0) {
            uint256 fee = (orderData.inputAmount * protocolFeeBps) / 10_000;
            orderData.inputAmount -= fee;
        }

        // resolve() is a pure view into the logical order parameters and does
        // not assign a global nonce; callers that need the actual on-chain
        // orderId should rely on the Open event instead.
        bytes32 orderId = _orderId(orderData);

        return _getResolvedOrder(orderData, orderId, destinationSettler_, type(uint32).max);
    }

    /**
     * @notice Sends the held USDC funds to the settlement chain.
     * @param bundleId_ The bundle these funds are associated with.
     * @param paymentAmount The payment amount to bridge.
     * @param feeAmount The fees corresponding to the payments to bridge.
     * @dev Escrow accounting is reduced before the bridge call, so a callback cannot spend
     *      the same balance. A reverting bridge restores it. Callable only by `BRIDGER_ROLE`
     *      so arbitrary callers cannot drain escrow and break refunds.
     */
    function sendFundsToSettlementChain(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount
    ) external payable nonReentrant whenNotPaused onlyRole(BRIDGER_ROLE) {
        uint256 totalAmount = paymentAmount + feeAmount;
        require(totalAmount != 0, FullSettler__InvalidAmount());
        require(balanceEscrowed >= paymentAmount, FullSettler__InsufficientEscrowedBalance());
        require(balanceInFees >= feeAmount, FullSettler__InvalidAmount());

        balanceEscrowed -= paymentAmount;
        balanceInFees -= feeAmount;
        _bridgeFundsToSettlementChain(bundleId_, paymentAmount, feeAmount, msg.value);
    }

    // ============================================================================
    //           External Functions - IDestinationSettler Implementation
    // ============================================================================

    /// @inheritdoc IDestinationSettler
    function fill(
        bytes32 orderId,
        bytes calldata originData,
        bytes calldata fillerData
    ) external payable override nonReentrant whenNotPaused onlyRole(SOLVER_ROLE) {
        // abi.encode(FillData) starts with the tuple offset. The address word is next, and
        // abi.decode would keep only its low 20 bytes.
        require(fillerData.length >= 64 && uint256(bytes32(fillerData[:32])) == 32, FullSettlerV2__InvalidPayTo());
        bytes32 rawPayTo = bytes32(fillerData[32:64]);
        require(
            rawPayTo != bytes32(0) && rawPayTo != address(this).toBytes32()
                && rawPayTo == rawPayTo.toAddress().toBytes32(),
            FullSettlerV2__InvalidPayTo()
        );
        FillData memory fillData = abi.decode(fillerData, (FillData));

        uint32 fillTimestamp = uint32(block.timestamp);
        address solver = msg.sender;
        OrderData memory order = abi.decode(originData, (OrderData));
        _validateDelivery(order.deliveryBeneficiary, order.deliveryEid);

        require(order.destinationSettler == address(this).toBytes32(), FullSettler__InvalidCall());
        require(order.destinationChainId == block.chainid, FullSettler__WrongChain(order.destinationChainId));
        require(_orderId(order) == orderId, FullSettler__InvalidOrderId());
        require(block.timestamp < order.fillDeadline, FullSettler__TimestampPassed());
        require(order.outputAmount != 0, FullSettler__InvalidAmount());

        address recipientAddress = order.recipient.toAddress();

        require(fillRecords[orderId] == bytes32(0), FullSettler__FillAlreadyExecuted());
        fillRecords[orderId] = SettlerCommonLib.fillRecordHash(solver, fillTimestamp);

        _executeFill(order, solver, recipientAddress, fillData.swapData);
        if (order.originChainId == order.destinationChainId) {
            _settleSameChain(order, fillData.payTo);
        }

        emit IntentFilled(solver, fillData.payTo, order);
    }

    // ============================================================================
    //                      External Functions - Admin
    // ============================================================================

    /// @notice Pauses all critical functions. Only callable by `PAUSER_ROLE`.
    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    /// @notice Unpauses all critical functions. Only callable by admin.
    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }

    /**
     * @notice Refunds the escrowed input tokens for an unfilled order.
     * @param orderData The order data of the unfilled order.
     * @dev Can only be called by the refunder after the fill deadline has passed.
     *      The caller must have verified off-chain that the order was not filled
     *      on the destination chain before calling this function.
     *      Pays `orderData.refundTo`. Open rejects `address(0)` and `address(this)`.
     *      If `refundTo` is blacklisted on the input token and `user` is not, pays `user` instead.
     */
    function refund(
        OrderData calldata orderData
    ) external nonReentrant onlyRole(REFUNDER_ROLE) {
        require(block.timestamp >= orderData.fillDeadline, FullSettler__DeadlineNotPassed());

        bytes32 orderId = _orderId(orderData);
        require(orderStatus[orderId] == OrderStatus.Deposited, FullSettler__InvalidOrderStatus());
        // Cross-chain fills are recorded on the destination. A same-chain fill is recorded here.
        require(fillRecords[orderId] == bytes32(0), FullSettler__FillAlreadyExecuted());

        orderStatus[orderId] = OrderStatus.Refunded;
        uint256 feeAmount = orderFee[orderId];
        delete orderFee[orderId];
        if (orderData.destinationChainId == orderData.originChainId) {
            balanceSameChain[orderData.inputToken] -= orderData.inputAmount;
            pendingSameChainFees[orderData.inputToken] -= feeAmount;
        } else {
            balanceEscrowed -= orderData.inputAmount;
            balanceInFees -= feeAmount;
        }

        // inputAmount does not include the fee, it is deducted on order creation. So we need to add it back here.
        uint256 amount = orderData.inputAmount + feeAmount;
        address recipient = orderData.refundTo;
        if (
            recipient != orderData.user && _usdcBlacklisted(orderData.inputToken, recipient)
                && !_usdcBlacklisted(orderData.inputToken, orderData.user)
        ) {
            recipient = orderData.user;
        }
        IERC20(orderData.inputToken).safeTransfer(recipient, amount);

        emit Refunded(orderId, orderData.user, recipient, amount);
    }

    /**
     * @notice Sets the destination settler for a given chainId.
     * @param chainId The chainId to set the destination settler for.
     * @param destinationSettler_ The address of the destination settler.
     */
    function setDestinationSettler(
        uint256 chainId,
        bytes32 destinationSettler_
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        chainToDestinationSettler[chainId] = destinationSettler_;
    }

    /**
     * @notice Sets the protocol fee in basis points.
     * @param newProtocolFeeBps The new protocol fee (max 10_000).
     */
    function setProtocolFeeBps(
        uint16 newProtocolFeeBps
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(newProtocolFeeBps <= 10_000, FullSettler__InvalidConfig());
        protocolFeeBps = newProtocolFeeBps;
    }

    /**
     * @notice Sets the V3 swap router for token swaps.
     * @param newRouter The address of the IV3SwapRouter.
     */
    function setRouter(
        address newRouter
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        router = newRouter;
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

    /// @notice Sends same-chain protocol fees of `token` to `to`. Escrow is not included.
    function withdrawSameChainFees(
        address token,
        address to,
        uint256 amount
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(to != address(0) && to != address(this), FullSettler__InvalidRefundTo());
        require(amount != 0 && amount <= balanceSameChainFees[token], FullSettler__InvalidAmount());
        balanceSameChainFees[token] -= amount;
        IERC20(token).safeTransfer(to, amount);
    }

    // ============================================================================
    //                        Internal - Origin Logic
    // ============================================================================

    /**
     * @notice Collects input tokens for a given order, deducting the protocol fee if set.
     * @param orderData Open-path order fields; `inputAmount` may be reduced by the protocol fee.
     * @return earnedProtocolFee Fee portion taken from the user input and credited to fee accounting.
     */
    function _collectInputTokens(
        InputOrderData memory orderData
    ) internal returns (uint256 earnedProtocolFee) {
        _transferInputTokens(orderData);

        if (protocolFeeBps != 0) {
            earnedProtocolFee = (orderData.inputAmount * protocolFeeBps) / 10_000;
            orderData.inputAmount -= earnedProtocolFee;
        }

        // Same-chain escrow stays on this chain. Cross-chain escrow is what the bridge can send.
        if (orderData.destinationChainId == block.chainid) {
            pendingSameChainFees[orderData.inputToken] += earnedProtocolFee;
            balanceSameChain[orderData.inputToken] += orderData.inputAmount;
        } else {
            balanceInFees += earnedProtocolFee;
            balanceEscrowed += orderData.inputAmount;
        }
    }

    /**
     * @notice Transfers input tokens from the user to this contract, swapping if needed.
     * @param orderData User deposit path: native wrap, ERC-20 swap-to-USDC, or direct USDC pull.
     */
    function _transferInputTokens(
        InputOrderData memory orderData
    ) internal virtual {
        if (orderData.inputTokenToSwapFrom == NATIVE_TOKEN) {
            // amountIn of 0 tells SwapRouter02 to swap its own balance of tokenIn.
            require(orderData.inputAmountToSwapFrom != 0, FullSettler__InvalidCall());
            require(msg.value == orderData.inputAmountToSwapFrom, FullSettler__InvalidCall());
            i_WETH.deposit{value: msg.value}();
            _swapOnRouter(address(i_WETH), orderData);
            return;
        }

        require(msg.value == 0, FullSettler__InvalidCall());

        if (orderData.inputTokenToSwapFrom != address(0)) {
            require(orderData.inputAmountToSwapFrom != 0, FullSettler__InvalidCall());
            IERC20(orderData.inputTokenToSwapFrom)
                .safeTransferFrom(_tokenPayer(), address(this), orderData.inputAmountToSwapFrom);
            _swapOnRouter(orderData.inputTokenToSwapFrom, orderData);
        } else {
            require(orderData.inputAmountToSwapFrom == 0, FullSettler__InvalidCall());
            // TODO: This might be problematic for tokens with fees on transfer. Must be discussed with business.
            IERC20(orderData.inputToken).safeTransferFrom(_tokenPayer(), address(this), orderData.inputAmount);
        }
    }

    /**
     * @notice Swaps an input token to USDC via the configured V3 router.
     * @param tokenIn   The token to swap from.
     * @param orderData The order data containing swap parameters and the minimum output amount.
     */
    function _swapOnRouter(
        address tokenIn,
        InputOrderData memory orderData
    ) internal {
        require(router != address(0), FullSettler__SwapRouterNotSet());
        require(block.timestamp <= orderData.swapDeadline, FullSettler__TimestampPassed());

        IERC20(tokenIn).forceApprove(router, orderData.inputAmountToSwapFrom);
        uint256 amountOut = IV3SwapRouter(router)
            .exactInputSingle(
                IV3SwapRouter.ExactInputSingleParams({
                    tokenIn: tokenIn,
                    tokenOut: i_usdcAddress,
                    fee: orderData.poolFee,
                    recipient: address(this),
                    amountIn: orderData.inputAmountToSwapFrom,
                    amountOutMinimum: orderData.inputAmount,
                    sqrtPriceLimitX96: 0
                })
            );

        // The router should have reverted in this case, but we'll be defensive.
        require(amountOut >= orderData.inputAmount, FullSettler__SwapAmountTooLow());
        orderData.inputAmount = amountOut;
    }

    /**
     * @notice Returns the resolved order for a given order data, order ID, and destination settler.
     * @param order Canonical order after mapping from user input.
     * @param orderId Deterministic order identifier for this settlement system.
     * @param destinationSettler_ Destination settler contract address (bytes32) for the fill leg.
     * @return resolved Resolved cross-chain order (ERC-7683) for emitters and fillers.
     */
    function _getResolvedOrder(
        OrderData memory order,
        bytes32 orderId,
        bytes32 destinationSettler_,
        uint32 openDeadline
    ) internal view returns (ResolvedCrossChainOrder memory) {
        Output[] memory maxSpent = new Output[](1);
        maxSpent[0] = Output({
            token: order.outputToken == NATIVE_TOKEN ? bytes32(0) : order.outputToken.toBytes32(),
            amount: order.outputAmount,
            recipient: order.recipient,
            chainId: order.destinationChainId
        });

        bool sameChain = order.originChainId == order.destinationChainId;
        Output[] memory minReceived = new Output[](1);
        minReceived[0] = Output({
            token: (sameChain ? order.inputToken : i_settlementChainUsdcAddress).toBytes32(),
            amount: order.inputAmount,
            recipient: bytes32(0),
            chainId: sameChain ? block.chainid : i_settlementChainId
        });

        FillInstruction[] memory fillInstructions = new FillInstruction[](1);
        fillInstructions[0] = FillInstruction({
            destinationChainId: order.destinationChainId,
            destinationSettler: destinationSettler_,
            originData: abi.encode(order)
        });

        return ResolvedCrossChainOrder({
            user: order.user,
            originChainId: block.chainid,
            openDeadline: openDeadline,
            fillDeadline: order.fillDeadline,
            orderId: orderId,
            maxSpent: maxSpent,
            minReceived: minReceived,
            fillInstructions: fillInstructions
        });
    }

    /**
     * @notice Decodes and validates an OnchainCrossChainOrder.
     * @param order User-submitted onchain order envelope (`orderData` must be the canonical
     *        encoding of `InputOrderData`).
     * @return inputOrderData Decoded and validated intent parameters.
     * @return destinationSettler_ Configured destination settler for `inputOrderData.destinationChainId`.
     */
    function _decodeAndValidateOrder(
        OnchainCrossChainOrder memory order
    ) internal view returns (InputOrderData memory inputOrderData, bytes32 destinationSettler_) {
        require(order.orderDataType == ONCHAIN_ORDER_DATA_TYPEHASH, FullSettler__InvalidOrderDataType());

        inputOrderData = abi.decode(order.orderData, (InputOrderData));
        // abi.decode accepts the pre-refundTo layout and reads subtensorData.length as refundTo.
        require(
            keccak256(abi.encode(inputOrderData)) == keccak256(order.orderData), FullSettler__InvalidOrderDataType()
        );
        _validateSameChain(inputOrderData);

        _validateOpenOrder(inputOrderData, order.fillDeadline);
        _validateProtocolFee(inputOrderData.maxProtocolFeeBps);

        destinationSettler_ = _destinationSettler(inputOrderData.destinationChainId);
        require(destinationSettler_ != bytes32(0), FullSettler__DestinationSettlerNotSet());
    }

    /// @dev The base settler rejects every same-chain open. OftFullSettlerV2 allows the two wst pairs.
    function _validateSameChain(
        InputOrderData memory inputOrderData
    ) internal view virtual {
        require(
            inputOrderData.destinationChainId != block.chainid,
            FullSettler__WrongChain(inputOrderData.destinationChainId)
        );
    }

    /// @dev `open` pulls from the caller. `openFor` pulls from `order.user`.
    function _tokenPayer() internal view virtual returns (address) {
        return _openForUser == address(0) ? msg.sender : _openForUser;
    }

    function _decodeGasless(
        GaslessCrossChainOrder calldata order,
        bytes calldata originFillerData
    ) internal view returns (InputOrderData memory inputOrderData, bytes32 destinationSettler_) {
        require(originFillerData.length == 0, FullSettler__InvalidCall());
        require(order.originSettler == address(this), FullSettler__InvalidCall());
        require(order.originChainId == block.chainid, FullSettler__WrongChain(order.originChainId));
        require(block.timestamp <= order.openDeadline, FullSettler__TimestampPassed());
        require(order.nonce == userNonce[order.user], FullSettlerV2__InvalidNonce());

        (inputOrderData, destinationSettler_) = _decodeAndValidateOrder(
            OnchainCrossChainOrder({
                fillDeadline: order.fillDeadline, orderDataType: order.orderDataType, orderData: order.orderData
            })
        );
        require(inputOrderData.user == order.user, FullSettler__InvalidOrderUser());
        if (inputOrderData.subtensorData.length >= 32) {
            uint256 operationType;
            bytes memory subtensorData = inputOrderData.subtensorData;
            assembly ("memory-safe") {
                operationType := mload(add(subtensorData, 32))
            }
            // AlphaStake as the input unstakes msg.sender. A destination of Subtensor is an output stake.
            require(
                operationType != 1 || inputOrderData.destinationChainId == i_subtensorChainId,
                FullSettler__InvalidCall()
            );
        }
    }

    function _verifyGaslessSignature(
        GaslessCrossChainOrder calldata order,
        bytes calldata signature
    ) internal view {
        bytes32 structHash = keccak256(
            abi.encode(
                GASLESS_ORDER_TYPEHASH,
                order.originSettler,
                order.user,
                order.nonce,
                order.originChainId,
                order.openDeadline,
                order.fillDeadline,
                order.orderDataType,
                keccak256(order.orderData)
            )
        );
        bytes32 digest = MessageHashUtils.toTypedDataHash(
            keccak256(
                abi.encode(
                    EIP712_DOMAIN_TYPEHASH, keccak256("FullSettlerV2"), keccak256("1"), block.chainid, address(this)
                )
            ),
            structHash
        );
        require(ECDSA.recover(digest, signature) == order.user, FullSettlerV2__InvalidSignature());
    }

    /// @dev Empty here: a same-chain open never deposits. OftFullSettlerV2 pays `payTo`.
    function _settleSameChain(
        OrderData memory,
        address
    ) internal virtual {}

    /**
     * @notice Maps InputOrderData to OrderData by adding the destination settler.
     * @param inputOrderData Fields from the user `orderData` blob.
     * @param destinationSettler_ Resolved destination settler for this chain pair.
     * @param fillDeadline Fill deadline carried from the onchain order envelope.
     * @return orderData Order payload used for resolution, events, and destination fills.
     */
    function _mapInputOrderDataToOrderData(
        InputOrderData memory inputOrderData,
        bytes32 destinationSettler_,
        uint32 fillDeadline
    ) internal view returns (OrderData memory) {
        return OrderData({
            user: inputOrderData.user,
            fillDeadline: fillDeadline,
            inputToken: inputOrderData.inputToken,
            inputAmount: inputOrderData.inputAmount,
            outputToken: inputOrderData.outputToken,
            outputAmount: inputOrderData.outputAmount,
            originChainId: block.chainid,
            destinationChainId: inputOrderData.destinationChainId,
            recipient: inputOrderData.recipient,
            destinationSettler: destinationSettler_,
            subtensorData: inputOrderData.subtensorData,
            nonce: 0,
            refundTo: inputOrderData.refundTo,
            deliveryBeneficiary: inputOrderData.deliveryBeneficiary,
            deliveryEid: inputOrderData.deliveryEid
        });
    }

    /**
     * @notice Returns the destination settler for a given chain ID.
     * @param chainId Destination chain to look up.
     * @return Configured destination settler address as `bytes32`, or zero if unset.
     */
    function _destinationSettler(
        uint256 chainId
    ) internal view virtual returns (bytes32) {
        return chainToDestinationSettler[chainId];
    }

    function _orderId(
        OrderData memory order
    ) internal pure returns (bytes32) {
        return keccak256(abi.encode(order));
    }

    /// @dev Both empty is a normal order. A beneficiary without an endpoint, or the reverse, is rejected.
    function _validateDelivery(
        bytes32 beneficiary,
        uint32 eid
    ) internal pure {
        require((beneficiary == bytes32(0)) == (eid == 0), FullSettlerV2__InvalidDelivery());
    }

    /**
     * @notice Validates input order data and fill deadline for open().
     * @param inputOrderData Decoded open parameters (amounts, tokens, recipient).
     * @param orderFillDeadline Latest time by which the order must be filled on the destination;
     *        must be strictly after `block.timestamp` and at most `MAX_FILL_DEADLINE_DURATION` later.
     */
    function _validateOpenOrder(
        InputOrderData memory inputOrderData,
        uint32 orderFillDeadline
    ) internal view {
        _validateDelivery(inputOrderData.deliveryBeneficiary, inputOrderData.deliveryEid);
        // Only the Subtensor settler can fill a delivery, and a stake or TAO transfer is not a vault output.
        if (inputOrderData.deliveryBeneficiary != bytes32(0)) {
            require(
                inputOrderData.destinationChainId == i_subtensorChainId && inputOrderData.subtensorData.length == 0,
                FullSettlerV2__InvalidDelivery()
            );
        }
        require(inputOrderData.inputAmount != 0, FullSettler__InvalidAmount());
        // TODO: This will be supported in V3
        _validateEscrowToken(inputOrderData);
        // address(0) cannot receive USDC. A transfer to this contract succeeds without
        // moving the balance, which would drop the escrow counters.
        require(
            inputOrderData.refundTo != address(0) && inputOrderData.refundTo != address(this),
            FullSettler__InvalidRefundTo()
        );
        require(block.timestamp < orderFillDeadline, FullSettler__TimestampPassed());
        require(
            uint256(orderFillDeadline) <= block.timestamp + MAX_FILL_DEADLINE_DURATION,
            FullSettler__FillDeadlineTooFar()
        );
        _validateSubtensorDataForOpen(inputOrderData);
        _validateDestination(inputOrderData.recipient);
    }

    /// @dev Direct escrow is USDC. OftFullSettlerV2 also escrows a wst OFT on a same-chain sell.
    function _validateEscrowToken(
        InputOrderData memory inputOrderData
    ) internal view virtual {
        require(inputOrderData.inputToken == i_usdcAddress, FullSettler__InvalidInputToken());
    }

    /**
     * @notice Validates that the configured protocol fee does not exceed the user's cap.
     * @param maxFeeBps User-authorized maximum protocol fee in basis points, or `type(uint16).max` for no cap.
     */
    function _validateProtocolFee(
        uint16 maxFeeBps
    ) internal view {
        if (maxFeeBps != type(uint16).max) {
            require(protocolFeeBps <= maxFeeBps, FullSettler__ProtocolFeeExceedsMax());
        }
    }

    /**
     * @notice Validates subtensor-intent output constraints at open time.
     * @dev `subtensorData` is empty or at least 160 bytes (`SubtensorData`), with `SubtensorOperation`
     *      as the first word. Rejecting short / out-of-range payloads keeps orders fillable (still
     *      refundable after `fillDeadline`). `AlphaStake` (1) and `GammaMint` (3) require native or
     *      wrapped native output; `TransferTao` (2) requires native. Every op's netuid word must fit
     *      `uint32` (fill decode); AlphaStake/GammaMint also require `uint16`. AlphaStake, TransferTao,
     *      and GammaMint require a non-zero `recipientColdkey`; GammaMint also needs a deposit hotkey.
     */
    function _validateSubtensorDataForOpen(
        InputOrderData memory inputOrderData
    ) internal view {
        if (inputOrderData.destinationChainId != i_subtensorChainId) return;

        bytes memory subtensorData = inputOrderData.subtensorData;
        if (subtensorData.length == 0) return;
        // Short encodings make every fill's abi.decode revert; reject so the order is not unfillable.
        require(subtensorData.length >= 160, FullSettler__InvalidCall());

        uint256 operationType;
        uint256 netuidWord;
        assembly ("memory-safe") {
            operationType := mload(add(subtensorData, 32))
            netuidWord := mload(add(subtensorData, 64))
        }

        if (operationType > 3) {
            revert FullSettler__InvalidCall();
        }
        // Fill abi.decodes `netuid` as uint32 for every op.
        require(netuidWord <= type(uint32).max, FullSettler__InvalidCall());

        if (operationType == 1 || operationType == 3) {
            bool isNativeOutput = inputOrderData.outputToken == NATIVE_TOKEN;
            bool isWrappedNativeOutput = inputOrderData.outputToken == address(i_WETH);
            require(isNativeOutput || isWrappedNativeOutput, FullSettler__InvalidCall());
            require(netuidWord <= type(uint16).max, FullSettler__InvalidCall());
        }

        // The fill pays native only. Wrapped native would open and then revert on every fill.
        if (operationType == 2) {
            require(inputOrderData.outputToken == NATIVE_TOKEN, FullSettler__InvalidCall());
        }

        if (operationType == 1 || operationType == 2) {
            bytes32 recipientColdkey;
            assembly ("memory-safe") {
                recipientColdkey := mload(add(subtensorData, 128))
            }
            require(recipientColdkey != bytes32(0), FullSettler__InvalidRecipient());
        }

        if (operationType == 3) {
            bytes32 depositHotkey;
            bytes32 gammaRecipient;
            uint256 minGamma;
            assembly ("memory-safe") {
                depositHotkey := mload(add(subtensorData, 96))
                gammaRecipient := mload(add(subtensorData, 128))
                minGamma := mload(add(subtensorData, 160))
            }
            require(netuidWord != 0, FullSettler__InvalidCall());
            require(depositHotkey != bytes32(0), FullSettler__InvalidCall());
            require(gammaRecipient != bytes32(0), FullSettler__InvalidRecipient());
            require(minGamma != 0 && minGamma <= type(uint64).max, FullSettler__InvalidAmount());
        }
    }

    /**
     * @notice Validates destination recipient encoding.
     * @param destination Padded address (e.g. recipient). Zero is allowed; non-zero must be canonical.
     */
    function _validateDestination(
        bytes32 destination
    ) internal pure {
        if (destination == bytes32(0)) return;
        require(destination == destination.toAddress().toBytes32(), FullSettler__NonCanonicalRecipient());
    }

    /// @dev Reverts when an EVM payout would target the zero address.
    function _requireEvmRecipient(
        address recipientAddress
    ) internal pure {
        require(recipientAddress != address(0), FullSettler__InvalidRecipient());
    }

    // ============================================================================
    //                       Internal - Destination Logic
    // ============================================================================

    /**
     * @notice Executes the fill: either directly transfers tokens or performs a swap.
     * @param order Resolved destination-side order (outputs, tokens, amounts).
     * @param solver Address supplying output assets for this fill.
     * @param recipientAddress EVM recipient for native or ERC-20 outputs.
     * @param fillerData Optional ABI-encoded `SwapData` when a router swap is required.
     */
    function _executeFill(
        OrderData memory order,
        address solver,
        address recipientAddress,
        bytes memory fillerData
    ) internal virtual {
        require(order.deliveryBeneficiary == bytes32(0), FullSettler__InvalidCall());
        _requireEvmRecipient(recipientAddress);
        if (fillerData.length > 0) {
            require(msg.value == 0, FullSettler__InvalidAmount());
            _swapTokens(order, solver, recipientAddress, fillerData);
        } else {
            bool isNativeOutput = order.outputToken == NATIVE_TOKEN;
            bool isWethOutput = order.outputToken == address(i_WETH);
            if (msg.value > 0) {
                require(msg.value == order.outputAmount, FullSettler__InvalidAmount());
                require(isNativeOutput || isWethOutput, FullSettler__InvalidCall());
                if (isNativeOutput) {
                    (bool success,) = payable(recipientAddress).call{value: msg.value}("");
                    require(success, FullSettler__TransferFailed());
                } else {
                    i_WETH.deposit{value: msg.value}();
                    IERC20(address(i_WETH)).safeTransfer(recipientAddress, msg.value);
                }
            } else if (isNativeOutput) {
                IERC20(address(i_WETH)).safeTransferFrom(solver, address(this), order.outputAmount);
                i_WETH.withdraw(order.outputAmount);
                (bool success,) = payable(recipientAddress).call{value: order.outputAmount}("");
                require(success, FullSettler__TransferFailed());
            } else {
                // Transfer tokens from solver to recipient
                // TODO: This might be problematic for tokens with fees on transfer. Must be discussed with business.
                IERC20(order.outputToken).safeTransferFrom(solver, recipientAddress, order.outputAmount);
            }
        }
    }

    /**
     * @notice Swaps tokens on the router to produce the required output for the recipient.
     * @param order            The order data specifying output token and amount.
     * @param solver           The solver providing the input tokens.
     * @param recipientAddress The address to receive the output.
     * @param fillerData       ABI-encoded SwapData.
     * @return amountIn        The actual input amount consumed by the swap.
     */
    function _swapTokens(
        OrderData memory order,
        address solver,
        address recipientAddress,
        bytes memory fillerData
    ) internal returns (uint256 amountIn) {
        SwapData memory swapData = abi.decode(fillerData, (SwapData));
        require(swapData.inputToken != address(0) && swapData.inputAmount != 0, FullSettler__InvalidSwapData());
        require(block.timestamp <= swapData.swapDeadline, FullSettler__TimestampPassed());

        require(router != address(0), FullSettler__SwapRouterNotSet());
        IERC20(swapData.inputToken).safeTransferFrom(solver, address(this), swapData.inputAmount);
        IERC20(swapData.inputToken).forceApprove(router, swapData.inputAmount);

        bool isOutputNative = order.outputToken == NATIVE_TOKEN;
        uint256 tokenBefore;
        if (isOutputNative) {
            tokenBefore = i_WETH.balanceOf(address(this));
        } else {
            tokenBefore = IERC20(order.outputToken).balanceOf(recipientAddress);
        }
        amountIn = IV3SwapRouter(router)
            .exactOutputSingle(
                IV3SwapRouter.ExactOutputSingleParams({
                    tokenIn: swapData.inputToken,
                    tokenOut: isOutputNative ? address(i_WETH) : order.outputToken,
                    fee: swapData.poolFee,
                    recipient: isOutputNative ? address(this) : recipientAddress,
                    amountOut: order.outputAmount,
                    amountInMaximum: swapData.inputAmount,
                    sqrtPriceLimitX96: 0
                })
            );
        uint256 receivedToken;
        if (isOutputNative) {
            receivedToken = i_WETH.balanceOf(address(this)) - tokenBefore;
        } else {
            receivedToken = IERC20(order.outputToken).balanceOf(recipientAddress) - tokenBefore;
        }

        require(
            receivedToken == order.outputAmount, FullSettler__InvalidSwapWethOutput(receivedToken, order.outputAmount)
        );

        if (amountIn != swapData.inputAmount) {
            IERC20(swapData.inputToken).forceApprove(router, 0);
        }

        if (isOutputNative && recipientAddress != address(this)) {
            i_WETH.withdraw(order.outputAmount);
            (bool success,) = payable(recipientAddress).call{value: order.outputAmount}("");
            require(success, FullSettler__TransferFailed());
        }

        // Transfer back the leftover input amount to the refund address
        if (amountIn < swapData.inputAmount) {
            IERC20(swapData.inputToken).safeTransfer(swapData.refundAddress, swapData.inputAmount - amountIn);
        }
    }

    // ============================================================================
    //                      Internal - Bridge (Virtual)
    // ============================================================================

    /**
     * @notice Bridges escrowed USDC to the root settler through Stargate.
     * @param bundleId_ The bundle these funds are associated with.
     * @param paymentAmount The payment amount to bridge.
     * @param feeAmount The fees corresponding to the payments to bridge.
     * @param value ETH attached to `sendFundsToSettlementChain`.
     */
    function _bridgeFundsToSettlementChain(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount,
        uint256 value
    ) internal virtual {
        IStargate stargate = IStargate(i_stargateAdapter);
        uint256 totalAmount = paymentAmount + feeAmount;

        if (stargate.approvalRequired()) {
            IERC20(i_usdcAddress).forceApprove(i_stargateAdapter, totalAmount);
        }

        bytes memory composeMsg = abi.encode(block.chainid, bundleId_, block.timestamp, paymentAmount, feeAmount);
        SendParam memory sendParam = SendParam({
            dstEid: i_bridgeDstEid,
            to: i_rootSettlerAddress.toBytes32(),
            amountLD: totalAmount,
            minAmountLD: paymentAmount,
            extraOptions: LZComposeOptions.buildComposeOptions(lzComposeGasLimit),
            composeMsg: composeMsg,
            oftCmd: ""
        });

        MessagingFee memory fee = stargate.quoteSend(sendParam, false);
        require(value >= fee.nativeFee, FullSettlerV2__InsufficientNativeFee());
        stargate.send{value: fee.nativeFee}(sendParam, fee, payable(msg.sender));

        if (stargate.approvalRequired()) {
            IERC20(i_usdcAddress).forceApprove(i_stargateAdapter, 0);
        }

        if (value > fee.nativeFee) {
            (bool success,) = payable(msg.sender).call{value: value - fee.nativeFee}("");
            require(success, FullSettlerV2__RefundFailed());
        }
    }

    /// @dev Circle USDC returns a 0/1 bool. try/catch does not catch a successful call whose
    ///      returndata is not a bool, so decode manually and treat anything else as not blacklisted.
    function _usdcBlacklisted(
        address token,
        address account
    ) private view returns (bool) {
        (bool ok, bytes memory ret) = token.staticcall(abi.encodeCall(IBlacklistable.isBlacklisted, (account)));
        if (!ok || ret.length < 32) return false;
        return abi.decode(ret, (uint256)) == 1;
    }
}
