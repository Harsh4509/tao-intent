// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TaoAlphaSwap} from "../../src/contracts/TaoAlphaSwap.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SubtensorStakingLib} from "../../src/libraries/SubtensorStakingLib.sol";
import {IStakingPrecompile, ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {MockStakingPrecompile} from "../utils/MockStakingPrecompile.sol";
import {BaseTaoAlphaSwapTest} from "../utils/BaseTaoAlphaSwapTest.sol";
import {ISubtensorBalanceTransfer} from "../../src/interfaces/external/ISubtensorBalanceTransfer.sol";

contract TaoAlphaSwapIntegrationTest is BaseTaoAlphaSwapTest {
    // ============================================================================
    // -------------------- swapAlphaForErc20 — success paths ---------------------
    // ============================================================================

    function test_swapAlphaForErc20_success_with_router() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);

        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStakeFrom.selector,
                user,
                address(alphaSwap),
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                ALPHA_AMOUNT
            )
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.removeStake.selector, HOTKEY, ALPHA_AMOUNT, uint256(NETUID))
        );

        vm.prank(user);
        uint256 amountOut = alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(tokenOut),
            QUOTED_TAO_WEI,
            TOKEN_OUT_AMOUNT,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );

        assertEq(amountOut, TOKEN_OUT_AMOUNT);
        assertEq(tokenOut.balanceOf(user), TOKEN_OUT_AMOUNT);
    }

    function test_swapAlphaForErc20_success_wtao_out() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);

        uint256 wtaoBefore = mockWeth.balanceOf(user);

        vm.prank(user);
        uint256 amountOut = alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(mockWeth),
            QUOTED_TAO_WEI,
            QUOTED_TAO_WEI,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );

        assertEq(amountOut, QUOTED_TAO_WEI);
        assertEq(mockWeth.balanceOf(user) - wtaoBefore, QUOTED_TAO_WEI);
    }

    function test_swapAlphaForErc20_native_out_success() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);

        uint256 userBalBefore = user.balance;

        vm.prank(user);
        uint256 amountOut = alphaSwap.swapAlphaForErc20(
            NETUID, HOTKEY, ALPHA_AMOUNT, NATIVE_TOKEN, QUOTED_TAO_WEI, QUOTED_TAO_WEI, POOL_FEE, deadline, MAX_FEE_BPS
        );

        assertEq(amountOut, QUOTED_TAO_WEI);
        assertEq(user.balance - userBalBefore, QUOTED_TAO_WEI);
    }

    // ============================================================================
    // -------------------- swapAlphaForErc20 — slippage / surplus ----------------
    // ============================================================================

    function test_swapAlphaForErc20_revert_min_token_out_too_high() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__SwapAmountTooLow.selector);
        alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(tokenOut),
            QUOTED_TAO_WEI,
            TOKEN_OUT_AMOUNT + 1,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
    }

    function test_swapAlphaForErc20_revert_min_token_out_native_out_too_high() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__SwapAmountTooLow.selector);
        alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            NATIVE_TOKEN,
            QUOTED_TAO_WEI,
            QUOTED_TAO_WEI + 1,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
    }

    function test_swapAlphaForErc20_revert_min_token_out_wtao_out_too_high() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__SwapAmountTooLow.selector);
        alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(mockWeth),
            QUOTED_TAO_WEI,
            QUOTED_TAO_WEI + 1,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
    }

    function test_swapAlphaForErc20_revert_min_token_out_native_out_with_fee() public {
        _setFeeBps(FEE_BPS);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);

        uint256 expectedNet = QUOTED_TAO_WEI - (QUOTED_TAO_WEI * FEE_BPS) / 10_000;

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__SwapAmountTooLow.selector);
        alphaSwap.swapAlphaForErc20(
            NETUID, HOTKEY, ALPHA_AMOUNT, NATIVE_TOKEN, QUOTED_TAO_WEI, expectedNet + 1, POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapAlphaForErc20_revert_min_token_out_wtao_out_with_fee() public {
        _setFeeBps(FEE_BPS);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);

        uint256 expectedNet = QUOTED_TAO_WEI - (QUOTED_TAO_WEI * FEE_BPS) / 10_000;

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__SwapAmountTooLow.selector);
        alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(mockWeth),
            QUOTED_TAO_WEI,
            expectedNet + 1,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
    }

    function test_swapAlphaForErc20_revert_insufficient_native_for_wrap() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(ALPHA_AMOUNT - 1);

        vm.prank(user);
        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__LowerThanExpectedTaoAfterUnstake.selector);
        alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(tokenOut),
            QUOTED_TAO_WEI,
            TOKEN_OUT_AMOUNT,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
    }

    function test_swapAlphaForErc20_swaps_full_unstake_proceeds_not_quoted_minimum() public {
        uint256 releasedTao = QUOTED_TAO_WEI * 2;
        uint256 quotedMinimum = QUOTED_TAO_WEI;
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(releasedTao);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);

        uint256 routerWethBefore = mockWeth.balanceOf(address(mockRouter));

        vm.prank(user);
        alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(tokenOut),
            quotedMinimum,
            TOKEN_OUT_AMOUNT,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );

        assertEq(mockWeth.balanceOf(address(mockRouter)) - routerWethBefore, releasedTao);
    }

    // ============================================================================
    // -------------------- swapAlphaForErc20 — events ---------------------------
    // ============================================================================

    function test_swapAlphaForErc20_emits_event() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);

        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwap.AlphaSwappedForErc20(user, NETUID, HOTKEY, address(tokenOut), ALPHA_AMOUNT, TOKEN_OUT_AMOUNT);

        vm.prank(user);
        alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(tokenOut),
            QUOTED_TAO_WEI,
            TOKEN_OUT_AMOUNT,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
    }

    // ============================================================================
    // -------------------- swapAlphaForErc20 — fees ------------------------------
    // ============================================================================

    function test_swapAlphaForErc20_with_fee_deducts_from_output() public {
        _setFeeBps(FEE_BPS);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);

        uint256 expectedFee = (TOKEN_OUT_AMOUNT * FEE_BPS) / 10_000;
        uint256 expectedNet = TOKEN_OUT_AMOUNT - expectedFee;

        vm.prank(user);
        uint256 amountOut = alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(tokenOut),
            QUOTED_TAO_WEI,
            expectedNet,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );

        assertEq(amountOut, expectedNet);
        assertEq(tokenOut.balanceOf(user), expectedNet);
        assertEq(tokenOut.balanceOf(address(alphaSwap)), expectedFee);
    }

    function test_swapAlphaForErc20_with_fee_wtao_out() public {
        _setFeeBps(FEE_BPS);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);

        uint256 expectedFee = (QUOTED_TAO_WEI * FEE_BPS) / 10_000;
        uint256 expectedNet = QUOTED_TAO_WEI - expectedFee;

        vm.prank(user);
        uint256 amountOut = alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(mockWeth),
            QUOTED_TAO_WEI,
            expectedNet,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );

        assertEq(amountOut, expectedNet);
        assertEq(mockWeth.balanceOf(address(alphaSwap)), expectedFee);
    }

    function test_swapAlphaForErc20_native_out_with_fee() public {
        _setFeeBps(FEE_BPS);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);

        uint256 expectedFee = (QUOTED_TAO_WEI * FEE_BPS) / 10_000;
        uint256 expectedNet = QUOTED_TAO_WEI - expectedFee;
        uint256 userBalBefore = user.balance;
        uint256 contractBalBefore = address(alphaSwap).balance;

        vm.prank(user);
        uint256 amountOut = alphaSwap.swapAlphaForErc20(
            NETUID, HOTKEY, ALPHA_AMOUNT, NATIVE_TOKEN, QUOTED_TAO_WEI, expectedNet, POOL_FEE, deadline, MAX_FEE_BPS
        );

        assertEq(amountOut, expectedNet);
        assertEq(user.balance - userBalBefore, expectedNet);
        assertEq(address(alphaSwap).balance - contractBalBefore, expectedFee);
    }

    function test_swapAlphaForErc20_honors_min_token_out_with_fee() public {
        _setFeeBps(1000);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);

        uint256 expectedNet = TOKEN_OUT_AMOUNT - (TOKEN_OUT_AMOUNT * 1000) / 10_000;

        vm.prank(user);
        uint256 amountOut = alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(tokenOut),
            QUOTED_TAO_WEI,
            expectedNet,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );

        assertEq(amountOut, expectedNet);
    }

    function test_swapAlphaForErc20_revert_min_token_out_with_fee() public {
        _setFeeBps(1000);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);

        uint256 expectedNet = TOKEN_OUT_AMOUNT - (TOKEN_OUT_AMOUNT * 1000) / 10_000;

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__SwapAmountTooLow.selector);
        alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(tokenOut),
            QUOTED_TAO_WEI,
            expectedNet + 1,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
    }

    // ============================================================================
    // -------------------- swapErc20ForAlpha — success paths ---------------------
    // ============================================================================

    function test_swapErc20ForAlpha_success_with_explicit_coldkey() public {
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);

        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.addStake.selector, HOTKEY, STAKE_RAO_EXPECTED, uint256(NETUID))
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStake.selector,
                EXPLICIT_COLDKEY,
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                STAKE_RAO_EXPECTED
            )
        );

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        uint256 alphaReceived = alphaSwap.swapErc20ForAlpha(
            address(tokenIn),
            SWAP_AMOUNT_IN,
            NETUID,
            EXPLICIT_COLDKEY,
            STAKE_RAO_EXPECTED,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();

        assertEq(alphaReceived, STAKE_RAO_EXPECTED);
    }

    function test_swapErc20ForAlpha_success_default_coldkey_from_user() public {
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);

        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStake.selector,
                USER_COLDKEY,
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                STAKE_RAO_EXPECTED
            )
        );

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        uint256 alphaReceived = alphaSwap.swapErc20ForAlpha(
            address(tokenIn), SWAP_AMOUNT_IN, NETUID, bytes32(0), STAKE_RAO_EXPECTED, POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();

        assertEq(alphaReceived, STAKE_RAO_EXPECTED);
    }

    function test_swapErc20ForAlpha_success_direct_wtao_input() public {
        vm.startPrank(user);
        mockWeth.approve(address(alphaSwap), STAKE_NATIVE_WEI);
        uint256 alphaReceived = alphaSwap.swapErc20ForAlpha(
            address(mockWeth),
            STAKE_NATIVE_WEI,
            NETUID,
            EXPLICIT_COLDKEY,
            STAKE_RAO_EXPECTED,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();

        assertEq(alphaReceived, STAKE_RAO_EXPECTED);
    }

    function test_swapErc20ForAlpha_native_in_success() public {
        vm.deal(user, STAKE_NATIVE_WEI);

        vm.prank(user);
        uint256 alphaReceived = alphaSwap.swapErc20ForAlpha{value: STAKE_NATIVE_WEI}(
            NATIVE_TOKEN,
            STAKE_NATIVE_WEI,
            NETUID,
            EXPLICIT_COLDKEY,
            STAKE_RAO_EXPECTED,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );

        assertEq(alphaReceived, STAKE_RAO_EXPECTED);
    }

    // ============================================================================
    // -------------------- swapErc20ForAlpha — staking failures ------------------
    // ============================================================================

    function test_swapErc20ForAlpha_revert_min_alpha_out_too_high() public {
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__InvalidAmount.selector);
        alphaSwap.swapErc20ForAlpha(
            address(tokenIn),
            SWAP_AMOUNT_IN,
            NETUID,
            EXPLICIT_COLDKEY,
            STAKE_RAO_EXPECTED + 1,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForAlpha_revert_sub_rao_dust_amount() public {
        uint256 dustWtao = 1e9 - 1;

        vm.startPrank(user);
        mockWeth.approve(address(alphaSwap), dustWtao);
        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__InvalidAmount.selector);
        alphaSwap.swapErc20ForAlpha(
            address(mockWeth), dustWtao, NETUID, EXPLICIT_COLDKEY, 0, POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForAlpha_revert_no_alpha_credit() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setStakeCreditBps(0);
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__InvalidAmount.selector);
        alphaSwap.swapErc20ForAlpha(
            address(tokenIn),
            SWAP_AMOUNT_IN,
            NETUID,
            EXPLICIT_COLDKEY,
            STAKE_RAO_EXPECTED,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    // ============================================================================
    // -------------------- swapErc20ForAlpha — events ----------------------------
    // ============================================================================

    function test_swapErc20ForAlpha_emits_event() public {
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);

        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwap.Erc20SwappedForAlpha(
            user, address(tokenIn), NETUID, EXPLICIT_COLDKEY, SWAP_AMOUNT_IN, STAKE_RAO_EXPECTED
        );

        alphaSwap.swapErc20ForAlpha(
            address(tokenIn),
            SWAP_AMOUNT_IN,
            NETUID,
            EXPLICIT_COLDKEY,
            STAKE_RAO_EXPECTED,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    // ============================================================================
    // -------------------- swapErc20ForAlpha — fees ------------------------------
    // ============================================================================

    function test_swapErc20ForAlpha_with_fee_deducts_from_input() public {
        _setFeeBps(FEE_BPS);
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);

        uint256 expectedFee = (SWAP_AMOUNT_IN * FEE_BPS) / 10_000;

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        alphaSwap.swapErc20ForAlpha(
            address(tokenIn),
            SWAP_AMOUNT_IN,
            NETUID,
            EXPLICIT_COLDKEY,
            STAKE_RAO_EXPECTED,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();

        assertEq(tokenIn.balanceOf(address(alphaSwap)), expectedFee);
    }

    function test_swapErc20ForAlpha_with_fee_wtao_input() public {
        _setFeeBps(FEE_BPS);

        uint256 expectedFee = (STAKE_NATIVE_WEI * FEE_BPS) / 10_000;
        uint256 swapAmount = STAKE_NATIVE_WEI - expectedFee;
        uint256 minAlphaOut = swapAmount / 1e9;

        vm.startPrank(user);
        mockWeth.approve(address(alphaSwap), STAKE_NATIVE_WEI);
        alphaSwap.swapErc20ForAlpha(
            address(mockWeth), STAKE_NATIVE_WEI, NETUID, EXPLICIT_COLDKEY, minAlphaOut, POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();

        assertEq(mockWeth.balanceOf(address(alphaSwap)), expectedFee);
    }

    function test_swapErc20ForAlpha_native_in_with_fee() public {
        _setFeeBps(FEE_BPS);
        vm.deal(user, STAKE_NATIVE_WEI);

        uint256 expectedFee = (STAKE_NATIVE_WEI * FEE_BPS) / 10_000;
        uint256 stakeAmount = STAKE_NATIVE_WEI - expectedFee;
        uint256 minAlphaOut = stakeAmount / 1e9;

        uint256 contractBalBefore = address(alphaSwap).balance;
        uint256 wethBalBefore = mockWeth.balanceOf(address(alphaSwap));

        vm.prank(user);
        alphaSwap.swapErc20ForAlpha{value: STAKE_NATIVE_WEI}(
            NATIVE_TOKEN, STAKE_NATIVE_WEI, NETUID, EXPLICIT_COLDKEY, minAlphaOut, POOL_FEE, deadline, MAX_FEE_BPS
        );

        assertEq(mockWeth.balanceOf(address(alphaSwap)), wethBalBefore);
        assertGe(address(alphaSwap).balance - contractBalBefore, expectedFee);
    }

    // ============================================================================
    // -------------------- claimFee — full flow ---------------------------------
    // ============================================================================

    function test_claimFee_transfers_accumulated_fees() public {
        address receiver = makeAddr("receiver");
        _setFeeBps(FEE_BPS);

        vm.prank(admin);
        alphaSwap.grantRole(FEE_CLAIMER_ROLE, feeClaimer);

        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);

        vm.prank(user);
        alphaSwap.swapAlphaForErc20(
            NETUID, HOTKEY, ALPHA_AMOUNT, address(tokenOut), QUOTED_TAO_WEI, 0, POOL_FEE, deadline, MAX_FEE_BPS
        );

        uint256 feeAmount = tokenOut.balanceOf(address(alphaSwap));
        address[] memory tokens = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        tokens[0] = address(tokenOut);
        amounts[0] = feeAmount;

        vm.prank(feeClaimer);
        alphaSwap.claimFee(tokens, amounts, receiver);

        assertEq(tokenOut.balanceOf(receiver), feeAmount);
        assertEq(tokenOut.balanceOf(address(alphaSwap)), 0);
    }

    function test_claimFee_transfers_accumulated_native_fees() public {
        address receiver = makeAddr("receiver");
        _setFeeBps(FEE_BPS);

        vm.prank(admin);
        alphaSwap.grantRole(FEE_CLAIMER_ROLE, feeClaimer);

        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);

        vm.prank(user);
        alphaSwap.swapAlphaForErc20(
            NETUID, HOTKEY, ALPHA_AMOUNT, NATIVE_TOKEN, QUOTED_TAO_WEI, 0, POOL_FEE, deadline, MAX_FEE_BPS
        );

        uint256 feeAmount = (QUOTED_TAO_WEI * FEE_BPS) / 10_000;
        address[] memory tokens = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        tokens[0] = NATIVE_TOKEN;
        amounts[0] = feeAmount;

        uint256 receiverBalBefore = receiver.balance;

        vm.prank(feeClaimer);
        alphaSwap.claimFee(tokens, amounts, receiver);

        assertEq(receiver.balance - receiverBalBefore, feeAmount);
        assertEq(address(alphaSwap).balance, 0);
    }

    function test_multi_token_fees_balances_and_claim() public {
        address receiver = makeAddr("receiver");
        _setFeeBps(FEE_BPS);

        vm.prank(admin);
        alphaSwap.grantRole(FEE_CLAIMER_ROLE, feeClaimer);

        MultiTokenFeeExpectations memory exp = _multiTokenFeeExpectations();
        exp.tokenExtra = new ERC20Mock();
        exp.tokenThird = new ERC20Mock();
        exp.tokenExtra.mint(address(mockRouter), 10_000);
        exp.tokenThird.mint(user, 10_000);
        _runMultiTokenFeeSwaps(exp);
        address[] memory tokens = _multiTokenFeeTokens(exp);

        uint256[] memory balances = alphaSwap.getBalances(tokens);
        assertEq(balances[0], exp.feeNativeOut + exp.feeNativeIn + exp.expectedNativeDust);
        assertEq(balances[1], exp.feeTokenOut);
        assertEq(balances[2], exp.feeTokenExtra);
        assertEq(balances[3], exp.feeTokenThird);
        assertEq(balances[4], exp.feeTokenIn);
        assertEq(balances[5], exp.feeWtaoOut + exp.feeWtaoIn);

        uint256[] memory amounts = new uint256[](6);
        amounts[0] = exp.feeNativeOut + exp.feeNativeIn;
        amounts[1] = exp.feeTokenOut;
        amounts[2] = exp.feeTokenExtra;
        amounts[3] = exp.feeTokenThird;
        amounts[4] = exp.feeTokenIn;
        amounts[5] = exp.feeWtaoOut + exp.feeWtaoIn;

        uint256 receiverNativeBefore = receiver.balance;

        vm.prank(feeClaimer);
        alphaSwap.claimFee(tokens, amounts, receiver);

        assertEq(receiver.balance - receiverNativeBefore, exp.feeNativeOut + exp.feeNativeIn);
        assertEq(tokenOut.balanceOf(receiver), exp.feeTokenOut);
        assertEq(exp.tokenExtra.balanceOf(receiver), exp.feeTokenExtra);
        assertEq(exp.tokenThird.balanceOf(receiver), exp.feeTokenThird);
        assertEq(tokenIn.balanceOf(receiver), exp.feeTokenIn);
        assertEq(mockWeth.balanceOf(receiver), exp.feeWtaoOut + exp.feeWtaoIn);

        uint256[] memory balancesAfter = alphaSwap.getBalances(tokens);
        assertEq(balancesAfter[0], exp.expectedNativeDust);
        assertEq(balancesAfter[1], 0);
        assertEq(balancesAfter[2], 0);
        assertEq(balancesAfter[3], 0);
        assertEq(balancesAfter[4], 0);
        assertEq(balancesAfter[5], 0);
    }

    struct MultiTokenFeeExpectations {
        ERC20Mock tokenExtra;
        ERC20Mock tokenThird;
        uint256 feeNativeOut;
        uint256 feeNativeIn;
        uint256 feeTokenOut;
        uint256 feeTokenIn;
        uint256 feeTokenExtra;
        uint256 feeTokenThird;
        uint256 feeWtaoOut;
        uint256 feeWtaoIn;
        uint256 expectedNativeDust;
    }

    function _multiTokenFeeTokens(
        MultiTokenFeeExpectations memory exp
    ) private view returns (address[] memory tokens) {
        tokens = new address[](6);
        tokens[0] = NATIVE_TOKEN;
        tokens[1] = address(tokenOut);
        tokens[2] = address(exp.tokenExtra);
        tokens[3] = address(exp.tokenThird);
        tokens[4] = address(tokenIn);
        tokens[5] = address(mockWeth);
    }

    function _multiTokenFeeExpectations() private pure returns (MultiTokenFeeExpectations memory exp) {
        exp.feeTokenOut = _feeBps(800);
        exp.feeTokenIn = _feeBps(2400);
        exp.feeNativeOut = _feeBps(3200);
        exp.feeWtaoIn = _feeBps(5 * 1e9 + 222);
        exp.feeTokenExtra = _feeBps(650);
        exp.feeTokenThird = _feeBps(1800);
        exp.feeWtaoOut = _feeBps(4000);
        exp.feeNativeIn = _feeBps(6 * 1e9 + 444);
        // Mock addStake does not consume native; unwrap / native-in paths leave this dust on the contract.
        exp.expectedNativeDust =
            (3 * 1e9 + 111) + (5 * 1e9 + 222 - exp.feeWtaoIn) + (4 * 1e9 + 333) + (6 * 1e9 + 444 - exp.feeNativeIn);
    }

    function _runMultiTokenFeeSwaps(
        MultiTokenFeeExpectations memory exp
    ) private {
        vm.startPrank(user);

        _multiTokenFeeSwapAlphaForErc20(1200, 1500, 800, address(tokenOut));
        _multiTokenFeeSwapErc20ForAlpha(address(tokenIn), 2400, 3 * 1e9 + 111);
        _multiTokenFeeSwapAlphaForErc20(2100, 3200, 0, NATIVE_TOKEN);
        _multiTokenFeeSwapWtaoForAlpha(5 * 1e9 + 222, exp.feeWtaoIn);
        _multiTokenFeeSwapAlphaForErc20(950, 1100, 650, address(exp.tokenExtra));
        _multiTokenFeeSwapErc20ForAlpha(address(exp.tokenThird), 1800, 4 * 1e9 + 333);
        _multiTokenFeeSwapAlphaForErc20(2500, 4000, 0, address(mockWeth));
        _multiTokenFeeSwapNativeForAlpha(6 * 1e9 + 444, exp.feeNativeIn);

        vm.stopPrank();
    }

    function _multiTokenFeeSwapAlphaForErc20(
        uint256 alphaAmount,
        uint256 quotedTaoWei,
        uint256 routerOut,
        address tokenOut_
    ) private {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(quotedTaoWei);
        if (routerOut != 0) {
            mockRouter.setAmountOutToReturn(routerOut);
        }
        alphaSwap.swapAlphaForErc20(
            NETUID, HOTKEY, alphaAmount, tokenOut_, quotedTaoWei, 0, POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function _multiTokenFeeSwapErc20ForAlpha(
        address tokenIn_,
        uint256 amountIn,
        uint256 stakeWei
    ) private {
        mockRouter.setAmountOutToReturn(stakeWei);
        IERC20(tokenIn_).approve(address(alphaSwap), amountIn);
        alphaSwap.swapErc20ForAlpha(
            tokenIn_, amountIn, NETUID, EXPLICIT_COLDKEY, stakeWei / 1e9, POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function _multiTokenFeeSwapWtaoForAlpha(
        uint256 wtaoInAmount,
        uint256 feeWtaoIn
    ) private {
        mockWeth.approve(address(alphaSwap), wtaoInAmount);
        alphaSwap.swapErc20ForAlpha(
            address(mockWeth),
            wtaoInAmount,
            NETUID,
            EXPLICIT_COLDKEY,
            (wtaoInAmount - feeWtaoIn) / 1e9,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
    }

    function _multiTokenFeeSwapNativeForAlpha(
        uint256 nativeInAmount,
        uint256 feeNativeIn
    ) private {
        vm.deal(user, nativeInAmount);
        alphaSwap.swapErc20ForAlpha{value: nativeInAmount}(
            NATIVE_TOKEN,
            nativeInAmount,
            NETUID,
            EXPLICIT_COLDKEY,
            (nativeInAmount - feeNativeIn) / 1e9,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
    }

    function _feeBps(
        uint256 amount
    ) private pure returns (uint256) {
        return (amount * FEE_BPS) / 10_000;
    }

    // ============================================================================
    // -------------------- Admin — pause/unpause --------------------------------
    // ============================================================================

    function test_unpause_restores_swaps() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);

        vm.startPrank(admin);
        alphaSwap.pause();
        alphaSwap.unpause();
        vm.stopPrank();

        vm.prank(user);
        uint256 amountOut = alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(tokenOut),
            QUOTED_TAO_WEI,
            TOKEN_OUT_AMOUNT,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        assertEq(amountOut, TOKEN_OUT_AMOUNT);
    }

    // ============================================================================
    // -------------------- Precompile failure paths ------------------------------
    // ============================================================================

    function test_swapAlphaForErc20_revert_transferStakeFrom_fails() public {
        vm.mockCallRevert(ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.transferStakeFrom.selector), "");

        vm.prank(user);
        vm.expectRevert();
        alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(tokenOut),
            QUOTED_TAO_WEI,
            TOKEN_OUT_AMOUNT,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
    }

    function test_swapAlphaForErc20_revert_removeStake_fails() public {
        vm.mockCall(ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.transferStakeFrom.selector), "");
        vm.mockCallRevert(ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.removeStake.selector), "");

        vm.prank(user);
        vm.expectRevert();
        alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(tokenOut),
            QUOTED_TAO_WEI,
            TOKEN_OUT_AMOUNT,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
    }

    function test_swapErc20ForAlpha_revert_addStake_fails() public {
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);
        vm.mockCallRevert(ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.addStake.selector), "");

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert();
        alphaSwap.swapErc20ForAlpha(
            address(tokenIn),
            SWAP_AMOUNT_IN,
            NETUID,
            EXPLICIT_COLDKEY,
            STAKE_RAO_EXPECTED,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForAlpha_revert_transferStake_fails() public {
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);
        vm.mockCallRevert(ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.transferStake.selector), "");

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert();
        alphaSwap.swapErc20ForAlpha(
            address(tokenIn),
            SWAP_AMOUNT_IN,
            NETUID,
            EXPLICIT_COLDKEY,
            STAKE_RAO_EXPECTED,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForAlpha_revert_address_mapping_fails() public {
        vm.mockCallRevert(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, user),
            ""
        );

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert();
        alphaSwap.swapErc20ForAlpha(
            address(tokenIn), SWAP_AMOUNT_IN, NETUID, bytes32(0), STAKE_RAO_EXPECTED, POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    // ============================================================================
    // -------------------- Native transfer failure -------------------------------
    // ============================================================================

    function test_swapAlphaForErc20_native_out_revert_transfer_failed() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);

        NativeRejecter rejecter = new NativeRejecter();

        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(rejecter)),
            abi.encode(USER_COLDKEY)
        );

        vm.prank(address(rejecter));
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__TransferFailed.selector);
        alphaSwap.swapAlphaForErc20(
            NETUID, HOTKEY, ALPHA_AMOUNT, NATIVE_TOKEN, QUOTED_TAO_WEI, QUOTED_TAO_WEI, POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    // ============================================================================
    // -------------------- swapErc20ForErc20 — proxy routes ----------------------
    // ============================================================================

    function test_swapErc20ForErc20_usdc_to_wtao_with_proxy_fee() public {
        _setProxyFeeBps(PROXY_FEE_BPS);
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);
        uint256 expectedFee = (STAKE_NATIVE_WEI * PROXY_FEE_BPS) / 10_000;
        uint256 expectedOut = STAKE_NATIVE_WEI - expectedFee;

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        uint256 wtaoBefore = mockWeth.balanceOf(user);
        uint256 amountOut = alphaSwap.swapErc20ForErc20(
            address(tokenIn), address(mockWeth), SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();

        assertEq(amountOut, expectedOut);
        assertEq(mockWeth.balanceOf(user) - wtaoBefore, expectedOut);
        assertEq(mockWeth.balanceOf(address(alphaSwap)), expectedFee);
    }

    function test_swapErc20ForErc20_emits_zero_coldkey_when_unused() public {
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);

        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwap.Erc20SwappedForErc20(
            user, address(tokenIn), address(mockWeth), bytes32(0), SWAP_AMOUNT_IN, STAKE_NATIVE_WEI
        );

        alphaSwap.swapErc20ForErc20(
            address(tokenIn), address(mockWeth), SWAP_AMOUNT_IN, 0, EXPLICIT_COLDKEY, POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForErc20_emits_coldkey_when_native_out_to_substrate() public {
        _mockBalanceTransfer(EXPLICIT_COLDKEY);

        vm.startPrank(user);
        mockWeth.approve(address(alphaSwap), STAKE_NATIVE_WEI);

        vm.expectEmit(true, true, true, true);
        emit TaoAlphaSwap.Erc20SwappedForErc20(
            user, address(mockWeth), NATIVE_TOKEN, EXPLICIT_COLDKEY, STAKE_NATIVE_WEI, STAKE_NATIVE_WEI
        );

        alphaSwap.swapErc20ForErc20(
            address(mockWeth),
            NATIVE_TOKEN,
            STAKE_NATIVE_WEI,
            STAKE_NATIVE_WEI,
            EXPLICIT_COLDKEY,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForErc20_wtao_to_usdc_with_proxy_fee() public {
        _setProxyFeeBps(PROXY_FEE_BPS);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);
        uint256 expectedFee = (TOKEN_OUT_AMOUNT * PROXY_FEE_BPS) / 10_000;
        uint256 expectedOut = TOKEN_OUT_AMOUNT - expectedFee;

        vm.startPrank(user);
        mockWeth.approve(address(alphaSwap), STAKE_NATIVE_WEI);
        uint256 usdcBefore = tokenOut.balanceOf(user);
        uint256 amountOut = alphaSwap.swapErc20ForErc20(
            address(mockWeth),
            address(tokenOut),
            STAKE_NATIVE_WEI,
            expectedOut,
            bytes32(0),
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();

        assertEq(amountOut, expectedOut);
        assertEq(tokenOut.balanceOf(user) - usdcBefore, expectedOut);
    }

    function test_swapErc20ForErc20_native_to_usdc_with_proxy_fee() public {
        _setProxyFeeBps(PROXY_FEE_BPS);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);
        uint256 expectedFee = (TOKEN_OUT_AMOUNT * PROXY_FEE_BPS) / 10_000;
        uint256 expectedOut = TOKEN_OUT_AMOUNT - expectedFee;

        vm.deal(user, STAKE_NATIVE_WEI);
        vm.startPrank(user);
        uint256 usdcBefore = tokenOut.balanceOf(user);
        uint256 amountOut = alphaSwap.swapErc20ForErc20{value: STAKE_NATIVE_WEI}(
            NATIVE_TOKEN, address(tokenOut), STAKE_NATIVE_WEI, expectedOut, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();

        assertEq(amountOut, expectedOut);
        assertEq(tokenOut.balanceOf(user) - usdcBefore, expectedOut);
    }

    function test_swapErc20ForErc20_usdc_to_evm_native_with_proxy_fee() public {
        _setProxyFeeBps(PROXY_FEE_BPS);
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);
        uint256 expectedFee = (STAKE_NATIVE_WEI * PROXY_FEE_BPS) / 10_000;
        uint256 expectedOut = STAKE_NATIVE_WEI - expectedFee;

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        uint256 nativeBefore = user.balance;
        uint256 amountOut = alphaSwap.swapErc20ForErc20(
            address(tokenIn), NATIVE_TOKEN, SWAP_AMOUNT_IN, expectedOut, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();

        assertEq(amountOut, expectedOut);
        assertEq(user.balance - nativeBefore, expectedOut);
    }

    function test_swapErc20ForErc20_usdc_to_substrate_with_proxy_fee() public {
        _setProxyFeeBps(PROXY_FEE_BPS);
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);
        uint256 expectedFee = (STAKE_NATIVE_WEI * PROXY_FEE_BPS) / 10_000;
        uint256 expectedOut = STAKE_NATIVE_WEI - expectedFee;

        _mockBalanceTransfer(EXPLICIT_COLDKEY);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        uint256 amountOut = alphaSwap.swapErc20ForErc20(
            address(tokenIn),
            NATIVE_TOKEN,
            SWAP_AMOUNT_IN,
            expectedOut,
            EXPLICIT_COLDKEY,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();

        assertEq(amountOut, expectedOut);
    }

    function test_swapErc20ForErc20_wtao_to_substrate_with_proxy_fee() public {
        _setProxyFeeBps(PROXY_FEE_BPS);
        uint256 expectedFee = (STAKE_NATIVE_WEI * PROXY_FEE_BPS) / 10_000;
        uint256 expectedOut = STAKE_NATIVE_WEI - expectedFee;

        _mockBalanceTransfer(EXPLICIT_COLDKEY);

        vm.startPrank(user);
        mockWeth.approve(address(alphaSwap), STAKE_NATIVE_WEI);
        uint256 amountOut = alphaSwap.swapErc20ForErc20(
            address(mockWeth),
            NATIVE_TOKEN,
            STAKE_NATIVE_WEI,
            expectedOut,
            EXPLICIT_COLDKEY,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();

        assertEq(amountOut, expectedOut);
    }

    function test_swapErc20ForErc20_revert_min_out_with_proxy_fee() public {
        _setProxyFeeBps(PROXY_FEE_BPS);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);
        uint256 expectedFee = (TOKEN_OUT_AMOUNT * PROXY_FEE_BPS) / 10_000;
        uint256 expectedOut = TOKEN_OUT_AMOUNT - expectedFee;

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__SwapAmountTooLow.selector);
        alphaSwap.swapErc20ForErc20(
            address(tokenIn),
            address(mockWeth),
            SWAP_AMOUNT_IN,
            expectedOut + 1,
            bytes32(0),
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForErc20_revert_zero_native_gross_from_swap() public {
        mockRouter.setAmountOutToReturn(0);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidAmount.selector);
        alphaSwap.swapErc20ForErc20(
            address(tokenIn), NATIVE_TOKEN, SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForErc20_revert_min_native_out_too_high() public {
        _setProxyFeeBps(PROXY_FEE_BPS);
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);
        uint256 expectedFee = (STAKE_NATIVE_WEI * PROXY_FEE_BPS) / 10_000;
        uint256 expectedOut = STAKE_NATIVE_WEI - expectedFee;

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__SwapAmountTooLow.selector);
        alphaSwap.swapErc20ForErc20(
            address(tokenIn), NATIVE_TOKEN, SWAP_AMOUNT_IN, expectedOut + 1, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForErc20_native_out_revert_transfer_failed() public {
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);

        NativeRejecter rejecter = new NativeRejecter();

        vm.startPrank(address(rejecter));
        tokenIn.mint(address(rejecter), SWAP_AMOUNT_IN);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__TransferFailed.selector);
        alphaSwap.swapErc20ForErc20(
            address(tokenIn), NATIVE_TOKEN, SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_fee_isolation_alpha_vs_proxy() public {
        _setFeeBps(200);
        _setProxyFeeBps(100);
        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);

        uint256 proxyExpectedFee = (STAKE_NATIVE_WEI * 100) / 10_000;
        uint256 proxyExpectedOut = STAKE_NATIVE_WEI - proxyExpectedFee;

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        uint256 wtaoBefore = mockWeth.balanceOf(user);
        uint256 proxyOut = alphaSwap.swapErc20ForErc20(
            address(tokenIn), address(mockWeth), SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();

        assertEq(proxyOut, proxyExpectedOut);
        assertEq(mockWeth.balanceOf(user) - wtaoBefore, proxyExpectedOut);

        mockRouter.setAmountOutToReturn(STAKE_NATIVE_WEI);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setStakeCreditBps(10_000);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        uint256 alphaReceived = alphaSwap.swapErc20ForAlpha(
            address(tokenIn),
            SWAP_AMOUNT_IN,
            NETUID,
            EXPLICIT_COLDKEY,
            STAKE_RAO_EXPECTED,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
        vm.stopPrank();

        assertGt(alphaReceived, 0);
        uint256 alphaInputFee = (SWAP_AMOUNT_IN * 200) / 10_000;
        assertEq(tokenIn.balanceOf(address(alphaSwap)), alphaInputFee);
    }
}

/// @dev Helper contract that rejects native transfers to trigger TaoAlphaSwap__TransferFailed.
contract NativeRejecter {
    receive() external payable {
        revert("reject");
    }
}
