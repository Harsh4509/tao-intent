// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";

import {TaoAlphaSwapV2} from "../../src/contracts/TaoAlphaSwapV2.sol";
import {IStakingPrecompile, ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {
    ISubtensorBalanceTransfer,
    ISUBTENSOR_BALANCE_TRANSFER_ADDRESS
} from "../../src/interfaces/external/ISubtensorBalanceTransfer.sol";
import {IWstAlpha} from "../../src/interfaces/external/IWstAlpha.sol";
import {IWstTao} from "../../src/interfaces/external/IWstTao.sol";
import {MockWstAlpha} from "../utils/MockWst.sol";
import {SubtensorStakingLib} from "../../src/libraries/SubtensorStakingLib.sol";
import {TaoAlphaSwapV2RouteHarness} from "../harnesses/TaoAlphaSwapV2RouteHarness.sol";
import {BaseTaoAlphaSwapV2Test} from "../utils/BaseTaoAlphaSwapV2Test.sol";

contract TaoAlphaSwapV2IntegrationTest is BaseTaoAlphaSwapV2Test {
    uint32 constant NETUID_B = 2;

    function _addAlphaVault(
        uint32 netuid_
    ) private returns (MockWstAlpha vault) {
        vault = new MockWstAlpha();
        vault.setHotkey(HOTKEY);
        vault.setNetuid(netuid_);
        registry.setVault(netuid_, address(vault));
        vm.deal(address(vault), 1000 ether);
        vm.prank(user);
        vault.approve(address(v2), type(uint256).max);
    }

    function test_legacyKind_revertsWhenOutFieldsSet() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(NATIVE_TOKEN, address(tokenOut), AMOUNT, ERC_NET);
        s.vaultOut = address(wstTao);
        _expectRevert(s, AMOUNT, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.vaultOut = address(0);
        s.netuidOut = NETUID;
        _expectRevert(s, AMOUNT, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
    }

    function test_wstTaoForWstAlpha_depositsDestination() public {
        wstTao.mint(user, AMOUNT);
        vm.expectCall(
            address(wstTao), abi.encodeWithSelector(IWstTao.redeem.selector, UNITS, address(v2), uint256(0), uint256(0))
        );
        vm.expectCall(
            address(alphaVault),
            AMOUNT,
            abi.encodeWithSelector(IWstAlpha.depositFromTao.selector, address(v2), UNITS, UNITS)
        );
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstTaoForWstAlpha);
        s.vault = address(wstTao);
        s.netuid = 0;
        s.vaultOut = address(alphaVault);
        s.netuidOut = NETUID;
        s.minUnitsOut = UNITS;
        s.minAlphaOut = UNITS;
        s.minAmountOut = NET;
        assertEq(_swap(s), NET);
        assertEq(alphaVault.balanceOf(user), NET);
        assertEq(alphaVault.balanceOf(address(v2)), FEE);
        assertEq(alphaVault.depositCalls(), 0);
    }

    function test_wstTaoForWstAlpha_reverts() public {
        wstTao.mint(user, AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstTaoForWstAlpha);
        s.vault = address(wstTao);
        s.netuid = 0;
        s.vaultOut = address(alphaVault);
        s.netuidOut = NETUID;
        s.minUnitsOut = UNITS;
        s.minAlphaOut = UNITS;
        s.minAmountOut = NET;

        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.netuid = NETUID;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.netuid = 0;
        s.netuidOut = 0;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidVault.selector);

        s.netuidOut = NETUID;
        s.vaultOut = address(wstTao);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidVault.selector);

        s.vaultOut = address(alphaVault);
        alphaVault.setTaoRecoveryMode(true);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__VaultInRecovery.selector);
    }

    function test_wstAlphaForWstTao_depositsWstTao() public {
        alphaVault.mint(user, AMOUNT);
        vm.expectCall(
            address(alphaVault), abi.encodeWithSelector(IWstAlpha.redeemToTao.selector, UNITS, address(v2), uint256(0))
        );
        vm.expectCall(address(wstTao), AMOUNT, abi.encodeWithSelector(IWstTao.deposit.selector, address(v2), UNITS));
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstAlphaForWstTao);
        s.vault = address(alphaVault);
        s.vaultOut = address(wstTao);
        s.netuidOut = 0;
        s.minUnitsOut = UNITS;
        s.minAmountOut = NET;
        assertEq(_swap(s), NET);
        assertEq(wstTao.balanceOf(user), NET);
        assertEq(wstTao.balanceOf(address(v2)), FEE);
        assertEq(alphaVault.redeemCalls(), 0);
    }

    function test_wstAlphaForWstTao_revertsOnWrongDest() public {
        alphaVault.mint(user, AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstAlphaForWstTao);
        s.vault = address(alphaVault);
        s.vaultOut = address(alphaVault);
        s.minUnitsOut = UNITS;
        s.minAmountOut = NET;
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidVault.selector);
    }

    function test_wstAlphaForWstAlpha_twoNetuids() public {
        MockWstAlpha dest = _addAlphaVault(NETUID_B);
        alphaVault.mint(user, AMOUNT);
        vm.expectCall(
            address(alphaVault), abi.encodeWithSelector(IWstAlpha.redeemToTao.selector, UNITS, address(v2), uint256(0))
        );
        vm.expectCall(
            address(dest), AMOUNT, abi.encodeWithSelector(IWstAlpha.depositFromTao.selector, address(v2), UNITS, UNITS)
        );
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstAlphaForWstAlpha);
        s.vault = address(alphaVault);
        s.vaultOut = address(dest);
        s.netuidOut = NETUID_B;
        s.minUnitsOut = UNITS;
        s.minAlphaOut = UNITS;
        s.minAmountOut = NET;
        assertEq(_swap(s), NET);
        assertEq(dest.balanceOf(user), NET);
        assertEq(dest.balanceOf(address(v2)), FEE);
        assertEq(alphaVault.redeemCalls(), 0);
        assertEq(dest.depositCalls(), 0);
    }

    function test_wstAlphaForWstAlpha_revertsOnSameNetuid() public {
        alphaVault.mint(user, AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstAlphaForWstAlpha);
        s.vault = address(alphaVault);
        s.vaultOut = address(alphaVault);
        s.netuidOut = NETUID;
        s.minUnitsOut = UNITS;
        s.minAlphaOut = UNITS;
        s.minAmountOut = NET;
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__NetuidMismatch.selector);
    }

    function test_alphaForWstTao_unstakesThenDeposits() public {
        _staking().setRemoveStakeReleaseAmount(AMOUNT);
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.removeStake.selector, HOTKEY, ALPHA, uint256(NETUID))
        );
        vm.expectCall(address(wstTao), AMOUNT, abi.encodeWithSelector(IWstTao.deposit.selector, address(v2), UNITS));
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.AlphaForWstTao);
        s.vault = address(wstTao);
        s.amountIn = ALPHA;
        s.delegatorHotkey = HOTKEY;
        s.minTaoOut = AMOUNT;
        s.minUnitsOut = UNITS;
        s.minAmountOut = NET;
        assertEq(_swap(s), NET);
        assertEq(wstTao.balanceOf(user), NET);
        assertEq(wstTao.balanceOf(address(v2)), FEE);
    }

    function test_alphaForWstTao_reverts() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.AlphaForWstTao);
        s.vault = address(wstTao);
        s.amountIn = ALPHA;
        s.delegatorHotkey = HOTKEY;
        s.minTaoOut = AMOUNT;
        s.minUnitsOut = UNITS;
        s.minAmountOut = NET;
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.vaultOut = address(alphaVault);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.vaultOut = address(0);
        s.delegatorHotkey = bytes32(0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.delegatorHotkey = HOTKEY;
        s.minTaoOut = 0;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidAmount.selector);
    }

    function test_wstTaoForAlpha_feesNativeThenStakes() public {
        uint256 stakeRao = NET / UNIT;
        wstTao.mint(user, AMOUNT);
        vm.expectCall(
            address(wstTao), abi.encodeWithSelector(IWstTao.redeem.selector, UNITS, address(v2), uint256(0), uint256(0))
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.addStake.selector, HOTKEY, stakeRao, uint256(NETUID))
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStake.selector,
                USER_COLDKEY,
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                stakeRao
            )
        );
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstTaoForAlpha);
        s.vault = address(wstTao);
        s.netuid = NETUID;
        s.delegatorHotkey = bytes32(uint256(0x9999));
        s.minAlphaOut = stakeRao;
        s.minAmountOut = stakeRao;
        assertEq(_swap(s), stakeRao);
    }

    function test_wstTaoForAlpha_reverts() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstTaoForAlpha);
        s.vault = address(wstTao);
        s.netuid = NETUID;
        s.minAmountOut = 1;
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.netuid = 0;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
    }

    function test_alphaForWstAlphaOther_unstakesThenDeposits() public {
        MockWstAlpha dest = _addAlphaVault(NETUID_B);
        _staking().setRemoveStakeReleaseAmount(AMOUNT);
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.removeStake.selector, HOTKEY, ALPHA, uint256(NETUID))
        );
        vm.expectCall(
            address(dest), AMOUNT, abi.encodeWithSelector(IWstAlpha.depositFromTao.selector, address(v2), UNITS, UNITS)
        );
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.AlphaForWstAlphaOther);
        s.vault = address(0);
        s.amountIn = ALPHA;
        s.delegatorHotkey = HOTKEY;
        s.minTaoOut = AMOUNT;
        s.vaultOut = address(dest);
        s.netuidOut = NETUID_B;
        s.minUnitsOut = UNITS;
        s.minAlphaOut = UNITS;
        s.minAmountOut = NET;
        assertEq(_swap(s), NET);
        assertEq(dest.balanceOf(user), NET);
        assertEq(dest.depositCalls(), 0);
    }

    function test_alphaForWstAlphaOther_reverts() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.AlphaForWstAlphaOther);
        s.vault = address(0);
        s.amountIn = ALPHA;
        s.delegatorHotkey = HOTKEY;
        s.minTaoOut = AMOUNT;
        s.vaultOut = address(alphaVault);
        s.netuidOut = NETUID_B;
        s.minUnitsOut = UNITS;
        s.minAlphaOut = UNITS;
        s.minAmountOut = NET;
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.vault = address(wstTao);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.vault = address(0);
        s.delegatorHotkey = bytes32(0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.delegatorHotkey = HOTKEY;
        s.minTaoOut = 0;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidAmount.selector);

        s.minTaoOut = AMOUNT;
        s.netuidOut = NETUID;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__NetuidMismatch.selector);
    }

    function test_wstAlphaForAlphaOther_feesNativeThenStakes() public {
        uint256 stakeRao = NET / UNIT;
        alphaVault.mint(user, AMOUNT);
        vm.expectCall(
            address(alphaVault), abi.encodeWithSelector(IWstAlpha.redeemToTao.selector, UNITS, address(v2), uint256(0))
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.addStake.selector, HOTKEY, stakeRao, uint256(NETUID_B))
        );
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstAlphaForAlphaOther);
        s.vault = address(alphaVault);
        s.vaultOut = address(0);
        s.netuidOut = NETUID_B;
        s.minAlphaOut = stakeRao;
        s.minAmountOut = stakeRao;
        assertEq(_swap(s), stakeRao);
        assertEq(alphaVault.redeemCalls(), 0);
    }

    function test_wstAlphaForAlphaOther_reverts() public {
        alphaVault.mint(user, AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstAlphaForAlphaOther);
        s.vault = address(alphaVault);
        s.netuidOut = NETUID_B;
        s.minAmountOut = 1;
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.vaultOut = address(alphaVault);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.vaultOut = address(0);
        s.netuidOut = 0;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.netuidOut = NETUID;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__NetuidMismatch.selector);
    }

    /// @dev The indexed vault and `netuid` are the same side. `otherNetuid` keeps the other subnet.
    function test_swapped_pairsVaultWithItsNetuid() public {
        MockWstAlpha dest = _addAlphaVault(NETUID_B);
        alphaVault.mint(user, AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstAlphaForWstAlpha);
        s.vault = address(alphaVault);
        s.vaultOut = address(dest);
        s.netuidOut = NETUID_B;
        s.minUnitsOut = UNITS;
        s.minAlphaOut = UNITS;
        s.minAmountOut = NET;
        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwapV2.Swapped(
            user,
            TaoAlphaSwapV2.SwapKind.WstAlphaForWstAlpha,
            address(dest),
            address(alphaVault),
            address(dest),
            NETUID_B,
            bytes32(0),
            AMOUNT,
            NET,
            FEE,
            NETUID
        );
        _swap(s);

        uint256 stakeRao = NET / UNIT;
        alphaVault.mint(user, AMOUNT);
        s = _ix(TaoAlphaSwapV2.SwapKind.WstAlphaForAlphaOther);
        s.vault = address(alphaVault);
        s.netuidOut = NETUID_B;
        s.minAlphaOut = stakeRao;
        s.minAmountOut = stakeRao;
        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwapV2.Swapped(
            user,
            TaoAlphaSwapV2.SwapKind.WstAlphaForAlphaOther,
            address(alphaVault),
            address(alphaVault),
            address(0),
            NETUID,
            USER_COLDKEY,
            AMOUNT,
            stakeRao,
            FEE,
            NETUID_B
        );
        _swap(s);

        _staking().setRemoveStakeReleaseAmount(AMOUNT);
        s = _ix(TaoAlphaSwapV2.SwapKind.AlphaForWstAlphaOther);
        s.vault = address(0);
        s.amountIn = ALPHA;
        s.delegatorHotkey = HOTKEY;
        s.minTaoOut = AMOUNT;
        s.vaultOut = address(dest);
        s.netuidOut = NETUID_B;
        s.minUnitsOut = UNITS;
        s.minAlphaOut = UNITS;
        s.minAmountOut = NET;
        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwapV2.Swapped(
            user,
            TaoAlphaSwapV2.SwapKind.AlphaForWstAlphaOther,
            address(dest),
            address(0),
            address(dest),
            NETUID_B,
            bytes32(0),
            ALPHA,
            NET,
            FEE,
            NETUID
        );
        _swap(s);
    }

    function test_swap_revertsOnZeroAmountDeadlineAndMaxFee() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForErc20);
        s.amountIn = 0;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidAmount.selector);

        vm.warp(1000);
        s.amountIn = 1;
        s.deadline = 999;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__TimestampPassed.selector);

        s.deadline = deadline;
        s.maxFeeBps = FEE_BPS - 1;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__FeeExceedsMax.selector);
    }

    function test_unhandledKind_revertsAndEmitsNothing() public {
        TaoAlphaSwapV2RouteHarness harness =
            new TaoAlphaSwapV2RouteHarness(address(mockWeth), address(wstTao), address(registry), admin, HOTKEY);
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForErc20);
        s.amountIn = 1;
        vm.recordLogs();
        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
        harness.routeUnhandled(s);
        assertEq(vm.getRecordedLogs().length, 0);
    }

    function test_erc20_nativeToToken_feeOnOutput() public {
        mockRouter.setAmountOutToReturn(ERC_GROSS);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(NATIVE_TOKEN, address(tokenOut), AMOUNT, ERC_NET);
        uint256 out = _swapValue(s, AMOUNT);
        assertEq(out, ERC_NET);
        assertEq(tokenOut.balanceOf(user), ERC_NET);
        assertEq(tokenOut.balanceOf(address(v2)), ERC_FEE);
    }

    function test_erc20_nativeToWtao_reverts() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(NATIVE_TOKEN, address(mockWeth), AMOUNT, 0);
        _expectRevert(s, AMOUNT, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
    }

    function test_erc20_tokenToWtao_feeOnWtao() public {
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), address(mockWeth), AMOUNT, NET);
        uint256 before = mockWeth.balanceOf(user);
        uint256 out = _swap(s);
        assertEq(out, NET);
        assertEq(mockWeth.balanceOf(user) - before, NET);
        assertEq(mockWeth.balanceOf(address(v2)), FEE);
    }

    function test_erc20_wtaoToToken_feeOnToken() public {
        mockRouter.setAmountOutToReturn(ERC_GROSS);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(mockWeth), address(tokenOut), AMOUNT, ERC_NET);
        uint256 out = _swap(s);
        assertEq(out, ERC_NET);
        assertEq(tokenOut.balanceOf(user), ERC_NET);
        assertEq(tokenOut.balanceOf(address(v2)), ERC_FEE);
    }

    function test_erc20_wtaoToNative_requiresSubstrateColdkey() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(mockWeth), NATIVE_TOKEN, AMOUNT, NET);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidRecipient.selector);

        s.recipientColdkey = EXPLICIT_COLDKEY;
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.minAmountOut = AMOUNT + 1;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__SwapAmountTooLow.selector);

        // Plain unwrap: no fee.
        s.minAmountOut = AMOUNT;
        _mockSubstrate(EXPLICIT_COLDKEY);
        vm.expectCall(
            ISUBTENSOR_BALANCE_TRANSFER_ADDRESS,
            AMOUNT,
            abi.encodeWithSelector(ISubtensorBalanceTransfer.transfer.selector, EXPLICIT_COLDKEY)
        );
        uint256 out = _swap(s);
        assertEq(out, AMOUNT);
    }

    function test_erc20_tokenToNative_coldkeyZeroSendsToCaller() public {
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), NATIVE_TOKEN, AMOUNT, NET);
        uint256 before = user.balance;
        uint256 out = _swap(s);
        assertEq(out, NET);
        assertEq(user.balance - before, NET);
        assertEq(address(v2).balance, FEE);
    }

    function test_erc20_tokenToNative_explicitColdkey() public {
        mockRouter.setAmountOutToReturn(AMOUNT);
        _mockSubstrate(EXPLICIT_COLDKEY);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), NATIVE_TOKEN, AMOUNT, NET);
        s.recipientColdkey = EXPLICIT_COLDKEY;
        vm.expectCall(
            ISUBTENSOR_BALANCE_TRANSFER_ADDRESS,
            NET,
            abi.encodeWithSelector(ISubtensorBalanceTransfer.transfer.selector, EXPLICIT_COLDKEY)
        );
        assertEq(_swap(s), NET);
    }

    function test_erc20_revertsOnUnsupportedPairsAndValue() public {
        ERC20Mock other = new ERC20Mock();
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), address(other), AMOUNT, 0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s = _erc20(address(0), address(tokenOut), AMOUNT, 0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s = _erc20(address(tokenIn), address(0), AMOUNT, 0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s = _erc20(address(tokenIn), address(tokenIn), AMOUNT, 0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s = _erc20(NATIVE_TOKEN, address(tokenOut), AMOUNT, ERC_NET);
        _expectRevert(s, AMOUNT - 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidAmount.selector);

        s = _erc20(address(tokenIn), address(mockWeth), AMOUNT, NET);
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s = _erc20(address(mockWeth), address(tokenOut), AMOUNT, ERC_NET);
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
    }

    function test_erc20_minGrossAndRouterFailures() public {
        mockRouter.setAmountOutToReturn(1);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(NATIVE_TOKEN, address(tokenOut), AMOUNT, ERC_NET);
        _expectRevert(s, AMOUNT, TaoAlphaSwapV2.TaoAlphaSwapV2__SwapAmountTooLow.selector);

        mockRouter.setAmountOutToReturn(0);
        s = _erc20(address(tokenIn), NATIVE_TOKEN, AMOUNT, 0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidAmount.selector);

        vm.prank(admin);
        v2.setRouter(address(0));
        s = _erc20(NATIVE_TOKEN, address(tokenOut), AMOUNT, 0);
        _expectRevert(s, AMOUNT, TaoAlphaSwapV2.TaoAlphaSwapV2__SwapRouterNotSet.selector);
    }

    function test_erc20_zeroFeeAndZeroMin() public {
        vm.prank(admin);
        v2.setFeeBps(0);
        mockRouter.setAmountOutToReturn(ERC_GROSS);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(NATIVE_TOKEN, address(tokenOut), AMOUNT, ERC_GROSS);
        s.maxFeeBps = 0;
        assertEq(_swapValue(s, AMOUNT), ERC_GROSS);
        assertEq(tokenOut.balanceOf(address(v2)), 0);

        vm.prank(admin);
        v2.setFeeBps(FEE_BPS);
        s.maxFeeBps = FEE_BPS;
        s.minAmountOut = 0;
        assertEq(_swapValue(s, AMOUNT), ERC_NET);
    }

    function test_erc20_nativeOutBelowMinAndTransferFailure() public {
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), NATIVE_TOKEN, AMOUNT, NET + 1);
        s.recipientColdkey = EXPLICIT_COLDKEY;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__SwapAmountTooLow.selector);

        SwapCaller caller = new SwapCaller();
        tokenIn.mint(address(caller), AMOUNT);
        caller.approve(address(tokenIn), address(v2));
        s = _erc20(address(tokenIn), NATIVE_TOKEN, AMOUNT, NET);
        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__TransferFailed.selector);
        caller.swap(v2, s);
    }

    function test_alphaForErc20_nativeWtaoAndToken() public {
        _staking().setRemoveStakeReleaseAmount(AMOUNT);
        bytes32 userHotkey = bytes32(uint256(0x9999));

        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.AlphaForErc20);
        s.tokenOut = NATIVE_TOKEN;
        s.amountIn = ALPHA;
        s.delegatorHotkey = userHotkey;
        s.minTaoOut = AMOUNT;
        s.minAmountOut = NET;
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.removeStake.selector, userHotkey, ALPHA, uint256(NETUID)),
            3
        );
        uint256 before = user.balance;
        assertEq(_swap(s), NET);
        assertEq(user.balance - before, NET);
        assertEq(address(v2).balance, FEE);

        s.tokenOut = address(mockWeth);
        uint256 wBefore = mockWeth.balanceOf(user);
        assertEq(_swap(s), NET);
        assertEq(mockWeth.balanceOf(user) - wBefore, NET);

        mockRouter.setAmountOutToReturn(ERC_GROSS);
        s.tokenOut = address(tokenOut);
        s.minAmountOut = ERC_NET;
        assertEq(_swap(s), ERC_NET);
        assertEq(tokenOut.balanceOf(user), ERC_NET);
        assertEq(tokenOut.balanceOf(address(v2)), ERC_FEE);
    }

    function test_alphaForErc20_nativeToSubstrateColdkey() public {
        _staking().setRemoveStakeReleaseAmount(AMOUNT);
        _mockSubstrate(EXPLICIT_COLDKEY);
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.AlphaForErc20);
        s.tokenOut = NATIVE_TOKEN;
        s.amountIn = ALPHA;
        s.delegatorHotkey = HOTKEY;
        s.minTaoOut = AMOUNT;
        s.minAmountOut = NET;
        s.recipientColdkey = EXPLICIT_COLDKEY;
        vm.expectCall(
            ISUBTENSOR_BALANCE_TRANSFER_ADDRESS,
            NET,
            abi.encodeWithSelector(ISubtensorBalanceTransfer.transfer.selector, EXPLICIT_COLDKEY)
        );
        uint256 before = user.balance;
        assertEq(_swap(s), NET);
        assertEq(user.balance, before);
    }

    function test_alphaForErc20_reverts() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.AlphaForErc20);
        s.tokenOut = NATIVE_TOKEN;
        s.amountIn = ALPHA;
        s.delegatorHotkey = HOTKEY;
        s.minTaoOut = 1;
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.delegatorHotkey = bytes32(0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.delegatorHotkey = HOTKEY;
        s.tokenOut = address(0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.tokenOut = NATIVE_TOKEN;
        s.minTaoOut = 0;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidAmount.selector);

        _staking().setRemoveStakeReleaseAmount(AMOUNT);
        s.minTaoOut = AMOUNT;
        s.minAmountOut = NET + 1;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__SwapAmountTooLow.selector);

        s.tokenOut = address(mockWeth);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__SwapAmountTooLow.selector);
    }

    function test_erc20ForAlpha_nativeUsesContractHotkeyAndColdkeyZero() public {
        bytes32 next = bytes32(uint256(0x5555));
        vm.prank(admin);
        v2.setDelegatorHotkey(next);

        // Fee is carved from native before addStake so it stays claimable; all alpha is delivered.
        uint256 stakeRao = NET / UNIT;
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForAlpha);
        s.tokenIn = NATIVE_TOKEN;
        s.minAlphaOut = stakeRao;
        s.minAmountOut = stakeRao;
        s.delegatorHotkey = bytes32(uint256(0x9999));
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.addStake.selector, next, stakeRao, uint256(NETUID))
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStake.selector,
                USER_COLDKEY,
                next,
                uint256(NETUID),
                uint256(NETUID),
                stakeRao
            )
        );
        assertEq(_swapValue(s, AMOUNT), stakeRao);
    }

    function test_erc20ForAlpha_explicitColdkeyWtaoAndToken() public {
        uint256 stakeRao = NET / UNIT;
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForAlpha);
        s.tokenIn = address(mockWeth);
        s.minAlphaOut = stakeRao;
        s.minAmountOut = stakeRao;
        s.recipientColdkey = EXPLICIT_COLDKEY;
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.addStake.selector, HOTKEY, stakeRao, uint256(NETUID))
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStake.selector,
                EXPLICIT_COLDKEY,
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                stakeRao
            )
        );
        assertEq(_swap(s), stakeRao);

        mockRouter.setAmountOutToReturn(AMOUNT);
        s.tokenIn = address(tokenIn);
        s.recipientColdkey = bytes32(0);
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.addStake.selector, HOTKEY, stakeRao, uint256(NETUID))
        );
        assertEq(_swap(s), stakeRao);
    }

    function test_erc20ForAlpha_reverts() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForAlpha);
        s.tokenIn = NATIVE_TOKEN;
        s.amountIn = UNIT - 1;
        _expectRevert(s, UNIT - 1, SubtensorStakingLib.SubtensorStakingLib__InvalidAmount.selector);

        s.amountIn = AMOUNT;
        _expectRevert(s, AMOUNT - 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidAmount.selector);

        s.tokenIn = address(0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.tokenIn = address(tokenIn);
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        _staking().setStakeCreditBps(0);
        s.tokenIn = NATIVE_TOKEN;
        s.minAlphaOut = 1;
        _expectRevert(s, AMOUNT, SubtensorStakingLib.SubtensorStakingLib__InvalidAmount.selector);

        _staking().setStakeCreditBps(10_000);
        uint256 stakeRao = NET / UNIT;
        s.minAlphaOut = 0;
        s.minAmountOut = stakeRao + 1;
        _expectRevert(s, AMOUNT, SubtensorStakingLib.SubtensorStakingLib__InvalidAmount.selector);
    }

    function test_erc20ForWstTao_nativeWtaoAndToken() public {
        vm.expectCall(address(wstTao), AMOUNT, abi.encodeWithSelector(IWstTao.deposit.selector, address(v2), UNITS), 3);
        TaoAlphaSwapV2.SwapInstructions memory s = _wstOut(TaoAlphaSwapV2.SwapKind.Erc20ForWstTao, address(wstTao));
        s.tokenIn = NATIVE_TOKEN;
        uint256 out = _swapValue(s, AMOUNT);
        assertEq(out, NET);
        assertEq(wstTao.balanceOf(user), NET);
        assertEq(wstTao.balanceOf(address(v2)), FEE);

        s.tokenIn = address(mockWeth);
        assertEq(_swap(s), NET);

        mockRouter.setAmountOutToReturn(AMOUNT);
        s.tokenIn = address(tokenIn);
        assertEq(_swap(s), NET);
        assertEq(_staking().addStakeCalls(), 0);
    }

    function test_erc20ForWstTao_minAmount() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _wstOut(TaoAlphaSwapV2.SwapKind.Erc20ForWstTao, address(wstTao));
        s.tokenIn = NATIVE_TOKEN;
        s.minAmountOut = NET + 1;
        _expectRevert(s, AMOUNT, TaoAlphaSwapV2.TaoAlphaSwapV2__SwapAmountTooLow.selector);
    }

    function test_wstTaoForErc20_nativeWtaoAndToken() public {
        wstTao.mint(user, AMOUNT * 3);
        vm.expectCall(
            address(wstTao),
            abi.encodeWithSelector(IWstTao.redeem.selector, UNITS, address(v2), uint256(0), uint256(0)),
            3
        );
        TaoAlphaSwapV2.SwapInstructions memory s = _wstIn(TaoAlphaSwapV2.SwapKind.WstTaoForErc20, address(wstTao));
        s.tokenOut = NATIVE_TOKEN;
        uint256 before = user.balance;
        assertEq(_swap(s), NET);
        assertEq(user.balance - before, NET);

        s.tokenOut = address(mockWeth);
        uint256 wBefore = mockWeth.balanceOf(user);
        assertEq(_swap(s), NET);
        assertEq(mockWeth.balanceOf(user) - wBefore, NET);

        mockRouter.setAmountOutToReturn(ERC_GROSS);
        s.tokenOut = address(tokenOut);
        s.minAmountOut = ERC_NET;
        assertEq(_swap(s), ERC_NET);
        assertEq(tokenOut.balanceOf(address(v2)), ERC_FEE);
    }

    function test_wstTaoForErc20_reverts() public {
        wstTao.mint(user, AMOUNT + 1);
        TaoAlphaSwapV2.SwapInstructions memory s = _wstIn(TaoAlphaSwapV2.SwapKind.WstTaoForErc20, address(wstTao));
        s.tokenOut = address(0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s.tokenOut = NATIVE_TOKEN;
        s.amountIn = AMOUNT + 1;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidAmount.selector);

        s.amountIn = AMOUNT;
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
    }

    function test_erc20ForWstAlpha_usesDepositFromTao() public {
        vm.expectCall(
            address(alphaVault),
            AMOUNT,
            abi.encodeWithSelector(IWstAlpha.depositFromTao.selector, address(v2), UNITS, UNITS),
            3
        );
        TaoAlphaSwapV2.SwapInstructions memory s =
            _wstOut(TaoAlphaSwapV2.SwapKind.Erc20ForWstAlpha, address(alphaVault));
        s.tokenIn = NATIVE_TOKEN;
        s.minAlphaOut = UNITS;
        assertEq(_swapValue(s, AMOUNT), NET);
        assertEq(alphaVault.depositCalls(), 0);
        assertEq(_staking().addStakeCalls(), 0);
        assertEq(_staking().removeStakeCalls(), 0);

        s.tokenIn = address(mockWeth);
        assertEq(_swap(s), NET);

        mockRouter.setAmountOutToReturn(AMOUNT);
        s.tokenIn = address(tokenIn);
        assertEq(_swap(s), NET);
        assertEq(alphaVault.depositFromTaoCalls(), 3);
    }

    function test_wstAlphaForErc20_usesRedeemToTao() public {
        alphaVault.mint(user, AMOUNT * 3);
        vm.expectCall(
            address(alphaVault),
            abi.encodeWithSelector(IWstAlpha.redeemToTao.selector, UNITS, address(v2), uint256(0)),
            3
        );
        TaoAlphaSwapV2.SwapInstructions memory s = _wstIn(TaoAlphaSwapV2.SwapKind.WstAlphaForErc20, address(alphaVault));
        s.tokenOut = NATIVE_TOKEN;
        assertEq(_swap(s), NET);
        assertEq(alphaVault.redeemCalls(), 0);
        assertEq(_staking().removeStakeCalls(), 0);
        assertEq(_staking().addStakeCalls(), 0);

        s.tokenOut = address(mockWeth);
        assertEq(_swap(s), NET);

        mockRouter.setAmountOutToReturn(ERC_GROSS);
        s.tokenOut = address(tokenOut);
        s.minAmountOut = ERC_NET;
        assertEq(_swap(s), ERC_NET);
    }

    function test_wstAlphaForErc20_revertsOnValue() public {
        alphaVault.mint(user, AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _wstIn(TaoAlphaSwapV2.SwapKind.WstAlphaForErc20, address(alphaVault));
        s.tokenOut = NATIVE_TOKEN;
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
    }

    function test_alphaForWstAlpha_inKind() public {
        vm.expectCall(
            address(alphaVault), abi.encodeWithSelector(IWstAlpha.deposit.selector, ALPHA, address(v2), ALPHA)
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStakeFrom.selector,
                user,
                address(v2),
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                ALPHA
            )
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.approve.selector, address(alphaVault), uint256(NETUID), ALPHA)
        );
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.AlphaForWstAlpha);
        s.vault = address(alphaVault);
        s.amountIn = ALPHA;
        s.minUnitsOut = ALPHA;
        s.minAmountOut = NET;
        assertEq(_swap(s), NET);
        assertEq(alphaVault.balanceOf(user), NET);
        assertEq(alphaVault.balanceOf(address(v2)), FEE);
        assertEq(alphaVault.depositFromTaoCalls(), 0);
        assertEq(_staking().addStakeCalls(), 0);
        assertEq(_staking().removeStakeCalls(), 0);
    }

    function test_alphaForWstAlpha_reverts() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.AlphaForWstAlpha);
        s.vault = address(alphaVault);
        s.amountIn = ALPHA;
        s.minAmountOut = NET + 1;
        s.minUnitsOut = ALPHA;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__SwapAmountTooLow.selector);
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
    }

    function test_wstAlphaForAlpha_coldkeyZeroAndExplicit() public {
        // Fee is carved from wst shares before redeem so it stays claimable ERC-20; all alpha is delivered.
        uint256 redeemUnits = NET / UNIT;
        alphaVault.mint(user, AMOUNT * 2);
        vm.expectCall(
            address(alphaVault),
            abi.encodeWithSelector(IWstAlpha.redeem.selector, redeemUnits, CONTRACT_COLDKEY, redeemUnits)
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStake.selector,
                USER_COLDKEY,
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                redeemUnits
            )
        );
        TaoAlphaSwapV2.SwapInstructions memory s = _wstIn(TaoAlphaSwapV2.SwapKind.WstAlphaForAlpha, address(alphaVault));
        s.minAlphaOut = redeemUnits;
        s.minAmountOut = redeemUnits;
        assertEq(_swap(s), redeemUnits);
        assertEq(alphaVault.balanceOf(address(v2)), FEE);
        assertEq(alphaVault.redeemToTaoCalls(), 0);

        s.recipientColdkey = EXPLICIT_COLDKEY;
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStake.selector,
                EXPLICIT_COLDKEY,
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                redeemUnits
            )
        );
        assertEq(_swap(s), redeemUnits);
        assertEq(alphaVault.balanceOf(address(v2)), FEE * 2);
    }

    function test_wstAlphaForAlpha_reverts() public {
        uint256 redeemUnits = NET / UNIT;
        alphaVault.mint(user, AMOUNT + 1);
        TaoAlphaSwapV2.SwapInstructions memory s = _wstIn(TaoAlphaSwapV2.SwapKind.WstAlphaForAlpha, address(alphaVault));
        s.minAmountOut = redeemUnits + 1;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__SwapAmountTooLow.selector);

        s.amountIn = AMOUNT + 1;
        s.minAmountOut = 0;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidAmount.selector);

        s.amountIn = AMOUNT;
        _expectRevert(s, 1, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
    }

    function test_erc20_feesBalanceReceivedNotReported() public {
        mockRouter.setAmountOutToReturn(ERC_GROSS);
        mockRouter.setAmountOutToSend(ERC_GROSS / 2);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(NATIVE_TOKEN, address(tokenOut), AMOUNT, 0);
        uint256 received = ERC_GROSS / 2;
        uint256 net = received - (received * FEE_BPS) / 10_000;
        assertEq(_swapValue(s, AMOUNT), net);
        assertEq(tokenOut.balanceOf(user), net);
        assertEq(tokenOut.balanceOf(address(v2)), received - net);
    }

    function test_wstTao_feesMintedBalanceNotReportedUnits() public {
        wstTao.setExtraUnitsReported(UNITS);
        TaoAlphaSwapV2.SwapInstructions memory s = _wstOut(TaoAlphaSwapV2.SwapKind.Erc20ForWstTao, address(wstTao));
        s.tokenIn = NATIVE_TOKEN;
        assertEq(_swapValue(s, AMOUNT), NET);
        assertEq(wstTao.balanceOf(user), NET);
        assertEq(wstTao.balanceOf(address(v2)), FEE);
    }

    /// @dev 1_234_567 units at 100 bps: fee is 12_345_670_000_000 wei, so the net share balance is not a
    ///      multiple of 1e9. Swapping the full balance back must still work.
    function test_wstTao_netSharesStayUnitAligned_maxRoundTrip() public {
        uint256 units = 1_234_567;
        TaoAlphaSwapV2.SwapInstructions memory s = _wstOut(TaoAlphaSwapV2.SwapKind.Erc20ForWstTao, address(wstTao));
        s.tokenIn = NATIVE_TOKEN;
        s.amountIn = units * UNIT;
        _swapValue(s, units * UNIT);

        uint256 shares = wstTao.balanceOf(user);

        TaoAlphaSwapV2.SwapInstructions memory r = _wstIn(TaoAlphaSwapV2.SwapKind.WstTaoForErc20, address(wstTao));
        r.tokenOut = NATIVE_TOKEN;
        r.amountIn = shares;
        _swap(r);
        assertEq(wstTao.balanceOf(user), 0);
    }

    function test_wstAlphaForAlpha_revertsWhenCreditedStakeBelowMin() public {
        uint256 redeemUnits = NET / UNIT;
        alphaVault.mint(user, AMOUNT);
        alphaVault.setRedeemAlphaCredit(1);
        TaoAlphaSwapV2.SwapInstructions memory s = _wstIn(TaoAlphaSwapV2.SwapKind.WstAlphaForAlpha, address(alphaVault));
        s.minAlphaOut = redeemUnits;
        s.minAmountOut = 0;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__SwapAmountTooLow.selector);
    }

    function test_swap_emitsSwapped() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _wstOut(TaoAlphaSwapV2.SwapKind.Erc20ForWstTao, address(wstTao));
        s.tokenIn = NATIVE_TOKEN;
        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwapV2.Swapped(
            user,
            TaoAlphaSwapV2.SwapKind.Erc20ForWstTao,
            address(wstTao),
            NATIVE_TOKEN,
            address(wstTao),
            0,
            bytes32(0),
            AMOUNT,
            NET,
            FEE,
            0
        );
        _swapValue(s, AMOUNT);
    }

    /// @dev Sub-unit dust left on the router must not inflate `Swapped.fee` (bps fee only).
    function test_deliverWst_eventFeeExcludesSubUnitDust() public {
        uint256 dust = UNIT - 1;
        wstTao.setExtraWeiMinted(dust);
        TaoAlphaSwapV2.SwapInstructions memory s = _wstOut(TaoAlphaSwapV2.SwapKind.Erc20ForWstTao, address(wstTao));
        s.tokenIn = NATIVE_TOKEN;
        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwapV2.Swapped(
            user,
            TaoAlphaSwapV2.SwapKind.Erc20ForWstTao,
            address(wstTao),
            NATIVE_TOKEN,
            address(wstTao),
            0,
            bytes32(0),
            AMOUNT,
            NET,
            FEE,
            0
        );
        assertEq(_swapValue(s, AMOUNT), NET);
        assertEq(wstTao.balanceOf(user), NET);
        assertEq(wstTao.balanceOf(address(v2)), FEE + dust);
    }

    /// @dev Fields the kind does not use are zeroed, even when the caller passes junk in them.
    function test_swap_emitsSwapped_zeroesUnusedFields() public {
        address junk = makeAddr("junk");

        mockRouter.setAmountOutToReturn(ERC_GROSS);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(NATIVE_TOKEN, address(tokenOut), AMOUNT, ERC_NET);
        s.vault = junk;
        s.recipientColdkey = EXPLICIT_COLDKEY;
        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwapV2.Swapped(
            user,
            TaoAlphaSwapV2.SwapKind.Erc20ForErc20,
            address(0),
            NATIVE_TOKEN,
            address(tokenOut),
            0,
            bytes32(0),
            AMOUNT,
            ERC_NET,
            ERC_FEE,
            0
        );
        _swapValue(s, AMOUNT);

        uint256 stakeRao = NET / UNIT;
        s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForAlpha);
        s.tokenIn = NATIVE_TOKEN;
        s.tokenOut = junk;
        s.vault = junk;
        s.minAlphaOut = stakeRao;
        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwapV2.Swapped(
            user,
            TaoAlphaSwapV2.SwapKind.Erc20ForAlpha,
            address(0),
            NATIVE_TOKEN,
            address(0),
            NETUID,
            USER_COLDKEY,
            AMOUNT,
            stakeRao,
            FEE,
            0
        );
        _swapValue(s, AMOUNT);

        alphaVault.mint(user, AMOUNT);
        s = _wstIn(TaoAlphaSwapV2.SwapKind.WstAlphaForAlpha, address(alphaVault));
        s.tokenIn = junk;
        s.tokenOut = junk;
        s.minAmountOut = stakeRao;
        s.recipientColdkey = EXPLICIT_COLDKEY;
        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwapV2.Swapped(
            user,
            TaoAlphaSwapV2.SwapKind.WstAlphaForAlpha,
            address(alphaVault),
            address(alphaVault),
            address(0),
            NETUID,
            EXPLICIT_COLDKEY,
            AMOUNT,
            stakeRao,
            FEE,
            0
        );
        _swap(s);

        _staking().setRemoveStakeReleaseAmount(AMOUNT);
        _mockSubstrate(EXPLICIT_COLDKEY);
        s = _ix(TaoAlphaSwapV2.SwapKind.AlphaForErc20);
        s.tokenIn = junk;
        s.tokenOut = NATIVE_TOKEN;
        s.vault = junk;
        s.amountIn = ALPHA;
        s.delegatorHotkey = HOTKEY;
        s.minTaoOut = AMOUNT;
        s.recipientColdkey = EXPLICIT_COLDKEY;
        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwapV2.Swapped(
            user,
            TaoAlphaSwapV2.SwapKind.AlphaForErc20,
            address(0),
            address(0),
            NATIVE_TOKEN,
            NETUID,
            EXPLICIT_COLDKEY,
            ALPHA,
            NET,
            FEE,
            0
        );
        _swap(s);
    }

    function _erc20(
        address tokenIn_,
        address tokenOut_,
        uint256 amountIn_,
        uint256 minOut
    ) private view returns (TaoAlphaSwapV2.SwapInstructions memory s) {
        s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForErc20);
        s.tokenIn = tokenIn_;
        s.tokenOut = tokenOut_;
        s.amountIn = amountIn_;
        s.minAmountOut = minOut;
    }

    function _wstOut(
        TaoAlphaSwapV2.SwapKind kind,
        address vault
    ) private view returns (TaoAlphaSwapV2.SwapInstructions memory s) {
        s = _ix(kind);
        s.vault = vault;
        s.minUnitsOut = UNITS;
        s.minAmountOut = NET;
    }

    function _wstIn(
        TaoAlphaSwapV2.SwapKind kind,
        address vault
    ) private view returns (TaoAlphaSwapV2.SwapInstructions memory s) {
        s = _ix(kind);
        s.vault = vault;
        s.amountIn = AMOUNT;
        s.minAmountOut = NET;
    }

    function _mockSubstrate(
        bytes32 coldkey
    ) private {
        vm.mockCall(
            ISUBTENSOR_BALANCE_TRANSFER_ADDRESS,
            abi.encodeWithSelector(ISubtensorBalanceTransfer.transfer.selector, coldkey),
            ""
        );
    }
}

contract SwapCaller {
    function approve(
        address token,
        address spender
    ) external {
        IERC20(token).approve(spender, type(uint256).max);
    }

    function swap(
        TaoAlphaSwapV2 router,
        TaoAlphaSwapV2.SwapInstructions calldata s
    ) external payable {
        router.swap{value: msg.value}(s);
    }
}
