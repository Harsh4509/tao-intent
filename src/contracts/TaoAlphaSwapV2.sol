// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {AccessControl} from "@openzeppelin/contracts/access/AccessControl.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";
import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";
import {Math} from "@openzeppelin/contracts/utils/math/Math.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {IV3SwapRouter} from "../interfaces/external/IV3SwapRouter.sol";
import {IWETH9} from "../interfaces/external/IWETH9.sol";
import {IStakingPrecompile, ISTAKING_ADDRESS} from "../interfaces/external/IStakingPrecompile.sol";
import {IWstAlpha} from "../interfaces/external/IWstAlpha.sol";
import {IWstAlphaRegistry} from "../interfaces/external/IWstAlphaRegistry.sol";
import {IWstTao} from "../interfaces/external/IWstTao.sol";
import {GammaMintLib} from "../libraries/GammaMintLib.sol";
import {GammaPoolHotkeyLib} from "../libraries/GammaPoolHotkeyLib.sol";
import {SubtensorStakingLib} from "../libraries/SubtensorStakingLib.sol";

/**
 * @title TaoAlphaSwapV2
 * @notice One-call Subtensor swaps among ERC-20, native TAO, alpha, wstTao, wstAlpha, and gamma.
 * @dev One `feeBps` per swap. Most kinds take it from the final asset; alpha-out and gamma kinds
 *      take it from the claimable asset before the mint or stake leg.
 * @dev Alpha-out kinds take the fee from the claimable asset before the alpha leg: native before
 *      `addStake`, wst shares before in-kind `redeem`.
 * @dev Gamma kinds take TAO wei or wst wei as a native fee, except `AlphaForGamma`, which parks the
 *      fee as alpha on `i_feeHotkey`. `minAmountOut` is gamma base units; `depositHotkey` is required.
 * @dev wst fees are taken in whole vault units, so delivered shares stay redeemable.
 * @dev wTAO -> native is a plain unwrap and takes no fee.
 * @dev Uniswap is implemented here; this contract does not call `TaoAlphaSwap`.
 * @dev Solvers must not call this contract.
 * @dev Fee-on-transfer tokens are not supported.
 * @dev Slippage on hops before the final asset is not enforced, except the vault mins passed in.
 */
