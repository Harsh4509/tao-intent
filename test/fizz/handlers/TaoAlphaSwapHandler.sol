// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "../Base.sol";
import {Properties} from "../Properties.sol";

/// @notice Handles the interaction with TaoAlphaSwap
abstract contract TaoAlphaSwapHandler is Properties {
    uint24 internal constant POOL_FEE = 3000;

    function taoAlphaSwap_swapErc20ForErc20_clamped(
        uint256 amountIn
    ) public {
        uint256 balance = outputToken.balanceOf(actor);
        if (balance == 0) return;
        amountIn = clampBetween(amountIn, 1, balance);
        taoAlphaSwap_swapErc20ForErc20(
            address(outputToken),
            address(usdc),
            amountIn,
            0,
            MAPPED_COLDKEY,
            POOL_FEE,
            _fillDeadline(),
            type(uint16).max
        );
    }

    function taoAlphaSwap_swapErc20ForErc20_full() public {
        taoAlphaSwap_swapErc20ForErc20_clamped(outputToken.balanceOf(actor));
    }

    function taoAlphaSwap_swapErc20ForAlpha_clamped(
        uint256 amountIn
    ) public {
        uint256 balance = outputToken.balanceOf(actor);
        if (balance == 0) return;
        amountIn = clampBetween(amountIn, 1, balance);
        taoAlphaSwap_swapErc20ForAlpha(
            address(outputToken), amountIn, ALPHA_NETUID, MAPPED_COLDKEY, 0, POOL_FEE, _fillDeadline(), type(uint16).max
        );
    }

    function taoAlphaSwap_swapAlphaForErc20_clamped(
        uint256 alphaAmount
    ) public {
        alphaAmount = clampBetween(alphaAmount, 1, 1_000_000);
        taoAlphaSwap_swapAlphaForErc20(
            ALPHA_NETUID,
            DELEGATOR_HOTKEY,
            alphaAmount,
            address(outputToken),
            UNSTAKE_RELEASE,
            0,
            POOL_FEE,
            _fillDeadline(),
            type(uint16).max
        );
    }

    function taoAlphaSwap_donateERC20(
        uint256 amount
    ) public {
        _donateUsdc(address(taoAlphaSwap), amount);
    }

    function taoAlphaSwap_donateETH(
        uint256 amount
    ) public {
        _donateEth(address(taoAlphaSwap), amount);
    }

    function taoAlphaSwap_secondary(
        uint8 selector,
        uint256 arg0,
        uint256,
        address arg2
    ) public {
        selector = uint8(selector % 7);
        if (selector == 0) _taoAlphaSwap_claimFee(arg0, arg2);
        else if (selector == 1) _taoAlphaSwap_pause();
        else if (selector == 2) _taoAlphaSwap_setDelegatorHotkey(arg0);
        else if (selector == 3) _taoAlphaSwap_setFeeBps(uint16(arg0));
        else if (selector == 4) _taoAlphaSwap_setProxyFeeBps(uint16(arg0));
        else if (selector == 5) _taoAlphaSwap_setRouter(arg2);
        else _taoAlphaSwap_unpause();
    }

    function taoAlphaSwap_swapAlphaForErc20(
        uint32 netuid,
        bytes32 delegatorHotkey_,
        uint256 alphaAmount,
        address tokenOut,
        uint256 quotedTaoWei,
        uint256 minTokenOut,
        uint24 poolFee,
        uint32 deadline,
        uint16 maxFeeBps
    ) public asActor {
        taoAlphaSwap.swapAlphaForErc20(
            netuid, delegatorHotkey_, alphaAmount, tokenOut, quotedTaoWei, minTokenOut, poolFee, deadline, maxFeeBps
        );
    }

    function taoAlphaSwap_swapErc20ForAlpha(
        address tokenIn,
        uint256 amountIn,
        uint32 netuid,
        bytes32 recipientColdkey,
        uint256 minAlphaOut,
        uint24 poolFee,
        uint32 deadline,
        uint16 maxFeeBps
    ) public payable asActor {
        taoAlphaSwap.swapErc20ForAlpha{value: msg.value}(
            tokenIn, amountIn, netuid, recipientColdkey, minAlphaOut, poolFee, deadline, maxFeeBps
        );
    }

    function taoAlphaSwap_swapErc20ForErc20(
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 minAmountOut,
        bytes32 recipientColdkey,
        uint24 poolFee,
        uint32 deadline,
        uint16 maxProxyFeeBps
    ) public payable asActor {
        taoAlphaSwap.swapErc20ForErc20{value: msg.value}(
            tokenIn, tokenOut, amountIn, minAmountOut, recipientColdkey, poolFee, deadline, maxProxyFeeBps
        );
    }

    function _taoAlphaSwap_claimFee(
        uint256 amount,
        address receiver
    ) internal {
        if (receiver == address(0)) receiver = actor;
        uint256 balance = usdc.balanceOf(address(taoAlphaSwap));
        if (balance == 0) return;
        amount = clampBetween(amount == 0 ? 1 : amount, 1, balance);
        address[] memory tokens = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        tokens[0] = address(usdc);
        amounts[0] = amount;
        vm.prank(actor);
        taoAlphaSwap.claimFee(tokens, amounts, receiver);
    }

    function _taoAlphaSwap_pause() internal {
        vm.prank(admin);
        taoAlphaSwap.pause();
    }

    function _taoAlphaSwap_setDelegatorHotkey(
        uint256 hotkeyWord
    ) internal {
        if (hotkeyWord == 0) hotkeyWord = uint256(DELEGATOR_HOTKEY);
        vm.prank(admin);
        taoAlphaSwap.setDelegatorHotkey(bytes32(hotkeyWord));
    }

    function _taoAlphaSwap_setFeeBps(
        uint16 newFeeBps
    ) internal {
        if (newFeeBps >= 10_000) newFeeBps = newFeeBps % 10_000;
        vm.prank(admin);
        taoAlphaSwap.setFeeBps(newFeeBps);
    }

    function _taoAlphaSwap_setProxyFeeBps(
        uint16 newProxyFeeBps
    ) internal {
        if (newProxyFeeBps >= 10_000) newProxyFeeBps = newProxyFeeBps % 10_000;
        vm.prank(admin);
        taoAlphaSwap.setProxyFeeBps(newProxyFeeBps);
    }

    function _taoAlphaSwap_setRouter(
        address newRouter
    ) internal {
        if (newRouter == address(0)) newRouter = address(router);
        vm.prank(admin);
        taoAlphaSwap.setRouter(newRouter);
    }

    function _taoAlphaSwap_unpause() internal {
        vm.prank(admin);
        taoAlphaSwap.unpause();
    }
}
