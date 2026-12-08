// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

import {TaoAlphaSwapV2} from "../../src/contracts/TaoAlphaSwapV2.sol";
import {BaseTaoAlphaSwapV2Test} from "../utils/BaseTaoAlphaSwapV2Test.sol";

contract TaoAlphaSwapV2UnitTest is BaseTaoAlphaSwapV2Test {
    function test_constructor_wiresConfigAndRoles() public view {
        assertEq(address(v2.i_WTAO()), address(mockWeth));
        assertEq(address(v2.i_wstTao()), address(wstTao));
        assertEq(address(v2.i_registry()), address(registry));
        assertEq(v2.delegatorHotkey(), HOTKEY);
        assertEq(v2.feeBps(), FEE_BPS);
        assertEq(v2.router(), address(mockRouter));
        assertTrue(v2.hasRole(DEFAULT_ADMIN_ROLE, admin));
        assertTrue(v2.hasRole(PAUSER_ROLE, admin));
        assertTrue(v2.hasRole(PAUSER_ROLE, pauser));
        assertFalse(v2.hasRole(FEE_CLAIMER_ROLE, admin));
    }

    function test_constructor_revertsOnZeroAddresses() public {
        _ctor(address(0), address(wstTao), address(registry), admin, HOTKEY);
        _ctor(address(mockWeth), address(0), address(registry), admin, HOTKEY);
        _ctor(address(mockWeth), address(wstTao), address(0), admin, HOTKEY);
        _ctor(address(mockWeth), address(wstTao), address(registry), address(0), HOTKEY);
        _ctor(address(mockWeth), address(wstTao), address(registry), admin, bytes32(0));
    }

    function test_setRouter_adminCanClearIt() public {
        vm.prank(admin);
        v2.setRouter(address(0));
        assertEq(v2.router(), address(0));
    }

    function test_setRouter_revertsForNonAdmin() public {
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, user, DEFAULT_ADMIN_ROLE)
        );
        vm.prank(user);
        v2.setRouter(address(1));
    }

    function test_setFeeBps_bounds() public {
        vm.prank(admin);
        v2.setFeeBps(9999);
        assertEq(v2.feeBps(), 9999);

        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidConfig.selector);
        vm.prank(admin);
        v2.setFeeBps(10_000);
    }

    function test_setFeeBps_revertsForNonAdmin() public {
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, user, DEFAULT_ADMIN_ROLE)
        );
        vm.prank(user);
        v2.setFeeBps(1);
    }

    function test_setDelegatorHotkey() public {
        bytes32 next = bytes32(uint256(0x5555));
        vm.prank(admin);
        v2.setDelegatorHotkey(next);
        assertEq(v2.delegatorHotkey(), next);

        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidConfig.selector);
        vm.prank(admin);
        v2.setDelegatorHotkey(bytes32(0));
    }

    function test_pause_andUnpause() public {
        vm.prank(pauser);
        v2.pause();
        assertTrue(v2.paused());

        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForErc20);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        vm.prank(user);
        v2.swap(s);

        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, pauser, DEFAULT_ADMIN_ROLE)
        );
        vm.prank(pauser);
        v2.unpause();

        vm.prank(admin);
        v2.unpause();
        assertFalse(v2.paused());
    }

    function test_pause_revertsForNonPauser() public {
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, user, PAUSER_ROLE)
        );
        vm.prank(user);
        v2.pause();
    }

    function test_claimFee_nativeAndErc20() public {
        vm.prank(admin);
        v2.grantRole(FEE_CLAIMER_ROLE, feeClaimer);
        vm.deal(address(v2), 5 ether);
        tokenIn.mint(address(v2), 9);

        address[] memory tokens = new address[](2);
        uint256[] memory amounts = new uint256[](2);
        tokens[0] = NATIVE_TOKEN;
        amounts[0] = 1 ether;
        tokens[1] = address(tokenIn);
        amounts[1] = 4;

        uint256 before = feeClaimer.balance;
        vm.prank(feeClaimer);
        v2.claimFee(tokens, amounts, feeClaimer);
        assertEq(feeClaimer.balance - before, 1 ether);
        assertEq(tokenIn.balanceOf(feeClaimer), 4);
        assertEq(address(v2).balance, 4 ether);
    }

    function test_claimFee_reverts() public {
        address[] memory tokens = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        tokens[0] = NATIVE_TOKEN;
        amounts[0] = 1;

        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, user, FEE_CLAIMER_ROLE)
        );
        vm.prank(user);
        v2.claimFee(tokens, amounts, user);

        vm.prank(admin);
        v2.grantRole(FEE_CLAIMER_ROLE, feeClaimer);

        uint256[] memory shortAmounts = new uint256[](0);
        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidConfig.selector);
        vm.prank(feeClaimer);
        v2.claimFee(tokens, shortAmounts, feeClaimer);

        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
        vm.prank(feeClaimer);
        v2.claimFee(tokens, amounts, address(0));

        vm.deal(address(v2), 1 ether);
        RejectEth reject = new RejectEth();
        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__TransferFailed.selector);
        vm.prank(feeClaimer);
        v2.claimFee(tokens, amounts, address(reject));
    }

    function test_getBalances() public {
        vm.deal(address(v2), 5);
        tokenIn.mint(address(v2), 7);
        address[] memory tokens = new address[](2);
        tokens[0] = NATIVE_TOKEN;
        tokens[1] = address(tokenIn);
        uint256[] memory balances = v2.getBalances(tokens);
        assertEq(balances[0], 5);
        assertEq(balances[1], 7);
    }

    function test_receive_allowlist() public {
        vm.deal(address(mockWeth), 1 ether);
        vm.prank(address(mockWeth));
        (bool fromWtao,) = address(v2).call{value: 1}("");
        assertTrue(fromWtao);

        vm.deal(address(v2), 1 ether);
        vm.prank(address(v2));
        (bool fromSelf,) = address(v2).call{value: 1}("");
        assertTrue(fromSelf);

        vm.prank(user);
        (bool fromUser, bytes memory data) = address(v2).call{value: 1}("");
        assertFalse(fromUser);
        assertEq(bytes4(data), TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
    }

    function test_receive_fromInFlightVault() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForWstTao);
        s.tokenIn = NATIVE_TOKEN;
        s.vault = address(wstTao);
        s.amountIn = AMOUNT + 1;
        s.minUnitsOut = UNITS;
        s.minAmountOut = NET;
        uint256 out = _swapValue(s, AMOUNT + 1);
        assertEq(out, NET);
        assertEq(address(v2).balance, 1);
    }

    function test_wstTao_rejectsNonProxy() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForWstTao);
        s.tokenIn = NATIVE_TOKEN;
        s.vault = address(alphaVault);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidVault.selector);
    }

    function test_wstTao_rejectsVaultForZero() public {
        address slot0 = makeAddr("slot0");
        registry.setVault(0, slot0);
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstTaoForErc20);
        s.vault = slot0;
        s.tokenOut = NATIVE_TOKEN;
        vm.expectCall(address(registry), abi.encodeWithSelector(registry.vaultFor.selector, uint256(0)), 0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidVault.selector);
    }

    function test_wstAlpha_resolutionReverts() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForWstAlpha);
        s.tokenIn = NATIVE_TOKEN;
        s.vault = address(alphaVault);

        s.netuid = 0;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidVault.selector);

        s.netuid = NETUID;
        s.vault = address(0);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidVault.selector);

        s.vault = makeAddr("other");
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidVault.selector);

        s.vault = address(alphaVault);
        alphaVault.setTaoRecoveryMode(true);
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__VaultInRecovery.selector);
    }

    function test_inKind_revertsOnCrossNetuid() public {
        alphaVault.setNetuid(2);
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.AlphaForWstAlpha);
        s.vault = address(alphaVault);
        s.amountIn = ALPHA;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__NetuidMismatch.selector);

        s.kind = TaoAlphaSwapV2.SwapKind.WstAlphaForAlpha;
        _expectRevert(s, 0, TaoAlphaSwapV2.TaoAlphaSwapV2__NetuidMismatch.selector);
    }

    function _ctor(
        address wtao,
        address wst,
        address reg,
        address admin_,
        bytes32 hotkey
    ) private {
        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidConfig.selector);
        new TaoAlphaSwapV2(wtao, wst, reg, admin_, hotkey);
    }
}

contract RejectEth {}
