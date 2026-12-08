// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {FullSettlerV2} from "../FullSettlerV2.sol";
import {IWstAlphaRegistry} from "../../interfaces/external/IWstAlphaRegistry.sol";

/**
 * @title OftFullSettlerV2
 * @notice Origin settler for a chain that holds wst OFTs. Same-chain opens are the fast wst buy
 *         and the wst sell. Every other pair stays on the base rules.
 */
contract OftFullSettlerV2 is FullSettlerV2 {
    using SafeERC20 for IERC20;

    address public immutable i_wstTao;
    IWstAlphaRegistry public immutable i_wstAlphaRegistry;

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
        address _wstTao,
        address _wstAlphaRegistry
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
        // Both unset: this chain has no wst OFTs. One unset address would make `_isWstOft` call address zero.
        require((_wstTao == address(0)) == (_wstAlphaRegistry == address(0)), FullSettler__InvalidConfig());
        i_wstTao = _wstTao;
        i_wstAlphaRegistry = IWstAlphaRegistry(_wstAlphaRegistry);
    }

    /// @dev A same-chain open is a fast buy (wst out) or a sell (wst in, USDC or native out).
    ///      An OFT input whose destination is another chain is rejected.
    function _validateSameChain(
        InputOrderData memory input
    ) internal view override {
        if (input.destinationChainId != block.chainid) {
            require(!_isWstOft(input.inputToken), FullSettler__InvalidInputToken());
            return;
        }

        bool inputIsWstOft = _isWstOft(input.inputToken);
        bool outputIsWstOft = _isWstOft(input.outputToken);
        require(!(inputIsWstOft && outputIsWstOft), FullSettlerV2__InvalidOutputToken());
        require(inputIsWstOft != outputIsWstOft, FullSettler__WrongChain(input.destinationChainId));
        if (!inputIsWstOft) return;

        require(input.inputTokenToSwapFrom == address(0), FullSettler__InvalidInputToken());
        require(
            input.outputToken == i_usdcAddress || input.outputToken == NATIVE_TOKEN, FullSettlerV2__InvalidOutputToken()
        );
    }

    /// @dev A sell escrows the OFT. Every other open still escrows USDC.
    function _validateEscrowToken(
        InputOrderData memory input
    ) internal view override {
        if (_isWstOft(input.inputToken)) return;
        super._validateEscrowToken(input);
    }

    /// @dev Pays `payTo` the net escrow in `order.inputToken`. The protocol fee becomes withdrawable.
    function _settleSameChain(
        OrderData memory order,
        address payTo_
    ) internal override {
        bytes32 orderId = _orderId(order);
        require(orderStatus[orderId] == OrderStatus.Deposited, FullSettler__InvalidOrderStatus());
        uint256 fee = orderFee[orderId];
        pendingSameChainFees[order.inputToken] -= fee;
        balanceSameChainFees[order.inputToken] += fee;
        balanceSameChain[order.inputToken] -= order.inputAmount;
        IERC20(order.inputToken).safeTransfer(payTo_, order.inputAmount);
    }

    function _isWstOft(
        address token
    ) internal view returns (bool) {
        if (token == address(0) || token == NATIVE_TOKEN || address(i_wstAlphaRegistry) == address(0)) return false;
        if (token == i_wstTao) return true;
        return i_wstAlphaRegistry.netuidFor(token) != 0;
    }
}