contract TaoAlphaSwapV2 is AccessControl, Pausable, ReentrancyGuard {
    using SafeERC20 for IERC20;

    // ============================================================================
    //                         Types
    // ============================================================================

    enum SwapKind {
        Erc20ForErc20,
        AlphaForErc20,
        Erc20ForAlpha,
        Erc20ForWstTao,
        WstTaoForErc20,
        Erc20ForWstAlpha,
        WstAlphaForErc20,
        AlphaForWstAlpha,
        WstAlphaForAlpha,
        WstTaoForWstAlpha,
        WstAlphaForWstTao,
        WstAlphaForWstAlpha,
        AlphaForWstTao,
        WstTaoForAlpha,
        AlphaForWstAlphaOther,
        WstAlphaForAlphaOther,
        Erc20ForGamma,
        WstTaoForGamma,
        WstAlphaForGamma,
        AlphaForGamma
    }

    /// @notice Inputs for `swap` / `swapFor`. Fields a kind does not use are zero.
    /// @dev `delegatorHotkey` is the caller's stake hotkey for `AlphaForErc20`, `AlphaForWstTao`,
    ///      `AlphaForWstAlphaOther`, and `AlphaForGamma`. `Erc20ForAlpha`, `WstTaoForAlpha`, and
    ///      `WstAlphaForAlphaOther` stake to the admin `delegatorHotkey`.
    struct SwapInstructions {
        SwapKind kind;
        address tokenIn;
        address tokenOut;
        uint256 amountIn;
        uint256 minAmountOut;
        uint32 netuid;
        address vault;
        bytes32 recipientColdkey;
        uint24 poolFee;
        uint32 deadline;
        uint16 maxFeeBps;
        uint256 minUnitsOut;
        uint256 minAlphaOut;
        uint256 minTaoOut;
        uint256 minStakeToUnstake;
        bytes32 delegatorHotkey;
        uint32 netuidOut;
        address vaultOut;
        /// @notice Deposit hotkey for a gamma output. Zero on every other kind.
        bytes32 depositHotkey;
    }

    // ============================================================================
    //                         State
    // ============================================================================

    /// @notice Sentinel address representing native TAO.
    address public constant NATIVE_TOKEN = 0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE;

    /// @dev ERC-20 wei per vault unit.
    uint256 private constant UNIT_SCALE = 1e9;

    bytes32 public constant FEE_CLAIMER_ROLE = keccak256("FEE_CLAIMER_ROLE");

    /// @notice Pause only. Unpause stays with `DEFAULT_ADMIN_ROLE`.
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");

    /// @dev EIP-712 nested `SwapInstructions` so wallets can render every field.
    ///      (`bytes.concat` of a shared string is not a compile-time constant, so both preimages are literals.)
    bytes32 public constant SWAP_INSTRUCTIONS_TYPEHASH = keccak256(
        "SwapInstructions(uint8 kind,address tokenIn,address tokenOut,uint256 amountIn,uint256 minAmountOut,uint32 netuid,address vault,bytes32 recipientColdkey,uint24 poolFee,uint32 deadline,uint16 maxFeeBps,uint256 minUnitsOut,uint256 minAlphaOut,uint256 minTaoOut,uint256 minStakeToUnstake,bytes32 delegatorHotkey,uint32 netuidOut,address vaultOut,bytes32 depositHotkey)"
    );
    /// @dev EIP-712: `SwapFor(...,SwapInstructions instructions)` with nested type appended.
    bytes32 public constant SWAP_FOR_TYPEHASH = keccak256(
        "SwapFor(address user,uint256 nonce,SwapInstructions instructions)SwapInstructions(uint8 kind,address tokenIn,address tokenOut,uint256 amountIn,uint256 minAmountOut,uint32 netuid,address vault,bytes32 recipientColdkey,uint24 poolFee,uint32 deadline,uint16 maxFeeBps,uint256 minUnitsOut,uint256 minAlphaOut,uint256 minTaoOut,uint256 minStakeToUnstake,bytes32 delegatorHotkey,uint32 netuidOut,address vaultOut,bytes32 depositHotkey)"
    );
    bytes32 private constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");

    /// @notice Max `deadline - block.timestamp` accepted by `swapFor` (same window as settler fill deadlines).
    uint256 public constant MAX_SWAP_FOR_DEADLINE_DURATION = 1 days;

    IWETH9 public immutable i_WTAO;
    IWstTao public immutable i_wstTao;
    IWstAlphaRegistry public immutable i_registry;
    /// @notice Hotkey whose deposit holds transient minted gamma before `transferGamma`.
    /// @dev `keccak256(abi.encode(address(this), "gamma-pool"))`, associated at deploy via Neuron `0x804`.
    bytes32 public immutable i_poolHotkey; // solhint-disable-line immutable-vars-naming, -- matches existing i_* immutable style
    /// @notice Hotkey that holds `AlphaForGamma` fees until `claimAlphaFees` unstakes them.
    /// @dev `keccak256(abi.encode(address(this), "alpha-fee"))`, associated at deploy via Neuron `0x804`.
    bytes32 public immutable i_feeHotkey; // solhint-disable-line immutable-vars-naming, -- matches existing i_* immutable style

    address public router;
    uint16 public feeBps;
    bytes32 public delegatorHotkey;

    /// @notice Next nonce `swapFor` accepts for `user`. `swap` does not move it.
    mapping(address user => uint256 nonce) public userNonce;

    /// @dev Set for the duration of a `swapFor` pull/pay. Zero means the caller pays.
    address private _swapForUser;

    /// @dev Vault allowed to send native during the in-flight call (dust refund or redeem proceeds).
    address private _nativeFrom;

    // ============================================================================
    //                         Events
    // ============================================================================

    /// @notice One per `swap` / `swapFor`. Fields the kind does not use are zero.
    /// @dev `user` is `msg.sender` on `swap` and the EIP-712 signer on `swapFor`.
    /// @dev `tokenIn` / `tokenOut` is the vault on wst legs and zero on alpha and gamma legs.
    /// @dev `netuid` is the subnet of the indexed `vault` when that vault is wstAlpha.
    ///      `otherNetuid` is the other subnet on a two-subnet route.
    /// @dev `recipient` is the coldkey paid on alpha-out, gamma-out, and native-out to Substrate;
    ///      zero means `user` on EVM.
    /// @dev `fee` is in the final asset, except kinds that fee the claimable asset first:
    ///      native wei on `Erc20ForAlpha`, `WstTaoForAlpha`, `WstAlphaForAlphaOther`, `Erc20ForGamma`,
    ///      and `WstTaoForGamma`; alpha rao parked on `i_feeHotkey` for `AlphaForGamma`; wst wei on
    ///      `WstAlphaForAlpha` and `WstAlphaForGamma`.
    event Swapped(
        address indexed user,
        SwapKind indexed kind,
        address indexed vault,
        address tokenIn,
        address tokenOut,
        uint32 netuid,
        bytes32 recipient,
        uint256 amountIn,
        uint256 amountOut,
        uint256 fee,
        uint32 otherNetuid
    );

    event FeeBpsSet(uint16 newFeeBps);

    event FeesClaimed(address indexed receiver, address[] tokens, uint256[] amounts);

    /// @notice Alpha unstaked from `i_feeHotkey` by `claimAlphaFees`. `taoOut` stays on this contract.
    /// @param netuid Subnet whose fee position was exited.
    /// @param alpha Alpha rao unstaked.
    /// @param taoOut Native wei credited by that unstake.
    event AlphaFeesUnstaked(uint256 indexed netuid, uint256 indexed alpha, uint256 indexed taoOut);

    /// @notice `invalidateNonce` advances `user`'s next accepted `swapFor` nonce to `newNonce`.
    event NonceInvalidated(address indexed user, uint256 newNonce);

    // ============================================================================
    //                         Errors
    // ============================================================================

    error TaoAlphaSwapV2__DeadlineTooFar();
    error TaoAlphaSwapV2__FeeExceedsMax();
    error TaoAlphaSwapV2__InvalidAmount();
    error TaoAlphaSwapV2__InvalidCall();
    error TaoAlphaSwapV2__InvalidConfig();
    error TaoAlphaSwapV2__InvalidRecipient();
    error TaoAlphaSwapV2__InvalidSignature();
    error TaoAlphaSwapV2__InvalidVault();
    error TaoAlphaSwapV2__NetuidMismatch();
    error TaoAlphaSwapV2__SwapAmountTooLow();
    error TaoAlphaSwapV2__SwapRouterNotSet();
    error TaoAlphaSwapV2__TimestampPassed();
    error TaoAlphaSwapV2__TransferFailed();
    error TaoAlphaSwapV2__VaultInRecovery();

    // ============================================================================
    //                         Constructor
    // ============================================================================

    constructor(
        address wtao,
        address wstTao,
        address registry,
        address defaultAdmin,
        bytes32 delegatorHotkey_
    ) {
        require(wtao != address(0), TaoAlphaSwapV2__InvalidConfig());
        require(wstTao != address(0), TaoAlphaSwapV2__InvalidConfig());
        require(registry != address(0), TaoAlphaSwapV2__InvalidConfig());
        require(defaultAdmin != address(0), TaoAlphaSwapV2__InvalidConfig());
        require(delegatorHotkey_ != bytes32(0), TaoAlphaSwapV2__InvalidConfig());
        i_WTAO = IWETH9(wtao);
        i_wstTao = IWstTao(wstTao);
        i_registry = IWstAlphaRegistry(registry);
        delegatorHotkey = delegatorHotkey_;
        i_poolHotkey = GammaPoolHotkeyLib.deriveAndAssociate(address(this));
        i_feeHotkey = GammaPoolHotkeyLib.deriveAndAssociate(address(this), "alpha-fee");
        _grantRole(DEFAULT_ADMIN_ROLE, defaultAdmin);
        _grantRole(PAUSER_ROLE, defaultAdmin);
    }

    // ============================================================================
    //                         Receive
    // ============================================================================

    /// @notice Accept native from wTAO unwrap, from this contract, or from the vault of the in-flight call.
    receive() external payable {
        require(
            msg.sender == address(i_WTAO) || msg.sender == address(this) || msg.sender == _nativeFrom,
            TaoAlphaSwapV2__InvalidCall()
        );
    }

    // ============================================================================
    //                         External
    // ============================================================================

    /// @notice Run one route. `minAmountOut` is what the caller receives in the final asset.
    /// @dev For alpha-out kinds the fee is taken before the alpha leg, so `minAmountOut` is the full alpha delivered.
    function swap(
        SwapInstructions calldata instructions
    ) external payable nonReentrant whenNotPaused returns (uint256 amountOut) {
        amountOut = _swap(instructions);
    }

    /// @notice Relayer-submitted swap that pulls and pays `user` from an EIP-712 signature.
    /// @dev Relayer submits `permit` first; this contract never calls `permit`. Rejects native in and `AlphaFor*`.
    function swapFor(
        address user,
        SwapInstructions calldata instructions,
        bytes calldata signature
    ) external payable nonReentrant whenNotPaused returns (uint256 amountOut) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        require(instructions.tokenIn != NATIVE_TOKEN, TaoAlphaSwapV2__InvalidCall());
        require(!_isAlphaIn(instructions.kind), TaoAlphaSwapV2__InvalidCall());
        require(
            uint256(instructions.deadline) <= block.timestamp + MAX_SWAP_FOR_DEADLINE_DURATION,
            TaoAlphaSwapV2__DeadlineTooFar()
        );

        uint256 nonce = userNonce[user];
        _verifySwapForSignature(user, nonce, instructions, signature);
        userNonce[user] = nonce + 1;

        _swapForUser = user;
        amountOut = _swap(instructions);
        _swapForUser = address(0);
    }

    /// @notice Bumps `userNonce[msg.sender]` so any outstanding `swapFor` signature for the prior nonce fails.
    function invalidateNonce() external {
        emit NonceInvalidated(msg.sender, ++userNonce[msg.sender]);
    }

    /// @dev Shared validation + route + event. Pull/pay use `_payer()`.
    function _swap(
        SwapInstructions calldata instructions
    ) private returns (uint256 amountOut) {
        require(instructions.amountIn != 0, TaoAlphaSwapV2__InvalidAmount());
        require(block.timestamp <= instructions.deadline, TaoAlphaSwapV2__TimestampPassed());
        require(feeBps <= instructions.maxFeeBps, TaoAlphaSwapV2__FeeExceedsMax());

        SwapKind kind = instructions.kind;
        if (kind <= SwapKind.WstAlphaForAlpha) {
            require(instructions.vaultOut == address(0) && instructions.netuidOut == 0, TaoAlphaSwapV2__InvalidCall());
        }
        if (kind < SwapKind.Erc20ForGamma) {
            require(instructions.depositHotkey == bytes32(0), TaoAlphaSwapV2__InvalidCall());
        }
        uint256 fee;
        (amountOut, fee) = _route(uint8(kind), instructions);

        _emitSwapped(instructions, amountOut, fee);
    }

    /// @dev `swap` pulls from the caller. `swapFor` pulls from `user`.
    function _payer() private view returns (address) {
        return _swapForUser == address(0) ? msg.sender : _swapForUser;
    }

    function _verifySwapForSignature(
        address user,
        uint256 nonce,
        SwapInstructions calldata s,
        bytes calldata signature
    ) private view {
        bytes32 structHash = keccak256(abi.encode(SWAP_FOR_TYPEHASH, user, nonce, hashInstructions(s)));
        bytes32 digest = MessageHashUtils.toTypedDataHash(domainSeparator(), structHash);
        require(ECDSA.recover(digest, signature) == user, TaoAlphaSwapV2__InvalidSignature());
    }

    function _isAlphaIn(
        SwapKind k
    ) private pure returns (bool) {
        return k == SwapKind.AlphaForErc20 || k == SwapKind.AlphaForWstAlpha || k == SwapKind.AlphaForWstTao
            || k == SwapKind.AlphaForWstAlphaOther || k == SwapKind.AlphaForGamma;
    }

    /// @dev `kind` is a raw value so an enum member with no arm reverts instead of emitting `Swapped`.
    function _route(
        uint8 kind,
        SwapInstructions calldata instructions
    ) internal returns (uint256 amountOut, uint256 fee) {
        if (kind == uint8(SwapKind.Erc20ForErc20)) {
            (amountOut, fee) = _erc20ForErc20(instructions);
        } else if (kind == uint8(SwapKind.AlphaForErc20)) {
            (amountOut, fee) = _alphaForErc20(instructions);
        } else if (kind == uint8(SwapKind.Erc20ForAlpha)) {
            (amountOut, fee) = _erc20ForAlpha(instructions);
        } else if (kind == uint8(SwapKind.Erc20ForWstTao)) {
            (amountOut, fee) = _erc20ForWstTao(instructions);
        } else if (kind == uint8(SwapKind.WstTaoForErc20)) {
            (amountOut, fee) = _wstTaoForErc20(instructions);
        } else if (kind == uint8(SwapKind.Erc20ForWstAlpha)) {
            (amountOut, fee) = _erc20ForWstAlpha(instructions);
        } else if (kind == uint8(SwapKind.WstAlphaForErc20)) {
            (amountOut, fee) = _wstAlphaForErc20(instructions);
        } else if (kind == uint8(SwapKind.AlphaForWstAlpha)) {
            (amountOut, fee) = _alphaForWstAlpha(instructions);
        } else if (kind == uint8(SwapKind.WstAlphaForAlpha)) {
            (amountOut, fee) = _wstAlphaForAlpha(instructions);
        } else if (kind == uint8(SwapKind.WstTaoForWstAlpha)) {
            (amountOut, fee) = _wstTaoForWstAlpha(instructions);
        } else if (kind == uint8(SwapKind.WstAlphaForWstTao)) {
            (amountOut, fee) = _wstAlphaForWstTao(instructions);
        } else if (kind == uint8(SwapKind.WstAlphaForWstAlpha)) {
            (amountOut, fee) = _wstAlphaForWstAlpha(instructions);
        } else if (kind == uint8(SwapKind.AlphaForWstTao)) {
            (amountOut, fee) = _alphaForWstTao(instructions);
        } else if (kind == uint8(SwapKind.WstTaoForAlpha)) {
            (amountOut, fee) = _wstTaoForAlpha(instructions);
        } else if (kind == uint8(SwapKind.AlphaForWstAlphaOther)) {
            (amountOut, fee) = _alphaForWstAlphaOther(instructions);
        } else if (kind == uint8(SwapKind.WstAlphaForAlphaOther)) {
            (amountOut, fee) = _wstAlphaForAlphaOther(instructions);
        } else if (kind == uint8(SwapKind.Erc20ForGamma)) {
            (amountOut, fee) = _erc20ForGamma(instructions);
        } else if (kind == uint8(SwapKind.WstTaoForGamma)) {
            (amountOut, fee) = _wstTaoForGamma(instructions);
        } else if (kind == uint8(SwapKind.WstAlphaForGamma)) {
            (amountOut, fee) = _wstAlphaForGamma(instructions);
        } else if (kind == uint8(SwapKind.AlphaForGamma)) {
            (amountOut, fee) = _alphaForGamma(instructions);
        } else {
            revert TaoAlphaSwapV2__InvalidCall();
        }
    }

    /// @notice Sets the Uniswap V3 swap router.
    function setRouter(
        address newRouter
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        router = newRouter;
    }

    /// @notice Sets the fee charged on the final asset, in basis points (must be < 10_000).
    function setFeeBps(
        uint16 newFeeBps
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(newFeeBps < 10_000, TaoAlphaSwapV2__InvalidConfig());
        feeBps = newFeeBps;
        emit FeeBpsSet(newFeeBps);
    }

    /// @notice Sets the hotkey used when staking alpha on `Erc20ForAlpha`, `WstTaoForAlpha`, and `WstAlphaForAlphaOther`.
    function setDelegatorHotkey(
        bytes32 delegatorHotkey_
    ) external onlyRole(DEFAULT_ADMIN_ROLE) {
        require(delegatorHotkey_ != bytes32(0), TaoAlphaSwapV2__InvalidConfig());
        delegatorHotkey = delegatorHotkey_;
    }

    /// @notice Transfers accumulated balances to `receiver` (`FEE_CLAIMER_ROLE` only).
    function claimFee(
        address[] calldata tokens,
        uint256[] calldata amounts,
        address receiver
    ) external onlyRole(FEE_CLAIMER_ROLE) {
        require(tokens.length == amounts.length, TaoAlphaSwapV2__InvalidConfig());
        require(receiver != address(0), TaoAlphaSwapV2__InvalidCall());

        for (uint256 i = 0; i < tokens.length; ++i) {
            if (tokens[i] == NATIVE_TOKEN) {
                (bool success,) = payable(receiver).call{value: amounts[i]}("");
                require(success, TaoAlphaSwapV2__TransferFailed());
            } else {
                IERC20(tokens[i]).safeTransfer(receiver, amounts[i]);
            }
        }

        emit FeesClaimed(receiver, tokens, amounts);
    }

    /// @notice Unstakes the full `AlphaForGamma` fee on `i_feeHotkey` for each netuid (`FEE_CLAIMER_ROLE`).
    /// @dev A full exit skips the Subtensor minimum, so a pile under that floor still pays TAO. Native
    ///      proceeds stay here for `claimFee`. An empty balance is skipped. Each unstake must return at
    ///      least `minTaoOut[i]` wei, and that floor must be non-zero. Reverts when none had stake.
    /// @param netuids Subnets whose fee stake to exit.
    /// @param minTaoOut Minimum native wei each unstake must produce. Same length as `netuids`.
    function claimAlphaFees(
        uint256[] calldata netuids,
        uint256[] calldata minTaoOut
    ) external onlyRole(FEE_CLAIMER_ROLE) nonReentrant {
        require(netuids.length == minTaoOut.length, TaoAlphaSwapV2__InvalidConfig());
        bytes32 coldkey = SubtensorStakingLib.mappedColdkey(address(this));
        uint256 unstaked;
        for (uint256 i; i < netuids.length; ++i) {
            uint256 alpha = SubtensorStakingLib.getStake(i_feeHotkey, coldkey, netuids[i]);
            if (alpha == 0) continue;
            require(minTaoOut[i] != 0, TaoAlphaSwapV2__InvalidAmount());
            uint256 nativeBefore = address(this).balance;
            SubtensorStakingLib.callPrecompile(
                ISTAKING_ADDRESS,
                abi.encodeWithSelector(IStakingPrecompile.removeStake.selector, i_feeHotkey, alpha, netuids[i]),
                0
            );
            uint256 taoOut = address(this).balance - nativeBefore;
            if (taoOut < minTaoOut[i]) {
                revert SubtensorStakingLib.SubtensorStakingLib__LowerThanExpectedTaoAfterUnstake();
            }
            emit AlphaFeesUnstaked(netuids[i], alpha, taoOut);
            unchecked {
                ++unstaked;
            }
        }
        require(unstaked != 0, TaoAlphaSwapV2__InvalidAmount());
    }

    /// @notice Drain a gamma deposit this swap owns into `toColdkey`'s free balance (frees a deposit slot).
    /// @param hotkey Deposit hotkey to drain.
    /// @param netuid Subnet of the deposit.
    /// @param toColdkey Coldkey receiving the free balance.
    function sweepGammaDeposit(
        bytes32 hotkey,
        uint16 netuid,
        bytes32 toColdkey
    ) external onlyRole(DEFAULT_ADMIN_ROLE) nonReentrant {
        GammaMintLib.sweepDeposit(hotkey, netuid, toColdkey);
    }

    /// @notice Pauses `swap` and `swapFor`. Only callable by `PAUSER_ROLE`.
    function pause() external onlyRole(PAUSER_ROLE) {
        _pause();
    }

    /// @notice Unpauses `swap` and `swapFor`.
    function unpause() external onlyRole(DEFAULT_ADMIN_ROLE) {
        _unpause();
    }

    /// @notice EIP-712 domain separator for `swapFor` signatures.
    function domainSeparator() public view returns (bytes32) {
        return keccak256(
            abi.encode(
                EIP712_DOMAIN_TYPEHASH, keccak256("TaoAlphaSwapV2"), keccak256("1"), block.chainid, address(this)
            )
        );
    }

    /// @notice EIP-712 `hashStruct` for `SwapInstructions` (nested under `SwapFor`).
    /// @dev Split `abi.encode` + `bytes.concat` so legacy coverage codegen stays under the stack limit;
    ///      the digest matches a single `keccak256(abi.encode(TYPEHASH, …fields))`.
    function hashInstructions(
        SwapInstructions calldata s
    ) public pure returns (bytes32) {
        return keccak256(
            bytes.concat(
                abi.encode(
                    SWAP_INSTRUCTIONS_TYPEHASH,
                    uint8(s.kind),
                    s.tokenIn,
                    s.tokenOut,
                    s.amountIn,
                    s.minAmountOut,
                    s.netuid,
                    s.vault,
                    s.recipientColdkey
                ),
                abi.encode(
                    s.poolFee,
                    s.deadline,
                    s.maxFeeBps,
                    s.minUnitsOut,
                    s.minAlphaOut,
                    s.minTaoOut,
                    s.minStakeToUnstake,
                    s.delegatorHotkey,
                    s.netuidOut,
                    s.vaultOut,
                    s.depositHotkey
                )
            )
        );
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
    //                         Private — routes
    // ============================================================================

    function _erc20ForErc20(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(s.tokenIn != address(0) && s.tokenOut != address(0), TaoAlphaSwapV2__InvalidCall());
        require(s.tokenIn != s.tokenOut, TaoAlphaSwapV2__InvalidCall());
        if (s.tokenOut == NATIVE_TOKEN) {
            (amountOut, fee) = _erc20ForNative(s);
        } else if (s.tokenIn == NATIVE_TOKEN) {
            require(msg.value == s.amountIn, TaoAlphaSwapV2__InvalidAmount());
            require(s.tokenOut != address(i_WTAO), TaoAlphaSwapV2__InvalidCall());
            i_WTAO.deposit{value: s.amountIn}();
            uint256 gross = _swapExactInput(
                address(i_WTAO), s.tokenOut, s.amountIn, _minGrossForNet(s.minAmountOut), s.poolFee, address(this)
            );
            (amountOut, fee) = _deliverErc20(s.tokenOut, gross, s.minAmountOut);
        } else if (s.tokenOut == address(i_WTAO)) {
            require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
            IERC20(s.tokenIn).safeTransferFrom(_payer(), address(this), s.amountIn);
            uint256 gross = _swapExactInput(
                s.tokenIn, address(i_WTAO), s.amountIn, _minGrossForNet(s.minAmountOut), s.poolFee, address(this)
            );
            (amountOut, fee) = _deliverErc20(address(i_WTAO), gross, s.minAmountOut);
        } else if (s.tokenIn == address(i_WTAO)) {
            require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
            IERC20(address(i_WTAO)).safeTransferFrom(_payer(), address(this), s.amountIn);
            uint256 gross = _swapExactInput(
                address(i_WTAO), s.tokenOut, s.amountIn, _minGrossForNet(s.minAmountOut), s.poolFee, address(this)
            );
            (amountOut, fee) = _deliverErc20(s.tokenOut, gross, s.minAmountOut);
        } else {
            revert TaoAlphaSwapV2__InvalidCall();
        }
    }

    function _erc20ForNative(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        if (s.tokenIn != address(i_WTAO)) {
            return _deliverNative(
                _pullAndUnwrapToNative(s.tokenIn, s.amountIn, s.poolFee), s.minAmountOut, s.recipientColdkey
            );
        }
        // Plain unwrap to Substrate: no fee.
        require(s.recipientColdkey != bytes32(0), TaoAlphaSwapV2__InvalidRecipient());
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        require(s.amountIn >= s.minAmountOut, TaoAlphaSwapV2__SwapAmountTooLow());
        IERC20(address(i_WTAO)).safeTransferFrom(_payer(), address(this), s.amountIn);
        i_WTAO.withdraw(s.amountIn);
        SubtensorStakingLib.transferTaoToSubstrate(s.recipientColdkey, s.amountIn);
        amountOut = s.amountIn;
    }

    function _alphaForErc20(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        require(s.delegatorHotkey != bytes32(0), TaoAlphaSwapV2__InvalidCall());
        require(s.tokenOut != address(0), TaoAlphaSwapV2__InvalidCall());
        require(s.minTaoOut != 0, TaoAlphaSwapV2__InvalidAmount());

        uint256 produced = SubtensorStakingLib.unstakeAndMeasureProceeds(
            address(this), _payer(), s.delegatorHotkey, s.netuid, s.amountIn, s.minTaoOut
        );

        if (s.tokenOut == NATIVE_TOKEN) {
            (amountOut, fee) = _deliverNative(produced, s.minAmountOut, s.recipientColdkey);
        } else {
            i_WTAO.deposit{value: produced}();
            if (s.tokenOut == address(i_WTAO)) {
                (amountOut, fee) = _deliverErc20(address(i_WTAO), produced, s.minAmountOut);
            } else {
                uint256 gross = _swapExactInput(
                    address(i_WTAO), s.tokenOut, produced, _minGrossForNet(s.minAmountOut), s.poolFee, address(this)
                );
                (amountOut, fee) = _deliverErc20(s.tokenOut, gross, s.minAmountOut);
            }
        }
    }

    function _erc20ForAlpha(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        uint256 nativeGross = s.tokenIn == NATIVE_TOKEN
            ? _pullNative(s.amountIn)
            : _pullAndUnwrapToNative(s.tokenIn, s.amountIn, s.poolFee);
        // Fee stays as native (claimable); stake and deliver all alpha from the net.
        uint256 nativeNet;
        (nativeNet, fee) = _takeFee(nativeGross);
        amountOut = SubtensorStakingLib.addStakeOnBehalf(
            address(this),
            delegatorHotkey,
            s.netuid,
            _recipientColdkey(s),
            nativeNet,
            Math.max(s.minAlphaOut, s.minAmountOut)
        );
    }

    function _erc20ForWstTao(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        _requireWstTao(s.vault);
        uint256 nativeIn = s.tokenIn == NATIVE_TOKEN
            ? _pullNative(s.amountIn)
            : _pullAndUnwrapToNative(s.tokenIn, s.amountIn, s.poolFee);
        uint256 sharesBefore = IERC20(s.vault).balanceOf(address(this));
        _nativeFrom = s.vault;
        i_wstTao.deposit{value: nativeIn}(address(this), s.minUnitsOut);
        _nativeFrom = address(0);
        (amountOut, fee) = _deliverWst(s.vault, IERC20(s.vault).balanceOf(address(this)) - sharesBefore, s.minAmountOut);
    }

    function _wstTaoForErc20(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        _requireWstTao(s.vault);
        uint256 units = _pullWst(s.vault, s.amountIn);
        uint256 nativeBefore = address(this).balance;
        _nativeFrom = s.vault;
        i_wstTao.redeem(units, address(this), s.minStakeToUnstake, s.minTaoOut);
        _nativeFrom = address(0);
        (amountOut, fee) = _taoToErc20(address(this).balance - nativeBefore, s);
    }

    function _erc20ForWstAlpha(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        IWstAlpha vault = _requireWstAlpha(s);
        uint256 nativeIn = s.tokenIn == NATIVE_TOKEN
            ? _pullNative(s.amountIn)
            : _pullAndUnwrapToNative(s.tokenIn, s.amountIn, s.poolFee);
        uint256 sharesBefore = IERC20(s.vault).balanceOf(address(this));
        _nativeFrom = s.vault;
        vault.depositFromTao{value: nativeIn}(address(this), s.minAlphaOut, s.minUnitsOut);
        _nativeFrom = address(0);
        (amountOut, fee) = _deliverWst(s.vault, IERC20(s.vault).balanceOf(address(this)) - sharesBefore, s.minAmountOut);
    }

    function _wstAlphaForErc20(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        IWstAlpha vault = _requireWstAlpha(s);
        uint256 units = _pullWst(s.vault, s.amountIn);
        uint256 nativeBefore = address(this).balance;
        _nativeFrom = s.vault;
        vault.redeemToTao(units, address(this), s.minTaoOut);
        _nativeFrom = address(0);
        (amountOut, fee) = _taoToErc20(address(this).balance - nativeBefore, s);
    }

    function _alphaForWstAlpha(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        IWstAlpha vault = _requireWstAlpha(s);
        _requireSameNetuid(s.netuid, vault);
        bytes32 hotkey = vault.hotkey();
        uint256 netuid = s.netuid;

        SubtensorStakingLib.callPrecompile(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStakeFrom.selector,
                _payer(),
                address(this),
                hotkey,
                netuid,
                netuid,
                s.amountIn
            ),
            0
        );
        SubtensorStakingLib.callPrecompile(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.approve.selector, s.vault, netuid, s.amountIn),
            0
        );

        uint256 sharesBefore = IERC20(s.vault).balanceOf(address(this));
        vault.deposit(s.amountIn, address(this), s.minUnitsOut);
        (amountOut, fee) = _deliverWst(s.vault, IERC20(s.vault).balanceOf(address(this)) - sharesBefore, s.minAmountOut);
    }

    function _wstAlphaForAlpha(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        IWstAlpha vault = _requireWstAlpha(s);
        _requireSameNetuid(s.netuid, vault);
        // Fee stays as whole wst units (claimable); redeem and deliver all alpha from the net units.
        uint256 units;
        (units, fee) = _takeFee(_pullWst(s.vault, s.amountIn));
        fee *= UNIT_SCALE;

        bytes32 selfColdkey = SubtensorStakingLib.mappedColdkey(address(this));
        bytes32 hotkey = vault.hotkey();
        uint256 netuid = s.netuid;
        uint256 alphaBefore = SubtensorStakingLib.getStake(hotkey, selfColdkey, netuid);
        vault.redeem(units, selfColdkey, s.minAlphaOut);
        amountOut = SubtensorStakingLib.getStake(hotkey, selfColdkey, netuid) - alphaBefore;
        require(amountOut >= s.minAlphaOut && amountOut >= s.minAmountOut, TaoAlphaSwapV2__SwapAmountTooLow());

        SubtensorStakingLib.callPrecompile(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStake.selector, _recipientColdkey(s), hotkey, netuid, netuid, amountOut
            ),
            0
        );
    }

    function _wstTaoForWstAlpha(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        require(s.netuid == 0, TaoAlphaSwapV2__InvalidCall());
        _requireWstTao(s.vault);
        IWstAlpha dest = _requireWstAlphaOut(s);
        uint256 units = _pullWst(s.vault, s.amountIn);
        uint256 nativeBefore = address(this).balance;
        _nativeFrom = s.vault;
        i_wstTao.redeem(units, address(this), s.minStakeToUnstake, s.minTaoOut);
        _nativeFrom = address(0);
        uint256 nativeIn = address(this).balance - nativeBefore;
        uint256 sharesBefore = IERC20(s.vaultOut).balanceOf(address(this));
        _nativeFrom = s.vaultOut;
        dest.depositFromTao{value: nativeIn}(address(this), s.minAlphaOut, s.minUnitsOut);
        _nativeFrom = address(0);
        (amountOut, fee) =
            _deliverWst(s.vaultOut, IERC20(s.vaultOut).balanceOf(address(this)) - sharesBefore, s.minAmountOut);
    }

    function _wstAlphaForWstTao(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        IWstAlpha src = _requireWstAlpha(s);
        require(s.vaultOut == address(i_wstTao) && s.netuidOut == 0, TaoAlphaSwapV2__InvalidVault());
        uint256 units = _pullWst(s.vault, s.amountIn);
        uint256 nativeBefore = address(this).balance;
        _nativeFrom = s.vault;
        src.redeemToTao(units, address(this), s.minTaoOut);
        _nativeFrom = address(0);
        uint256 nativeIn = address(this).balance - nativeBefore;
        uint256 sharesBefore = IERC20(address(i_wstTao)).balanceOf(address(this));
        _nativeFrom = address(i_wstTao);
        i_wstTao.deposit{value: nativeIn}(address(this), s.minUnitsOut);
        _nativeFrom = address(0);
        (amountOut, fee) = _deliverWst(
            address(i_wstTao), IERC20(address(i_wstTao)).balanceOf(address(this)) - sharesBefore, s.minAmountOut
        );
    }

    function _wstAlphaForWstAlpha(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        require(s.netuidOut != s.netuid, TaoAlphaSwapV2__NetuidMismatch());
        IWstAlpha src = _requireWstAlpha(s);
        IWstAlpha dest = _requireWstAlphaOut(s);
        uint256 units = _pullWst(s.vault, s.amountIn);
        uint256 nativeBefore = address(this).balance;
        _nativeFrom = s.vault;
        src.redeemToTao(units, address(this), s.minTaoOut);
        _nativeFrom = address(0);
        uint256 nativeIn = address(this).balance - nativeBefore;
        uint256 sharesBefore = IERC20(s.vaultOut).balanceOf(address(this));
        _nativeFrom = s.vaultOut;
        dest.depositFromTao{value: nativeIn}(address(this), s.minAlphaOut, s.minUnitsOut);
        _nativeFrom = address(0);
        (amountOut, fee) =
            _deliverWst(s.vaultOut, IERC20(s.vaultOut).balanceOf(address(this)) - sharesBefore, s.minAmountOut);
    }

    function _alphaForWstTao(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        _requireNoOut(s);
        _requireWstTao(s.vault);
        require(s.delegatorHotkey != bytes32(0), TaoAlphaSwapV2__InvalidCall());
        require(s.minTaoOut != 0, TaoAlphaSwapV2__InvalidAmount());
        uint256 produced = SubtensorStakingLib.unstakeAndMeasureProceeds(
            address(this), _payer(), s.delegatorHotkey, s.netuid, s.amountIn, s.minTaoOut
        );
        uint256 sharesBefore = IERC20(s.vault).balanceOf(address(this));
        _nativeFrom = s.vault;
        i_wstTao.deposit{value: produced}(address(this), s.minUnitsOut);
        _nativeFrom = address(0);
        (amountOut, fee) = _deliverWst(s.vault, IERC20(s.vault).balanceOf(address(this)) - sharesBefore, s.minAmountOut);
    }

    function _wstTaoForAlpha(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        _requireNoOut(s);
        _requireWstTao(s.vault);
        require(s.netuid != 0, TaoAlphaSwapV2__InvalidCall());
        uint256 units = _pullWst(s.vault, s.amountIn);
        uint256 nativeBefore = address(this).balance;
        _nativeFrom = s.vault;
        i_wstTao.redeem(units, address(this), s.minStakeToUnstake, s.minTaoOut);
        _nativeFrom = address(0);
        uint256 nativeNet;
        (nativeNet, fee) = _takeFee(address(this).balance - nativeBefore);
        amountOut = SubtensorStakingLib.addStakeOnBehalf(
            address(this),
            delegatorHotkey,
            s.netuid,
            _recipientColdkey(s),
            nativeNet,
            Math.max(s.minAlphaOut, s.minAmountOut)
        );
    }

    function _alphaForWstAlphaOther(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        require(s.vault == address(0), TaoAlphaSwapV2__InvalidCall());
        require(s.delegatorHotkey != bytes32(0), TaoAlphaSwapV2__InvalidCall());
        require(s.minTaoOut != 0, TaoAlphaSwapV2__InvalidAmount());
        require(s.netuidOut != s.netuid, TaoAlphaSwapV2__NetuidMismatch());
        IWstAlpha dest = _requireWstAlphaOut(s);
        uint256 produced = SubtensorStakingLib.unstakeAndMeasureProceeds(
            address(this), _payer(), s.delegatorHotkey, s.netuid, s.amountIn, s.minTaoOut
        );
        uint256 sharesBefore = IERC20(s.vaultOut).balanceOf(address(this));
        _nativeFrom = s.vaultOut;
        dest.depositFromTao{value: produced}(address(this), s.minAlphaOut, s.minUnitsOut);
        _nativeFrom = address(0);
        (amountOut, fee) =
            _deliverWst(s.vaultOut, IERC20(s.vaultOut).balanceOf(address(this)) - sharesBefore, s.minAmountOut);
    }

    function _wstAlphaForAlphaOther(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        require(s.vaultOut == address(0), TaoAlphaSwapV2__InvalidCall());
        require(s.netuidOut != 0, TaoAlphaSwapV2__InvalidCall());
        require(s.netuidOut != s.netuid, TaoAlphaSwapV2__NetuidMismatch());
        IWstAlpha src = _requireWstAlpha(s);
        uint256 units = _pullWst(s.vault, s.amountIn);
        uint256 nativeBefore = address(this).balance;
        _nativeFrom = s.vault;
        src.redeemToTao(units, address(this), s.minTaoOut);
        _nativeFrom = address(0);
        uint256 nativeNet;
        (nativeNet, fee) = _takeFee(address(this).balance - nativeBefore);
        amountOut = SubtensorStakingLib.addStakeOnBehalf(
            address(this),
            delegatorHotkey,
            s.netuidOut,
            _recipientColdkey(s),
            nativeNet,
            Math.max(s.minAlphaOut, s.minAmountOut)
        );
    }

    // ============================================================================
    //                         Private — vault checks
    // ============================================================================

    function _requireWstTao(
        address vault
    ) private view {
        require(vault == address(i_wstTao), TaoAlphaSwapV2__InvalidVault());
    }

    function _requireWstAlpha(
        SwapInstructions calldata s
    ) private view returns (IWstAlpha vault) {
        require(s.netuid != 0, TaoAlphaSwapV2__InvalidVault());
        require(s.vault != address(0) && s.vault == i_registry.vaultFor(s.netuid), TaoAlphaSwapV2__InvalidVault());
        vault = IWstAlpha(s.vault);
        require(!vault.taoRecoveryMode(), TaoAlphaSwapV2__VaultInRecovery());
    }

    function _requireWstAlphaOut(
        SwapInstructions calldata s
    ) private view returns (IWstAlpha dest) {
        require(s.netuidOut != 0, TaoAlphaSwapV2__InvalidVault());
        require(
            s.vaultOut != address(0) && s.vaultOut == i_registry.vaultFor(s.netuidOut), TaoAlphaSwapV2__InvalidVault()
        );
        dest = IWstAlpha(s.vaultOut);
        require(!dest.taoRecoveryMode(), TaoAlphaSwapV2__VaultInRecovery());
    }

    function _requireNoOut(
        SwapInstructions calldata s
    ) private pure {
        require(s.vaultOut == address(0) && s.netuidOut == 0, TaoAlphaSwapV2__InvalidCall());
    }

    function _requireSameNetuid(
        uint32 netuid,
        IWstAlpha vault
    ) private view {
        require(uint256(netuid) == vault.i_netuid(), TaoAlphaSwapV2__NetuidMismatch());
    }

    // ============================================================================
    //                         Private — asset movement
    // ============================================================================

    function _taoToErc20(
        uint256 taoOut,
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        if (s.tokenOut == NATIVE_TOKEN) {
            (amountOut, fee) = _deliverNative(taoOut, s.minAmountOut, s.recipientColdkey);
        } else if (s.tokenOut == address(i_WTAO)) {
            i_WTAO.deposit{value: taoOut}();
            (amountOut, fee) = _deliverErc20(address(i_WTAO), taoOut, s.minAmountOut);
        } else {
            require(s.tokenOut != address(0), TaoAlphaSwapV2__InvalidCall());
            i_WTAO.deposit{value: taoOut}();
            uint256 gross = _swapExactInput(
                address(i_WTAO), s.tokenOut, taoOut, _minGrossForNet(s.minAmountOut), s.poolFee, address(this)
            );
            (amountOut, fee) = _deliverErc20(s.tokenOut, gross, s.minAmountOut);
        }
    }

    function _erc20ForGamma(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        _requireGamma(s);
        uint256 nativeGross = s.tokenIn == NATIVE_TOKEN
            ? _pullNative(s.amountIn)
            : _pullAndUnwrapToNative(s.tokenIn, s.amountIn, s.poolFee);
        uint256 nativeNet;
        (nativeNet, fee) = _takeFee(nativeGross);
        amountOut = _mintGammaWithTao(s, nativeNet);
    }

    function _wstTaoForGamma(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        _requireGamma(s);
        _requireWstTao(s.vault);
        uint256 units = _pullWst(s.vault, s.amountIn);
        uint256 nativeBefore = address(this).balance;
        _nativeFrom = s.vault;
        i_wstTao.redeem(units, address(this), s.minStakeToUnstake, s.minTaoOut);
        _nativeFrom = address(0);
        uint256 nativeGross = address(this).balance - nativeBefore;
        uint256 nativeNet;
        (nativeNet, fee) = _takeFee(nativeGross);
        amountOut = _mintGammaWithTao(s, nativeNet);
    }

    function _wstAlphaForGamma(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        _requireGamma(s);
        IWstAlpha vault = _requireWstAlpha(s);
        _requireSameNetuid(s.netuid, vault);
        uint256 units;
        (units, fee) = _takeFee(_pullWst(s.vault, s.amountIn));
        fee *= UNIT_SCALE;

        bytes32 selfColdkey = SubtensorStakingLib.mappedColdkey(address(this));
        bytes32 stakeHotkey = vault.hotkey();
        uint256 alphaBefore = SubtensorStakingLib.getStake(stakeHotkey, selfColdkey, s.netuid);
        vault.redeem(units, selfColdkey, s.minAlphaOut);
        uint256 alpha = SubtensorStakingLib.getStake(stakeHotkey, selfColdkey, s.netuid) - alphaBefore;
        amountOut = _mintGammaWithStake(s, stakeHotkey, alpha);
    }

    function _alphaForGamma(
        SwapInstructions calldata s
    ) private returns (uint256 amountOut, uint256 fee) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        _requireGamma(s);
        require(s.delegatorHotkey != bytes32(0), TaoAlphaSwapV2__InvalidCall());
        uint256 netAlpha;
        uint256 feeAlpha;
        (netAlpha, feeAlpha) = _takeFee(s.amountIn);
        // The mint burns this contract's stake, so the whole amount moves here first.
        SubtensorStakingLib.callPrecompile(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStakeFrom.selector,
                _payer(),
                address(this),
                s.delegatorHotkey,
                s.netuid,
                s.netuid,
                s.amountIn
            ),
            0
        );
        // Park the fee on the contract's fee hotkey. A partial unstake of this slice reverts below
        // the Subtensor minimum, and unstaking it here would revert the mint with it.
        if (feeAlpha != 0) {
            SubtensorStakingLib.callPrecompile(
                ISTAKING_ADDRESS,
                abi.encodeWithSelector(
                    IStakingPrecompile.moveStake.selector,
                    s.delegatorHotkey,
                    i_feeHotkey,
                    uint256(s.netuid),
                    uint256(s.netuid),
                    feeAlpha
                ),
                0
            );
        }
        fee = feeAlpha;
        amountOut = _mintGammaWithStake(s, s.delegatorHotkey, netAlpha);
    }

    function _requireGamma(
        SwapInstructions calldata s
    ) private pure {
        require(s.vaultOut == address(0) && s.netuidOut == 0, TaoAlphaSwapV2__InvalidCall());
        require(s.netuid != 0 && s.netuid <= type(uint16).max, TaoAlphaSwapV2__InvalidCall());
        require(s.depositHotkey != bytes32(0), TaoAlphaSwapV2__InvalidCall());
        require(s.recipientColdkey != bytes32(0), TaoAlphaSwapV2__InvalidRecipient());
        require(s.minAmountOut != 0 && s.minAmountOut <= type(uint64).max, TaoAlphaSwapV2__InvalidAmount());
    }

    function _mintGammaWithTao(
        SwapInstructions calldata s,
        uint256 taoWei
    ) private returns (uint256) {
        uint256 amountRao = taoWei / 1e9;
        require(amountRao != 0 && amountRao <= type(uint64).max, TaoAlphaSwapV2__InvalidAmount());
        return GammaMintLib.mintTaoAndTransfer(
            i_poolHotkey,
            uint16(s.netuid),
            uint64(amountRao),
            uint64(s.minAmountOut),
            s.depositHotkey,
            s.recipientColdkey
        );
    }

    function _mintGammaWithStake(
        SwapInstructions calldata s,
        bytes32 stakeHotkey,
        uint256 alphaAmount
    ) private returns (uint256) {
        require(alphaAmount != 0 && alphaAmount <= type(uint64).max, TaoAlphaSwapV2__InvalidAmount());
        return GammaMintLib.mintStakeAndTransfer(
            i_poolHotkey,
            uint16(s.netuid),
            stakeHotkey,
            uint64(alphaAmount),
            uint64(s.minAmountOut),
            s.depositHotkey,
            s.recipientColdkey
        );
    }

    function _pullNative(
        uint256 amountIn
    ) private view returns (uint256) {
        require(msg.value == amountIn, TaoAlphaSwapV2__InvalidAmount());
        return amountIn;
    }

    function _pullAndUnwrapToNative(
        address tokenIn,
        uint256 amountIn,
        uint24 poolFee
    ) private returns (uint256 nativeAmount) {
        require(msg.value == 0, TaoAlphaSwapV2__InvalidCall());
        require(tokenIn != address(0), TaoAlphaSwapV2__InvalidCall());
        if (tokenIn == address(i_WTAO)) {
            IERC20(address(i_WTAO)).safeTransferFrom(_payer(), address(this), amountIn);
            i_WTAO.withdraw(amountIn);
            return amountIn;
        }
        IERC20(tokenIn).safeTransferFrom(_payer(), address(this), amountIn);
        uint256 wBefore = i_WTAO.balanceOf(address(this));
        _swapExactInput(tokenIn, address(i_WTAO), amountIn, 0, poolFee, address(this));
        nativeAmount = i_WTAO.balanceOf(address(this)) - wBefore;
        require(nativeAmount > 0, TaoAlphaSwapV2__InvalidAmount());
        i_WTAO.withdraw(nativeAmount);
    }

    function _pullWst(
        address vault,
        uint256 amountIn
    ) private returns (uint256 units) {
        require(amountIn % UNIT_SCALE == 0, TaoAlphaSwapV2__InvalidAmount());
        IERC20(vault).safeTransferFrom(_payer(), address(this), amountIn);
        units = amountIn / UNIT_SCALE;
    }

    function _recipientColdkey(
        SwapInstructions calldata s
    ) private returns (bytes32 coldkey) {
        coldkey = s.recipientColdkey == bytes32(0) ? SubtensorStakingLib.mappedColdkey(_payer()) : s.recipientColdkey;
    }

    function _deliverErc20(
        address token,
        uint256 gross,
        uint256 minNet
    ) private returns (uint256 amountOut, uint256 fee) {
        (amountOut, fee) = _takeFee(gross);
        require(amountOut >= minNet, TaoAlphaSwapV2__SwapAmountTooLow());
        IERC20(token).safeTransfer(_payer(), amountOut);
    }

    function _deliverNative(
        uint256 gross,
        uint256 minNet,
        bytes32 recipientColdkey
    ) private returns (uint256 amountOut, uint256 fee) {
        (amountOut, fee) = _takeFee(gross);
        require(amountOut >= minNet, TaoAlphaSwapV2__SwapAmountTooLow());
        if (recipientColdkey == bytes32(0)) {
            (bool success,) = payable(_payer()).call{value: amountOut}("");
            require(success, TaoAlphaSwapV2__TransferFailed());
        } else {
            SubtensorStakingLib.transferTaoToSubstrate(recipientColdkey, amountOut);
        }
    }

    /// @dev Fee in whole vault units so the delivered balance stays a multiple of `UNIT_SCALE` (see `_pullWst`).
    ///      Sub-unit dust stays on the router but is not counted in `fee`.
    function _deliverWst(
        address vault,
        uint256 shares,
        uint256 minNet
    ) private returns (uint256 amountOut, uint256 fee) {
        (uint256 netUnits, uint256 feeUnits) = _takeFee(shares / UNIT_SCALE);
        amountOut = netUnits * UNIT_SCALE;
        fee = feeUnits * UNIT_SCALE;
        require(amountOut >= minNet, TaoAlphaSwapV2__SwapAmountTooLow());
        IERC20(vault).safeTransfer(_payer(), amountOut);
    }

    function _takeFee(
        uint256 amount
    ) private view returns (uint256 net, uint256 fee) {
        fee = feeBps == 0 ? 0 : (amount * feeBps) / 10_000;
        net = amount - fee;
    }

    // ============================================================================
    //                         Private — events
    // ============================================================================

    /// @dev Every field is an expression so legacy codegen (`profile.coverage`) stays under the stack limit.
    function _emitSwapped(
        SwapInstructions calldata s,
        uint256 amountOut,
        uint256 fee
    ) private {
        emit Swapped(
            _payer(),
            s.kind,
            _eventVault(s),
            _eventTokenIn(s),
            _eventTokenOut(s),
            _eventNetuid(s),
            _eventRecipient(s),
            s.amountIn,
            amountOut,
            fee,
            _eventOtherNetuid(s)
        );
    }

    function _eventVault(
        SwapInstructions calldata s
    ) private pure returns (address) {
        SwapKind k = s.kind;
        if (k == SwapKind.Erc20ForGamma || k == SwapKind.AlphaForGamma) return address(0);
        if (k < SwapKind.Erc20ForWstTao) return address(0);
        if (
            k == SwapKind.WstTaoForWstAlpha || k == SwapKind.WstAlphaForWstTao || k == SwapKind.WstAlphaForWstAlpha
                || k == SwapKind.AlphaForWstAlphaOther
        ) {
            return s.vaultOut;
        }
        return s.vault;
    }

    function _eventTokenIn(
        SwapInstructions calldata s
    ) private pure returns (address) {
        SwapKind k = s.kind;
        if (
            k == SwapKind.WstTaoForErc20 || k == SwapKind.WstAlphaForErc20 || k == SwapKind.WstAlphaForAlpha
                || k == SwapKind.WstTaoForWstAlpha || k == SwapKind.WstAlphaForWstTao
                || k == SwapKind.WstAlphaForWstAlpha || k == SwapKind.WstTaoForAlpha
                || k == SwapKind.WstAlphaForAlphaOther || k == SwapKind.WstTaoForGamma || k == SwapKind.WstAlphaForGamma
        ) {
            return s.vault;
        }
        if (
            k == SwapKind.AlphaForErc20 || k == SwapKind.AlphaForWstAlpha || k == SwapKind.AlphaForWstTao
                || k == SwapKind.AlphaForWstAlphaOther || k == SwapKind.AlphaForGamma
        ) {
            return address(0);
        }
        return s.tokenIn;
    }

    function _eventTokenOut(
        SwapInstructions calldata s
    ) private pure returns (address) {
        SwapKind k = s.kind;
        if (_isGamma(k)) return address(0);
        if (
            k == SwapKind.Erc20ForWstTao || k == SwapKind.Erc20ForWstAlpha || k == SwapKind.AlphaForWstAlpha
                || k == SwapKind.AlphaForWstTao
        ) {
            return s.vault;
        }
        if (
            k == SwapKind.WstTaoForWstAlpha || k == SwapKind.WstAlphaForWstTao || k == SwapKind.WstAlphaForWstAlpha
                || k == SwapKind.AlphaForWstAlphaOther
        ) {
            return s.vaultOut;
        }
        if (_isAlphaOut(k)) return address(0);
        return s.tokenOut;
    }

    /// @dev Subnet of the indexed vault when that vault is wstAlpha. Destination on kinds 9, 11, and 14;
    ///      source on kind 15. Elsewhere the alpha subnet, or zero when the kind has none.
    function _eventNetuid(
        SwapInstructions calldata s
    ) private pure returns (uint32) {
        SwapKind k = s.kind;
        if (k == SwapKind.Erc20ForErc20 || k == SwapKind.Erc20ForWstTao || k == SwapKind.WstTaoForErc20) return 0;
        if (k == SwapKind.WstTaoForWstAlpha || k == SwapKind.WstAlphaForWstAlpha || k == SwapKind.AlphaForWstAlphaOther)
        {
            return s.netuidOut;
        }
        return s.netuid;
    }

    /// @dev The subnet that is not `_eventNetuid` on a two-subnet route. Source on kinds 11 and 14,
    ///      destination on kind 15. Zero when the route has one subnet.
    function _eventOtherNetuid(
        SwapInstructions calldata s
    ) private pure returns (uint32) {
        SwapKind k = s.kind;
        if (k == SwapKind.WstAlphaForWstAlpha || k == SwapKind.AlphaForWstAlphaOther) return s.netuid;
        if (k == SwapKind.WstAlphaForAlphaOther) return s.netuidOut;
        return 0;
    }

    function _eventRecipient(
        SwapInstructions calldata s
    ) private returns (bytes32) {
        if (_isGamma(s.kind)) return s.recipientColdkey;
        if (_isAlphaOut(s.kind)) return _recipientColdkey(s);
        return _eventTokenOut(s) == NATIVE_TOKEN ? s.recipientColdkey : bytes32(0);
    }

    function _isAlphaOut(
        SwapKind k
    ) private pure returns (bool) {
        return k == SwapKind.Erc20ForAlpha || k == SwapKind.WstAlphaForAlpha || k == SwapKind.WstTaoForAlpha
            || k == SwapKind.WstAlphaForAlphaOther;
    }

    function _isGamma(
        SwapKind k
    ) private pure returns (bool) {
        return k >= SwapKind.Erc20ForGamma;
    }

    function _minGrossForNet(
        uint256 minNet
    ) private view returns (uint256) {
        if (feeBps == 0 || minNet == 0) return minNet;
        return (minNet * 10_000 + (10_000 - feeBps - 1)) / (10_000 - feeBps);
    }

    function _swapExactInput(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 amountOutMinimum,
        uint24 poolFee,
        address recipient
    ) private returns (uint256 amountOut) {
        require(router != address(0), TaoAlphaSwapV2__SwapRouterNotSet());
        IERC20(tokenIn).forceApprove(router, amountIn);
        uint256 before = IERC20(tokenOut).balanceOf(address(this));
        IV3SwapRouter(router)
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
        amountOut = IERC20(tokenOut).balanceOf(address(this)) - before;
        require(amountOut >= amountOutMinimum, TaoAlphaSwapV2__SwapAmountTooLow());
    }
}
