// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "../Base.sol";
import {Properties} from "../Properties.sol";

/// @notice Handles the interaction with TaoAlphaSwapV2
abstract contract TaoAlphaSwapV2Handler is Properties {
    function taoAlphaSwapV2_swap_clamped(
        uint256 amountIn
    ) public {
        uint256 balance = weth.balanceOf(actor);
        if (balance == 0) return;
        amountIn = clampBetween(amountIn, 1, balance);
        TaoAlphaSwapV2.SwapInstructions memory instructions;
        instructions.kind = TaoAlphaSwapV2.SwapKind.Erc20ForErc20;
        instructions.tokenIn = address(weth);
        instructions.tokenOut = address(usdc);
        instructions.amountIn = amountIn;
        instructions.poolFee = 3000;
        instructions.deadline = _fillDeadline();
        instructions.maxFeeBps = type(uint16).max;
        taoAlphaSwapV2_swap(instructions);
    }

    function taoAlphaSwapV2_swap_full() public {
        taoAlphaSwapV2_swap_clamped(weth.balanceOf(actor));
    }

    function taoAlphaSwapV2_swap_small() public {
        taoAlphaSwapV2_swap_clamped(1);
    }

    /// @notice Drives every SwapKind with fields the kind accepts (from the V2 integration tests).
    /// @param kindSeed  Selects the SwapKind (mod 20).
    /// @param unitsSeed Whole units of 1e9 (vault shares, rao) for the input amount.
    /// @param variant   bit0: native input on ERC-20-in kinds; bit1: second alpha vault (netuid 2).
    function taoAlphaSwapV2_swapKind_clamped(
        uint8 kindSeed,
        uint256 unitsSeed,
        uint8 variant
    ) public {
        TaoAlphaSwapV2.SwapKind kind = TaoAlphaSwapV2.SwapKind(kindSeed % 20);
        uint256 amount = clampBetween(unitsSeed, 1, 1000) * RAO;
        bool nativeIn = variant & 1 == 1;
        bool vaultB = variant & 2 == 2;
        address alphaIn = vaultB ? address(alphaVaultB) : address(alphaVault);
        uint32 netuidIn = vaultB ? ALPHA_NETUID_B : ALPHA_NETUID;

        TaoAlphaSwapV2.SwapInstructions memory s;
        s.kind = kind;
        s.amountIn = amount;
        s.poolFee = 3000;
        s.deadline = _fillDeadline();
        s.maxFeeBps = type(uint16).max;
        uint256 value;

        if (kind == TaoAlphaSwapV2.SwapKind.Erc20ForErc20) {
            s.tokenIn = nativeIn ? NATIVE_SENTINEL : address(weth);
            s.tokenOut = address(usdc);
            value = nativeIn ? amount : 0;
        } else if (kind == TaoAlphaSwapV2.SwapKind.AlphaForErc20) {
            s.netuid = netuidIn;
            s.delegatorHotkey = DELEGATOR_HOTKEY;
            s.minTaoOut = 1;
            s.tokenOut = address(usdc);
        } else if (kind == TaoAlphaSwapV2.SwapKind.Erc20ForAlpha) {
            s.tokenIn = nativeIn ? NATIVE_SENTINEL : address(weth);
            s.netuid = netuidIn;
            value = nativeIn ? amount : 0;
        } else if (kind == TaoAlphaSwapV2.SwapKind.Erc20ForWstTao) {
            s.tokenIn = nativeIn ? NATIVE_SENTINEL : address(weth);
            s.vault = address(wstTao);
            value = nativeIn ? amount : 0;
        } else if (kind == TaoAlphaSwapV2.SwapKind.WstTaoForErc20) {
            s.vault = address(wstTao);
            s.tokenOut = address(usdc);
            s.minTaoOut = 1;
        } else if (kind == TaoAlphaSwapV2.SwapKind.Erc20ForWstAlpha) {
            s.tokenIn = nativeIn ? NATIVE_SENTINEL : address(weth);
            s.vault = alphaIn;
            s.netuid = netuidIn;
            value = nativeIn ? amount : 0;
        } else if (kind == TaoAlphaSwapV2.SwapKind.WstAlphaForErc20) {
            s.vault = alphaIn;
            s.netuid = netuidIn;
            s.tokenOut = address(usdc);
            s.minTaoOut = 1;
        } else if (kind == TaoAlphaSwapV2.SwapKind.AlphaForWstAlpha || kind == TaoAlphaSwapV2.SwapKind.WstAlphaForAlpha)
        {
            s.vault = alphaIn;
            s.netuid = netuidIn;
        } else if (kind == TaoAlphaSwapV2.SwapKind.WstTaoForWstAlpha) {
            s.vault = address(wstTao);
            s.vaultOut = alphaIn;
            s.netuidOut = netuidIn;
        } else if (kind == TaoAlphaSwapV2.SwapKind.WstAlphaForWstTao) {
            s.vault = alphaIn;
            s.netuid = netuidIn;
            s.vaultOut = address(wstTao);
        } else if (kind == TaoAlphaSwapV2.SwapKind.WstAlphaForWstAlpha) {
            s.vault = address(alphaVault);
            s.netuid = ALPHA_NETUID;
            s.vaultOut = address(alphaVaultB);
            s.netuidOut = ALPHA_NETUID_B;
        } else if (kind == TaoAlphaSwapV2.SwapKind.AlphaForWstTao) {
            s.netuid = netuidIn;
            s.vault = address(wstTao);
            s.delegatorHotkey = DELEGATOR_HOTKEY;
            s.minTaoOut = 1;
        } else if (kind == TaoAlphaSwapV2.SwapKind.WstTaoForAlpha) {
            s.vault = address(wstTao);
            s.netuid = netuidIn;
        } else if (kind == TaoAlphaSwapV2.SwapKind.AlphaForWstAlphaOther) {
            s.netuid = ALPHA_NETUID;
            s.delegatorHotkey = DELEGATOR_HOTKEY;
            s.minTaoOut = 1;
            s.vaultOut = address(alphaVaultB);
            s.netuidOut = ALPHA_NETUID_B;
        } else if (kind == TaoAlphaSwapV2.SwapKind.WstAlphaForAlphaOther) {
            s.vault = address(alphaVault);
            s.netuid = ALPHA_NETUID;
            s.minTaoOut = 1;
            s.netuidOut = ALPHA_NETUID_B;
        } else {
            // Gamma outputs
            s.netuid = netuidIn;
            s.depositHotkey = GAMMA_DEPOSIT_HOTKEY;
            s.recipientColdkey = GAMMA_RECIPIENT_COLDKEY;
            s.minAmountOut = 1; // gamma kinds require a non-zero minimum
            if (kind == TaoAlphaSwapV2.SwapKind.Erc20ForGamma) {
                s.tokenIn = nativeIn ? NATIVE_SENTINEL : address(weth);
                value = nativeIn ? amount : 0;
            } else if (kind == TaoAlphaSwapV2.SwapKind.WstTaoForGamma) {
                s.vault = address(wstTao);
            } else if (kind == TaoAlphaSwapV2.SwapKind.WstAlphaForGamma) {
                s.vault = alphaIn;
            } else {
                s.delegatorHotkey = DELEGATOR_HOTKEY;
            }
        }

        if (value > actor.balance) return;
        if (value != 0) this.taoAlphaSwapV2_swap{value: value}(s);
        else taoAlphaSwapV2_swap(s);
    }

    /// @notice Gasless swap through `swapFor`, signed by the current actor, relayed by another.
    function taoAlphaSwapV2_swapFor_clamped(
        uint256 amountIn,
        address relayerSeed
    ) public {
        uint256 balance = weth.balanceOf(actor);
        if (balance == 0) return;
        amountIn = clampBetween(amountIn, 1, balance);
        TaoAlphaSwapV2.SwapInstructions memory s;
        s.kind = TaoAlphaSwapV2.SwapKind.Erc20ForErc20;
        s.tokenIn = address(weth);
        s.tokenOut = address(usdc);
        s.amountIn = amountIn;
        s.poolFee = 3000;
        s.deadline = _fillDeadline();
        s.maxFeeBps = type(uint16).max;
        address user = actor;
        uint256 nonce = taoAlphaSwapV2.userNonce(user);
        bytes32 structHash =
            keccak256(abi.encode(taoAlphaSwapV2.SWAP_FOR_TYPEHASH(), user, nonce, taoAlphaSwapV2.hashInstructions(s)));
        bytes32 digest = MessageHashUtils.toTypedDataHash(taoAlphaSwapV2.domainSeparator(), structHash);
        (uint8 v, bytes32 r, bytes32 sig) = vm.sign(_actorKey(user), digest);
        address relayer = toActorNotCurrent(relayerSeed);
        SpSwap memory spB = _spSwap(user);
        uint256[3] memory relayerBefore = [weth.balanceOf(relayer), usdc.balanceOf(relayer), relayer.balance];
        vm.startPrank(relayer);
        taoAlphaSwapV2.swapFor(user, s, abi.encodePacked(r, sig, v));
        vm.stopPrank();
        SpSwap memory spA = _spSwap(user);
        property_swapNeverSpendsHeldBalances(spB, spA); // SP-30
        property_alphaForGammaParksFee(s, spB, spA); // SP-32
        property_swapForRelay(relayer, relayerBefore, spB.nonce, spA.nonce); // SP-34
    }

    function taoAlphaSwapV2_donateERC20(
        uint256 amount
    ) public {
        _donateUsdc(address(taoAlphaSwapV2), amount);
    }

    function taoAlphaSwapV2_donateETH(
        uint256 amount
    ) public {
        _donateEth(address(taoAlphaSwapV2), amount);
    }

    function taoAlphaSwapV2_secondary(
        uint8 selector,
        uint256 arg0,
        uint256,
        address arg2
    ) public {
        selector = uint8(selector % 6);
        if (selector == 0) _taoAlphaSwapV2_claimFee(arg0, arg2);
        else if (selector == 1) _taoAlphaSwapV2_pause();
        else if (selector == 2) _taoAlphaSwapV2_setDelegatorHotkey(arg0);
        else if (selector == 3) _taoAlphaSwapV2_setFeeBps(uint16(arg0));
        else if (selector == 4) _taoAlphaSwapV2_setRouter(arg2);
        else _taoAlphaSwapV2_unpause();
    }

    function taoAlphaSwapV2_swap(
        TaoAlphaSwapV2.SwapInstructions memory instructions
    ) public payable asActor {
        uint256 feeBpsBefore = taoAlphaSwapV2.feeBps();
        SpSwap memory spB = _spSwap(actor);
        taoAlphaSwapV2.swap{value: msg.value}(instructions);
        SpSwap memory spA = _spSwap(actor);
        property_swapNeverSpendsHeldBalances(spB, spA); // SP-30
        property_alphaForGammaParksFee(instructions, spB, spA); // SP-32
        property_swapLeavesNonces(spB.nonce, spA.nonce); // SP-34 (swap half)
        // GL-13 ghost: AlphaForGamma parks floor(amountIn * feeBps / 10_000) alpha on i_feeHotkey
        if (instructions.kind == TaoAlphaSwapV2.SwapKind.AlphaForGamma) {
            ghosts.alphaFeeParked[instructions.netuid] += (instructions.amountIn * feeBpsBefore) / 10_000;
        }
    }

    function _taoAlphaSwapV2_claimFee(
        uint256 amount,
        address receiver
    ) internal {
        if (receiver == address(0)) receiver = actor;
        // A self-claim is a successful no-op on the USDC balance. SP-41's outflow check would
        // read that as a missing transfer. Skip it, the same way fee withdrawal skips `to == settler`.
        if (receiver == address(taoAlphaSwapV2)) return;
        uint256 balance = usdc.balanceOf(address(taoAlphaSwapV2));
        if (balance == 0) return;
        amount = clampBetween(amount == 0 ? 1 : amount, 1, balance);
        address[] memory tokens = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        tokens[0] = address(usdc);
        amounts[0] = amount;
        uint256 receiverBefore = usdc.balanceOf(receiver);
        vm.prank(actor);
        taoAlphaSwapV2.claimFee(tokens, amounts, receiver);
        property_claimFeeExact(amount, receiver, balance, receiverBefore); // SP-41
    }

    function _taoAlphaSwapV2_pause() internal {
        vm.prank(admin);
        taoAlphaSwapV2.pause();
    }

    function _taoAlphaSwapV2_setDelegatorHotkey(
        uint256 hotkeyWord
    ) internal {
        if (hotkeyWord == 0) hotkeyWord = uint256(DELEGATOR_HOTKEY);
        vm.prank(admin);
        taoAlphaSwapV2.setDelegatorHotkey(bytes32(hotkeyWord));
    }

    function _taoAlphaSwapV2_setFeeBps(
        uint16 newFeeBps
    ) internal {
        if (newFeeBps >= 10_000) newFeeBps = newFeeBps % 10_000;
        vm.prank(admin);
        taoAlphaSwapV2.setFeeBps(newFeeBps);
    }

    function _taoAlphaSwapV2_setRouter(
        address newRouter
    ) internal {
        if (newRouter == address(0)) newRouter = address(router);
        vm.prank(admin);
        taoAlphaSwapV2.setRouter(newRouter);
    }

    function _taoAlphaSwapV2_unpause() internal {
        vm.prank(admin);
        taoAlphaSwapV2.unpause();
    }
}
