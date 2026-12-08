// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";

import {TaoAlphaSwapV2} from "../../src/contracts/TaoAlphaSwapV2.sol";
import {IGammaPrecompile, IGAMMA_PRECOMPILE} from "../../src/interfaces/external/IGammaPrecompile.sol";
import {IStakingPrecompile, ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {GammaMintLib} from "../../src/libraries/GammaMintLib.sol";
import {SubtensorStakingLib} from "../../src/libraries/SubtensorStakingLib.sol";
import {MockGammaPrecompile} from "../mocks/MockGammaPrecompile.sol";
import {BaseTaoAlphaSwapV2Test} from "../utils/BaseTaoAlphaSwapV2Test.sol";

contract TaoAlphaSwapV2GammaTest is BaseTaoAlphaSwapV2Test {
    bytes32 internal constant DEPOSIT = bytes32(uint256(0x5555));

    function setUp() public override {
        super.setUp();
        vm.etch(IGAMMA_PRECOMPILE, address(new MockGammaPrecompile()).code);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setCredit(type(uint64).max);
        // Spare ED so TAO mint can debit the full requested rao without Preservation clamping.
        vm.deal(address(v2), MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).EXISTENTIAL_DEPOSIT_WEI());
        wstTao.mint(user, AMOUNT);
        alphaVault.mint(user, AMOUNT);
    }

    function test_native_gamma_keeps_the_fee_as_tao_and_credits_the_deposit() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _gamma(TaoAlphaSwapV2.SwapKind.Erc20ForGamma);
        s.tokenIn = NATIVE_TOKEN;
        s.minAmountOut = NET / 1e9;
        uint256 balanceBefore = address(v2).balance;

        uint256 amountOut = _swapValue(s, AMOUNT);

        assertEq(amountOut, NET / 1e9);
        // Fee stays native; mint debits (NET / 1e9) * 1e9 when spare balance covers the ED floor.
        assertEq(address(v2).balance, balanceBefore + AMOUNT - (NET / 1e9) * 1e9);
        assertEq(mockWeth.balanceOf(address(v2)), 0);
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).lastMintHotkey(), v2.i_poolHotkey());
        assertEq(v2.i_poolHotkey(), keccak256(abi.encode(address(v2), "gamma-pool")));
        address[] memory tokens = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        tokens[0] = NATIVE_TOKEN;
        amounts[0] = FEE;
        vm.startPrank(admin);
        v2.grantRole(FEE_CLAIMER_ROLE, admin);
        v2.claimFee(tokens, amounts, admin);
        vm.stopPrank();
        assertEq(admin.balance, FEE);
        (, bytes32 owner, uint64 balance,,,) =
            IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(uint16(NETUID), DEPOSIT);
        assertEq(balance, NET / 1e9);
        assertEq(owner, EXPLICIT_COLDKEY);
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).transferCalls(), 1);
    }

    function test_wstTao_gamma_mints_the_tao_after_the_fee() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _gamma(TaoAlphaSwapV2.SwapKind.WstTaoForGamma);
        s.vault = address(wstTao);
        s.minAmountOut = NET / 1e9;
        uint256 balanceBefore = address(v2).balance;

        uint256 amountOut = _swap(s);

        assertEq(amountOut, NET / 1e9);
        assertEq(address(v2).balance, balanceBefore + AMOUNT - (NET / 1e9) * 1e9);
        assertEq(mockWeth.balanceOf(address(v2)), 0);
        assertEq(wstTao.balanceOf(address(v2)), 0);
        (,, uint64 balance,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(uint16(NETUID), DEPOSIT);
        assertEq(balance, NET / 1e9);
    }

    function test_wstAlpha_gamma_fees_whole_units_then_burns_the_redeemed_alpha() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _gamma(TaoAlphaSwapV2.SwapKind.WstAlphaForGamma);
        s.vault = address(alphaVault);
        s.amountIn = AMOUNT;
        s.minAmountOut = UNITS - (UNITS * FEE_BPS) / 10_000;

        uint256 amountOut = _swap(s);

        assertEq(amountOut, UNITS - 10);
        assertEq(alphaVault.balanceOf(address(v2)), FEE);
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).mintCalls(), 1);
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).transferCalls(), 1);
        (, bytes32 owner, uint64 balance,,,) =
            IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(uint16(NETUID), DEPOSIT);
        assertEq(balance, UNITS - 10);
        assertEq(owner, EXPLICIT_COLDKEY);
    }

    function test_gamma_reverts_when_the_deposit_has_another_owner() public {
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).seedDeposit(uint16(NETUID), DEPOSIT, bytes32(uint256(0xBAD)), 1);

        TaoAlphaSwapV2.SwapInstructions memory native = _gamma(TaoAlphaSwapV2.SwapKind.Erc20ForGamma);
        native.tokenIn = NATIVE_TOKEN;
        native.minAmountOut = NET / 1e9;
        _expectRevert(native, AMOUNT, GammaMintLib.GammaMintLib__InvalidDeposit.selector);

        TaoAlphaSwapV2.SwapInstructions memory alpha = _gamma(TaoAlphaSwapV2.SwapKind.AlphaForGamma);
        alpha.amountIn = 1000;
        alpha.delegatorHotkey = HOTKEY;
        alpha.minAmountOut = 990;
        _expectRevert(alpha, 0, GammaMintLib.GammaMintLib__InvalidDeposit.selector);
    }

    function test_sweepGammaDeposit_admin_only_and_drains() public {
        bytes32 stuck = bytes32(uint256(0xABCD));
        bytes32 treasury = bytes32(uint256(0x9999));
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).seedDeposit(uint16(NETUID), stuck, CONTRACT_COLDKEY, 55);

        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, user, DEFAULT_ADMIN_ROLE)
        );
        vm.prank(user);
        v2.sweepGammaDeposit(stuck, uint16(NETUID), treasury);

        vm.prank(admin);
        v2.sweepGammaDeposit(stuck, uint16(NETUID), treasury);

        (bool exists,,,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(uint16(NETUID), stuck);
        assertFalse(exists);
        assertEq(IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaBalance(uint16(NETUID), treasury), 55);
    }

    function test_gamma_reverts_when_min_amount_out_is_zero() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _gamma(TaoAlphaSwapV2.SwapKind.Erc20ForGamma);
        s.tokenIn = NATIVE_TOKEN;
        s.minAmountOut = 0;
        _expectRevert(s, AMOUNT, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidAmount.selector);
    }

    function test_alpha_gamma_moves_the_fee_then_mints_the_rest() public {
        bytes32 callerHotkey = bytes32(uint256(0x9999));
        TaoAlphaSwapV2.SwapInstructions memory s = _gamma(TaoAlphaSwapV2.SwapKind.AlphaForGamma);
        s.amountIn = 1000;
        s.delegatorHotkey = callerHotkey;
        s.minAmountOut = 990;
        uint256 balanceBefore = address(v2).balance;
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStakeFrom.selector,
                user,
                address(v2),
                callerHotkey,
                uint256(NETUID),
                uint256(NETUID),
                uint256(1000)
            )
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.moveStake.selector,
                callerHotkey,
                v2.i_feeHotkey(),
                uint256(NETUID),
                uint256(NETUID),
                uint256(10)
            )
        );

        uint256 amountOut = _swap(s);

        assertEq(amountOut, 990);
        assertEq(address(v2).balance, balanceBefore);
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).mintCalls(), 1);
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).transferCalls(), 1);
        assertEq(_staking().removeStakeCalls(), 0);
        assertEq(_staking().getStake(v2.i_feeHotkey(), CONTRACT_COLDKEY, NETUID), 10);
        assertEq(_staking().getStake(callerHotkey, CONTRACT_COLDKEY, NETUID), 0);
        assertEq(v2.i_feeHotkey(), keccak256(abi.encode(address(v2), "alpha-fee")));
    }

    function test_alpha_gamma_moves_the_fee_off_the_caller_hotkey() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _gamma(TaoAlphaSwapV2.SwapKind.AlphaForGamma);
        s.amountIn = 1000;
        s.delegatorHotkey = HOTKEY;
        s.minAmountOut = 990;
        uint256 balanceBefore = address(v2).balance;
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStakeFrom.selector,
                user,
                address(v2),
                HOTKEY,
                uint256(NETUID),
                uint256(NETUID),
                uint256(1000)
            )
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.moveStake.selector,
                HOTKEY,
                v2.i_feeHotkey(),
                uint256(NETUID),
                uint256(NETUID),
                uint256(10)
            )
        );

        assertEq(_swap(s), 990);
        assertEq(address(v2).balance, balanceBefore);
        assertEq(_staking().removeStakeCalls(), 0);
        assertEq(_staking().getStake(v2.i_feeHotkey(), CONTRACT_COLDKEY, NETUID), 10);
    }

    function test_claimAlphaFees_unstakes_each_full_position_and_rejects_an_empty_claim() public {
        uint256 secondNetuid = 7;
        _staking().creditStake(v2.i_feeHotkey(), CONTRACT_COLDKEY, NETUID, 40);
        _staking().creditStake(v2.i_feeHotkey(), CONTRACT_COLDKEY, secondNetuid, 15);
        _staking().setRemoveStakeReleaseAmount(1 ether);
        uint256 balanceBefore = address(v2).balance;

        uint256[] memory none = new uint256[](2);
        vm.prank(admin);
        v2.grantRole(FEE_CLAIMER_ROLE, feeClaimer);
        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidAmount.selector);
        vm.prank(feeClaimer);
        v2.claimAlphaFees(none, new uint256[](none.length));

        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, user, FEE_CLAIMER_ROLE)
        );
        vm.prank(user);
        v2.claimAlphaFees(none, new uint256[](none.length));

        uint256[] memory netuids = new uint256[](3);
        netuids[0] = NETUID;
        netuids[2] = secondNetuid;
        uint256[] memory minTaoOut = new uint256[](3);
        minTaoOut[0] = 1 ether;
        minTaoOut[2] = 1 ether;
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.removeStake.selector, v2.i_feeHotkey(), uint256(40), uint256(NETUID)
            )
        );
        vm.expectCall(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.removeStake.selector, v2.i_feeHotkey(), uint256(15), secondNetuid)
        );
        vm.expectEmit(true, true, true, true, address(v2));
        emit TaoAlphaSwapV2.AlphaFeesUnstaked(NETUID, 40, 1 ether);
        vm.expectEmit(true, true, true, true, address(v2));
        emit TaoAlphaSwapV2.AlphaFeesUnstaked(secondNetuid, 15, 1 ether);
        vm.prank(feeClaimer);
        v2.claimAlphaFees(netuids, minTaoOut);

        assertEq(_staking().removeStakeCalls(), 2);
        assertEq(address(v2).balance, balanceBefore + 2 ether);
    }

    function test_claimAlphaFees_reverts_when_the_tao_floor_is_missed() public {
        _staking().creditStake(v2.i_feeHotkey(), CONTRACT_COLDKEY, NETUID, 40);
        _staking().setRemoveStakeReleaseAmount(1 ether);
        vm.prank(admin);
        v2.grantRole(FEE_CLAIMER_ROLE, feeClaimer);

        uint256[] memory netuids = new uint256[](1);
        netuids[0] = NETUID;
        uint256[] memory minTaoOut = new uint256[](1);

        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidAmount.selector);
        vm.prank(feeClaimer);
        v2.claimAlphaFees(netuids, minTaoOut);

        minTaoOut[0] = 1 ether + 1;
        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__LowerThanExpectedTaoAfterUnstake.selector);
        vm.prank(feeClaimer);
        v2.claimAlphaFees(netuids, minTaoOut);

        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidConfig.selector);
        vm.prank(feeClaimer);
        v2.claimAlphaFees(netuids, new uint256[](2));

        assertEq(_staking().removeStakeCalls(), 0);
        assertEq(_staking().getStake(v2.i_feeHotkey(), CONTRACT_COLDKEY, NETUID), 40);
    }

    function test_gamma_reverts_on_a_shortfall_a_disabled_subnet_or_a_missing_field() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _gamma(TaoAlphaSwapV2.SwapKind.Erc20ForGamma);
        s.tokenIn = NATIVE_TOKEN;
        s.minAmountOut = NET;
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setCredit(1);
        _expectRevert(s, AMOUNT, MockGammaPrecompile.InvalidAmount.selector);

        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setCredit(type(uint64).max);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setDisabled(true);
        _expectRevert(s, AMOUNT, MockGammaPrecompile.GammaDisabled.selector);

        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setDisabled(false);
        s.depositHotkey = bytes32(0);
        _expectRevert(s, AMOUNT, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s = _gamma(TaoAlphaSwapV2.SwapKind.Erc20ForGamma);
        s.tokenIn = NATIVE_TOKEN;
        s.netuid = 0;
        _expectRevert(s, AMOUNT, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);

        s = _gamma(TaoAlphaSwapV2.SwapKind.Erc20ForErc20);
        s.depositHotkey = DEPOSIT;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
    }

    function _gamma(
        TaoAlphaSwapV2.SwapKind kind
    ) private view returns (TaoAlphaSwapV2.SwapInstructions memory s) {
        s = _ix(kind);
        s.depositHotkey = DEPOSIT;
        s.recipientColdkey = EXPLICIT_COLDKEY;
        s.netuid = NETUID;
    }
}
