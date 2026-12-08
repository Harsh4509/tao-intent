// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IV3SwapRouter} from "../interfaces/external/IV3SwapRouter.sol";
import {IWETH9} from "../interfaces/external/IWETH9.sol";
import {SubtensorStakingLib} from "../libraries/SubtensorStakingLib.sol";

/**
 * @title TaoAlphaSwap
 * @notice Single-transaction alpha stake ↔ ERC20 swaps and DEX proxy routes on Subtensor EVM.
 * @dev Collapses stake transfer, wrap/unwrap, and Uniswap V3 router swaps. Staking logic mirrors TaoFullSettler.
 *
 * Token support: fee-on-transfer, deflationary, and other non-standard ERC20s are not supported.
 * Callers must use standard balance-preserving tokens only.
 *
 * Slippage on alpha routes: paths that include an alpha leg do not enforce minimums on intermediate
 * TAO/i_WTAO amounts (e.g. the ERC20→wTAO hop). Slippage is enforced only on the final deliverable —
 * `minTokenOut` when swapping alpha to ERC20, and `minAlphaOut` when swapping to alpha.
 */
contract TaoAlphaSwap is AccessControl, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ============================================================================
    //                         Errors & Events
    // ============================================================================

    error TaoAlphaSwap__FeeExceedsMax();
    error TaoAlphaSwap__InvalidAmount();
    error TaoAlphaSwap__InvalidCall();
    error TaoAlphaSwap__InvalidConfig();
    error TaoAlphaSwap__InvalidRecipient();
    error TaoAlphaSwap__ProxyFeeExceedsMax();
    error TaoAlphaSwap__SwapAmountTooLow();
    error TaoAlphaSwap__SwapRouterNotSet();
    error TaoAlphaSwap__TimestampPassed();
    error TaoAlphaSwap__TransferFailed();

    event AlphaSwappedForErc20(
        address indexed user,
        uint32 indexed netuid,
        bytes32 indexed delegatorHotkey,
        address tokenOut,
        uint256 alphaAmount,
        uint256 amountOut
    );

    event Erc20SwappedForAlpha(
        address indexed user,
        address indexed tokenIn,
        uint32 indexed netuid,
        bytes32 recipientColdkey,
        uint256 amountIn,
        uint256 alphaReceived
    );

    event Erc20SwappedForErc20(
        address indexed user,
        address indexed tokenIn,
        address indexed tokenOut,
        bytes32 recipientColdkey,
        uint256 amountIn,
        uint256 amountOut
    );

    event FeeBpsSet(uint16 newFeeBps);

    event ProxyFeeBpsSet(uint16 newProxyFeeBps);

    event FeesClaimed(address indexed receiver, address[] tokens, uint256[] amounts);

    // ============================================================================
    //                         Constants & State
    // ============================================================================

    /// @notice Sentinel address representing the native token (TAO).
    address public constant NATIVE_TOKEN = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    bytes32 public constant FEE_CLAIMER_ROLE = keccak256("FEE_CLAIMER_ROLE");

    /// @notice Role allowed to pause (`pause`). Intended for a fast-reacting EOA or low-threshold
    ///         multisig; unpausing stays with `DEFAULT_ADMIN_ROLE` so a compromised pauser can only
    ///         cause downtime, never resume a broken system.
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    IWETH9 public immutable i_WTAO;
    address public router;
    uint16 public feeBps;
    uint16 public proxyFeeBps;
    bytes32 public delegatorHotkey;

    // ============================================================================
    //                             Constructor
    // ============================================================================

    constructor(
        address wethAddress,
        address defaultAdmin,
        bytes32 _delegatorHotkey
    ) {
        require(wethAddress != address(0), TaoAlphaSwap__InvalidConfig());
        require(defaultAdmin != address(0), TaoAlphaSwap__InvalidConfig());
        require(_delegatorHotkey != bytes32(0), TaoAlphaSwap__InvalidConfig());
        i_WTAO = IWETH9(wethAddress);
        delegatorHotkey = _delegatorHotkey;
        _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        _grantRole(PAUSER_ROLE, defaultAdmin);
    }

    // ============================================================================
    //                               Receive
    // ============================================================================

    /// @notice Accept native from i_WTAO unwrap and from this contract during ERC20→alpha swap.
    receive() external payable {
        require(msg.sender == address(i_WTAO) || msg.sender == address(this), TaoAlphaSwap__InvalidCall());
    }

    // ============================================================================
    //                            External Functions
    // ============================================================================

    /// @notice Unstakes alpha from `msg.sender`, wraps measured TAO proceeds, swaps to `tokenOut`, and delivers output to caller.
    /// @dev Requires prior staking allowance to this contract via `transferStakeFrom`. `quotedTaoWei` is the minimum
    ///      native wei expected from unstaking; the full measured proceeds are wrapped and swapped.
    ///      Pass `NATIVE_TOKEN` as `tokenOut` to receive native TAO directly.
    ///      Slippage is enforced on the final ERC20/native output (`minTokenOut`), not on intermediate i_WTAO amounts.
    function swapAlphaForErc20(
        uint32 netuid,
        bytes32 delegatorHotkey_,
        uint256 alphaAmount,
        address tokenOut,
        uint256 quotedTaoWei,
        uint256 minTokenOut,
        uint24 poolFee,
        uint32 deadline,
        uint16 maxFeeBps
    ) external nonReentrant whenNotPaused returns (uint256 amountOut) {
        require(alphaAmount != 0 && quotedTaoWei != 0, TaoAlphaSwap__InvalidAmount());
        require(tokenOut != address(0), TaoAlphaSwap__InvalidCall());
        require(block.timestamp <= deadline, TaoAlphaSwap__TimestampPassed());
        require(feeBps <= maxFeeBps, TaoAlphaSwap__FeeExceedsMax());

        uint256 produced = SubtensorStakingLib.unstakeAndMeasureProceeds(
            address(this), msg.sender, delegatorHotkey_, netuid, alphaAmount, quotedTaoWei
        );

        if (tokenOut == NATIVE_TOKEN) {
            uint256 fee = _feeAmount(produced);
            amountOut = produced - fee;
            require(amountOut >= minTokenOut, TaoAlphaSwap__SwapAmountTooLow());
            (bool success,) = payable(msg.sender).call{value: amountOut}("");
            require(success, TaoAlphaSwap__TransferFailed());
        } else {
            i_WTAO.deposit{value: produced}();

            if (tokenOut == address(i_WTAO)) {
                uint256 fee = _feeAmount(produced);
                amountOut = produced - fee;
                require(amountOut >= minTokenOut, TaoAlphaSwap__SwapAmountTooLow());
                IERC20(address(i_WTAO)).safeTransfer(msg.sender, amountOut);
            } else {
                uint256 grossOut = _swapExactInput(
                    address(i_WTAO), tokenOut, produced, _minGrossForNet(minTokenOut), poolFee, address(this)
                );
                uint256 fee = _feeAmount(grossOut);
                amountOut = grossOut - fee;
                IERC20(tokenOut).safeTransfer(msg.sender, amountOut);
            }
        }

        emit AlphaSwappedForErc20(msg.sender, netuid, delegatorHotkey_, tokenOut, alphaAmount, amountOut);
    }

    /// @notice Accepts native TAO or pulls ERC20 from caller, swaps to i_WTAO if needed, unwraps, stakes, and transfers alpha to `recipientColdkey`.
    /// @dev Pass `recipientColdkey = bytes32(0)` to use `addressMapping(msg.sender)`.
    ///      Pass `NATIVE_TOKEN` as `tokenIn` and send native value to stake TAO directly.
    ///      Slippage is enforced on the final alpha output (`minAlphaOut`), not on intermediate i_WTAO from the DEX leg.
    function swapErc20ForAlpha(
        address tokenIn,
        uint256 amountIn,
        uint32 netuid,
        bytes32 recipientColdkey,
        uint256 minAlphaOut,
        uint24 poolFee,
        uint32 deadline,
        uint16 maxFeeBps
    ) external payable nonReentrant whenNotPaused returns (uint256 alphaReceived) {
        require(amountIn != 0, TaoAlphaSwap__InvalidAmount());
        require(tokenIn != address(0), TaoAlphaSwap__InvalidCall());
        require(block.timestamp <= deadline, TaoAlphaSwap__TimestampPassed());
        require(feeBps <= maxFeeBps, TaoAlphaSwap__FeeExceedsMax());

        if (recipientColdkey == bytes32(0)) {
            recipientColdkey = SubtensorStakingLib.mappedColdkey(msg.sender);
        }

        uint256 nativeToStake;
        if (tokenIn == NATIVE_TOKEN) {
            require(msg.value == amountIn, TaoAlphaSwap__InvalidAmount());
            uint256 fee = _feeAmount(amountIn);
            nativeToStake = amountIn - fee;
        } else {
            require(msg.value == 0, TaoAlphaSwap__InvalidCall());
            uint256 swapAmount = _pullTokenInForSwap(tokenIn, amountIn);

            uint256 wTaoToStake;
            if (tokenIn == address(i_WTAO)) {
                wTaoToStake = swapAmount;
            } else {
                uint256 wTaoBefore = i_WTAO.balanceOf(address(this));
                _swapExactInput(tokenIn, address(i_WTAO), swapAmount, 0, poolFee, address(this));
                wTaoToStake = i_WTAO.balanceOf(address(this)) - wTaoBefore;
            }

            require(wTaoToStake > 0, TaoAlphaSwap__InvalidAmount());
            i_WTAO.withdraw(wTaoToStake);
            nativeToStake = wTaoToStake;
        }

        alphaReceived = SubtensorStakingLib.addStakeOnBehalf(
            address(this), delegatorHotkey, netuid, recipientColdkey, nativeToStake, minAlphaOut
        );

        emit Erc20SwappedForAlpha(msg.sender, tokenIn, netuid, recipientColdkey, amountIn, alphaReceived);
    }

    /// @notice Swaps ERC20 or native TAO via Uniswap V3 proxy routes without an alpha leg.
    /// @dev Uses `proxyFeeBps` (not `feeBps`). Fee is deducted from the delivered amount.
    ///      For `tokenOut == NATIVE_TOKEN`: `recipientColdkey == 0` sends native to `msg.sender` on EVM;
    ///      non-zero coldkey sends to substrate free balance. wTAO→native requires non-zero coldkey (use `i_WTAO.withdraw` for EVM native).
    function swapErc20ForErc20(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minAmountOut,
        bytes32 recipientColdkey,
        uint24 poolFee,
        uint32 deadline,
        uint16 maxProxyFeeBps
    ) external payable nonReentrant whenNotPaused returns (uint256 amountOut) {
        require(amountIn != 0, TaoAlphaSwap__InvalidAmount());
        require(tokenIn != address(0) && tokenOut != address(0), TaoAlphaSwap__InvalidCall());
        require(tokenIn != tokenOut, TaoAlphaSwap__InvalidCall());
        require(block.timestamp <= deadline, TaoAlphaSwap__TimestampPassed());
        require(proxyFeeBps <= maxProxyFeeBps, TaoAlphaSwap__ProxyFeeExceedsMax());

        if (tokenOut == NATIVE_TOKEN) {
            amountOut = _swapErc20ForNative(tokenIn, amountIn, minAmountOut, recipientColdkey, poolFee);
        } else if (tokenIn == NATIVE_TOKEN) {
            require(msg.value == amountIn, TaoAlphaSwap__InvalidAmount());
            require(tokenOut != address(i_WTAO), TaoAlphaSwap__InvalidCall());
            i_WTAO.deposit{value: amountIn}();
            uint256 grossOut = _swapExactInput(
                address(i_WTAO), tokenOut, amountIn, _minGrossForNetProxy(minAmountOut), poolFee, address(this)
            );
            amountOut = _deliverProxyErc20Out(tokenOut, grossOut);
        } else if (tokenOut == address(i_WTAO)) {
            require(msg.value == 0, TaoAlphaSwap__InvalidCall());
            IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);
            uint256 grossOut = _swapExactInput(
                tokenIn, address(i_WTAO), amountIn, _minGrossForNetProxy(minAmountOut), poolFee, address(this)
            );
            amountOut = _deliverProxyErc20Out(address(i_WTAO), grossOut);
        } else if (tokenIn == address(i_WTAO)) {
            require(msg.value == 0, TaoAlphaSwap__InvalidCall());
            IERC20(address(i_WTAO)).safeTransferFrom(msg.sender, address(this), amountIn);
            uint256 grossOut = _swapExactInput(
                address(i_WTAO), tokenOut, amountIn, _minGrossForNetProxy(minAmountOut), poolFee, address(this)
            );
            amountOut = _deliverProxyErc20Out(tokenOut, grossOut);
        } else {
            revert TaoAlphaSwap__InvalidCall();
        }

        // Coldkey only applies to native-out routes; zero it in the event otherwise.
        if (tokenOut != NATIVE_TOKEN) {
            recipientColdkey = bytes32(0);
        }

        emit Erc20SwappedForErc20(msg.sender, tokenIn, tokenOut, recipientColdkey, amountIn, amountOut);
    }

    /// @notice Sets the Uniswap V3 swap router.
    function setRouter(
        address newRouter
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        router = newRouter;
    }

    /// @notice Sets the fee charged on alpha swaps, in basis points (must be < 10_000).
    function setFeeBps(
        uint16 newFeeBps
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(newFeeBps < 10_000, TaoAlphaSwap__InvalidConfig());
        feeBps = newFeeBps;
        emit FeeBpsSet(newFeeBps);
    }

    /// @notice Sets the fee charged on `swapErc20ForErc20` routes, in basis points (must be < 10_000).
    function setProxyFeeBps(
        uint16 newProxyFeeBps
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(newProxyFeeBps < 10_000, TaoAlphaSwap__InvalidConfig());
        proxyFeeBps = newProxyFeeBps;
        emit ProxyFeeBpsSet(newProxyFeeBps);
    }

    /// @notice Sets the delegator hotkey used when staking alpha.
    function setDelegatorHotkey(
        bytes32 _delegatorHotkey
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(_delegatorHotkey != bytes32(0), TaoAlphaSwap__InvalidConfig());
        delegatorHotkey = _delegatorHotkey;
    }

    /// @notice Transfers accumulated fees to `receiver` (FEE_CLAIMER_ROLE only).
    function claimFee(
        address[] calldata tokens,
        uint256[] calldata amounts,
        address receiver
    ) external onlyRole(FEE_CLAIMER_ROLE) {
        require(tokens.length == amounts.length, TaoAlphaSwap__InvalidConfig());
        require(receiver != address(0), TaoAlphaSwap__InvalidCall());

        for (uint256 i = 0; i < tokens.length; ++i) {
            if (tokens[i] == NATIVE_TOKEN) {
                (bool success,) = payable(receiver).call{value: amounts[i]}("");
                require(success, TaoAlphaSwap__TransferFailed());
            } else {
                IERC20(tokens[i]).safeTransfer(receiver, amounts[i]);
            }
        }

        emit FeesClaimed(receiver, tokens, amounts);
    }

    /// @notice Pauses swap entrypoints. Only callable by `PAUSER_ROLE`.
    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    /// @notice Unpauses swap entrypoints.
    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }

    /// @notice Returns this contract's balance for each token in `tokens`.
    /// @dev Pass `NATIVE_TOKEN` to read the native TAO balance.
    function getBalances(
        address[] calldata tokens
    ) external view returns (uint256[] memory balances) {
        balances = new uint256[](tokens.length);
        for (uint256 i = 0; i < tokens.length; ++i) {
            balances[i] = tokens[i] == NATIVE_TOKEN ? address(this).balance : IERC20(tokens[i]).balanceOf(address(this));
        }
    }

    // ============================================================================
    //                         Internal — Proxy routes
    // ============================================================================

    function _swapErc20ForNative(
        address tokenIn,
        uint256 amountIn,
        uint256 minAmountOut,
        bytes32 recipientColdkey,
        uint24 poolFee
    ) private returns (uint256 amountOut) {
        uint256 nativeGross;
        if (tokenIn == address(i_WTAO)) {
            require(recipientColdkey != bytes32(0), TaoAlphaSwap__InvalidRecipient());
            require(msg.value == 0, TaoAlphaSwap__InvalidCall());
            IERC20(address(i_WTAO)).safeTransferFrom(msg.sender, address(this), amountIn);
            i_WTAO.withdraw(amountIn);
            nativeGross = amountIn;
        } else {
            require(msg.value == 0, TaoAlphaSwap__InvalidCall());
            IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);
            uint256 wTaoBefore = i_WTAO.balanceOf(address(this));
            _swapExactInput(tokenIn, address(i_WTAO), amountIn, 0, poolFee, address(this));
            nativeGross = i_WTAO.balanceOf(address(this)) - wTaoBefore;
            require(nativeGross > 0, TaoAlphaSwap__InvalidAmount());
            i_WTAO.withdraw(nativeGross);
        }

        uint256 fee = _proxyFeeAmount(nativeGross);
        amountOut = nativeGross - fee;
        require(amountOut >= minAmountOut, TaoAlphaSwap__SwapAmountTooLow());

        if (recipientColdkey == bytes32(0)) {
            (bool success,) = payable(msg.sender).call{value: amountOut}("");
            require(success, TaoAlphaSwap__TransferFailed());
        } else {
            SubtensorStakingLib.transferTaoToSubstrate(recipientColdkey, amountOut);
        }
    }

    function _deliverProxyErc20Out(
        address tokenOut,
        uint256 grossOut
    ) private returns (uint256 amountOut) {
        uint256 fee = _proxyFeeAmount(grossOut);
        amountOut = grossOut - fee;
        IERC20(tokenOut).safeTransfer(msg.sender, amountOut);
    }

    // ============================================================================
    //                         Internal — Fees
    // ============================================================================

    function _feeAmount(
        uint256 amount
    ) private view returns (uint256) {
        return feeBps == 0 ? 0 : (amount * feeBps) / 10_000;
    }

    function _proxyFeeAmount(
        uint256 amount
    ) private view returns (uint256) {
        return proxyFeeBps == 0 ? 0 : (amount * proxyFeeBps) / 10_000;
    }

    /// @dev Pulls `amountIn` from caller and returns the net amount after fee deduction.
    function _pullTokenInForSwap(
        address tokenIn,
        uint256 amountIn
    ) private returns (uint256 swapAmount) {
        uint256 fee = _feeAmount(amountIn);
        swapAmount = amountIn - fee;
        IERC20(tokenIn).safeTransferFrom(msg.sender, address(this), amountIn);
    }

    function _minGrossForNet(
        uint256 minNet
    ) private view returns (uint256) {
        if (feeBps == 0 || minNet == 0) return minNet;
        return (minNet * 10_000 + (10_000 - feeBps - 1)) / (10_000 - feeBps);
    }

    function _minGrossForNetProxy(
        uint256 minNet
    ) private view returns (uint256) {
        if (proxyFeeBps == 0 || minNet == 0) return minNet;
        return (minNet * 10_000 + (10_000 - proxyFeeBps - 1)) / (10_000 - proxyFeeBps);
    }

    // ============================================================================
    //                         Internal — Swaps
    // ============================================================================

    function _swapExactInput(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 amountOutMinimum,
        uint24 poolFee,
        address recipient
    ) private returns (uint256 amountOut) {
        require(router != address(0), TaoAlphaSwap__SwapRouterNotSet());

        IERC20(tokenIn).forceApprove(router, amountIn);
        amountOut = IV3SwapRouter(router)
            .exactInputSingle(
                IV3SwapRouter.ExactInputSingleParams({
                    tokenIn: tokenIn,
                    tokenOut: tokenOut,
                    fee: poolFee,
                    recipient: recipient,
                    amountIn: amountIn,
                    amountOutMinimum: amountOutMinimum,
                    sqrtPriceLimitX96: 0
                })
            );

        require(amountOut >= amountOutMinimum, TaoAlphaSwap__SwapAmountTooLow());
    }
}
