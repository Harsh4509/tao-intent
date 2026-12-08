// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";

import {TaoAlphaSwap} from "../../src/contracts/TaoAlphaSwap.sol";
import {SubtensorStakingLib} from "../../src/libraries/SubtensorStakingLib.sol";
import {IStakingPrecompile, ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {MockStakingPrecompile} from "../utils/MockStakingPrecompile.sol";
import {EthRejecter} from "../utils/EthRejecter.sol";
import {BaseTaoAlphaSwapTest} from "../utils/BaseTaoAlphaSwapTest.sol";
import {ISubtensorBalanceTransfer} from "../../src/interfaces/external/ISubtensorBalanceTransfer.sol";

contract TaoAlphaSwapUnitTest is BaseTaoAlphaSwapTest {
    // ============================================================================
    // -------------------- Constructor ------------------------------------------
    // ============================================================================

    function test_constructor_revert_zero_weth() public {
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidConfig.selector);
        new TaoAlphaSwap(address(0), admin, HOTKEY);
    }

    function test_constructor_revert_zero_admin() public {
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidConfig.selector);
        new TaoAlphaSwap(address(mockWeth), address(0), HOTKEY);
    }

    function test_constructor_revert_zero_delegator_hotkey() public {
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidConfig.selector);
        new TaoAlphaSwap(address(mockWeth), admin, bytes32(0));
    }

    function test_delegatorHotkey_set_in_constructor() public view {
        assertEq(alphaSwap.delegatorHotkey(), HOTKEY);
    }

    // ============================================================================
    // -------------------- receive() --------------------------------------------
    // ============================================================================

    function test_receive_reverts_native_from_random_address() public {
        address stranger = makeAddr("randomEthSender");
        vm.deal(stranger, 1 ether);

        vm.prank(stranger);
        (bool success, bytes memory returndata) = payable(address(alphaSwap)).call{value: 1 wei}("");

        assertFalse(success);
        assertEq(bytes4(returndata), TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
    }

    function test_receive_accepts_native_from_weth() public {
        vm.deal(address(mockWeth), 1 ether);
        mockWeth.deposit{value: 1 wei}();

        vm.prank(address(mockWeth));
        (bool success,) = payable(address(alphaSwap)).call{value: 1 wei}("");
        assertTrue(success);
        assertEq(address(alphaSwap).balance, 1 wei);
    }

    // ============================================================================
    // -------------------- swapAlphaForErc20 — validation -----------------------
    // ============================================================================

    function test_swapAlphaForErc20_revert_zero_alpha_amount() public {
        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidAmount.selector);
        alphaSwap.swapAlphaForErc20(
            NETUID, HOTKEY, 0, address(tokenOut), QUOTED_TAO_WEI, TOKEN_OUT_AMOUNT, POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapAlphaForErc20_revert_zero_quoted_tao() public {
        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidAmount.selector);
        alphaSwap.swapAlphaForErc20(
            NETUID, HOTKEY, ALPHA_AMOUNT, address(tokenOut), 0, TOKEN_OUT_AMOUNT, POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapAlphaForErc20_revert_zero_token_out() public {
        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.swapAlphaForErc20(
            NETUID, HOTKEY, ALPHA_AMOUNT, address(0), QUOTED_TAO_WEI, TOKEN_OUT_AMOUNT, POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapAlphaForErc20_revert_expired_deadline() public {
        vm.warp(block.timestamp + 2 days);

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__TimestampPassed.selector);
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

    function test_swapAlphaForErc20_revert_router_not_set() public {
        TaoAlphaSwap unsetRouterSwap = new TaoAlphaSwap(address(mockWeth), admin, HOTKEY);
        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(unsetRouterSwap)),
            abi.encode(CONTRACT_COLDKEY)
        );
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__SwapRouterNotSet.selector);
        unsetRouterSwap.swapAlphaForErc20(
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

    function test_swapAlphaForErc20_revert_fee_exceeds_max() public {
        _setFeeBps(FEE_BPS);

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__FeeExceedsMax.selector);
        alphaSwap.swapAlphaForErc20(
            NETUID,
            HOTKEY,
            ALPHA_AMOUNT,
            address(tokenOut),
            QUOTED_TAO_WEI,
            TOKEN_OUT_AMOUNT,
            POOL_FEE,
            deadline,
            FEE_BPS - 1
        );
    }

    // ============================================================================
    // -------------------- swapErc20ForAlpha — validation -------------------------
    // ============================================================================

    function test_swapErc20ForAlpha_revert_zero_amount_in() public {
        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidAmount.selector);
        alphaSwap.swapErc20ForAlpha(
            address(tokenIn), 0, NETUID, EXPLICIT_COLDKEY, STAKE_RAO_EXPECTED, POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapErc20ForAlpha_revert_zero_token_in() public {
        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.swapErc20ForAlpha(
            address(0), SWAP_AMOUNT_IN, NETUID, EXPLICIT_COLDKEY, STAKE_RAO_EXPECTED, POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapErc20ForAlpha_revert_expired_deadline() public {
        vm.warp(block.timestamp + 2 days);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__TimestampPassed.selector);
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

    function test_swapErc20ForAlpha_revert_zero_wtao_from_swap() public {
        mockRouter.setAmountOutToReturn(0);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidAmount.selector);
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

    function test_swapErc20ForAlpha_revert_router_not_set() public {
        TaoAlphaSwap unsetRouterSwap = new TaoAlphaSwap(address(mockWeth), admin, HOTKEY);
        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(unsetRouterSwap)),
            abi.encode(CONTRACT_COLDKEY)
        );

        vm.startPrank(user);
        tokenIn.approve(address(unsetRouterSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__SwapRouterNotSet.selector);
        unsetRouterSwap.swapErc20ForAlpha(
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

    function test_swapErc20ForAlpha_revert_fee_exceeds_max() public {
        _setFeeBps(FEE_BPS);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__FeeExceedsMax.selector);
        alphaSwap.swapErc20ForAlpha(
            address(tokenIn),
            SWAP_AMOUNT_IN,
            NETUID,
            EXPLICIT_COLDKEY,
            STAKE_RAO_EXPECTED,
            POOL_FEE,
            deadline,
            FEE_BPS - 1
        );
        vm.stopPrank();
    }

    function test_swapErc20ForAlpha_native_in_revert_msg_value_mismatch() public {
        vm.deal(user, STAKE_NATIVE_WEI);

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidAmount.selector);
        alphaSwap.swapErc20ForAlpha{value: STAKE_NATIVE_WEI - 1}(
            NATIVE_TOKEN,
            STAKE_NATIVE_WEI,
            NETUID,
            EXPLICIT_COLDKEY,
            STAKE_RAO_EXPECTED,
            POOL_FEE,
            deadline,
            MAX_FEE_BPS
        );
    }

    function test_swapErc20ForAlpha_revert_msg_value_on_erc20_path() public {
        vm.deal(user, 1 ether);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.swapErc20ForAlpha{value: 1 wei}(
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
    // -------------------- Admin — access control & config -----------------------
    // ============================================================================

    function test_pause_blocks_swaps() public {
        vm.prank(admin);
        alphaSwap.pause();

        vm.prank(user);
        vm.expectRevert(Pausable.EnforcedPause.selector);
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

    function test_setRouter_revert_non_admin() public {
        vm.prank(user);
        vm.expectRevert();
        alphaSwap.setRouter(address(mockRouter));
    }

    // ============================================================================
    // -------------------- Admin — PAUSER_ROLE ----------------------------------
    // ============================================================================

    function test_PAUSER_ROLE_matches_keccak_of_name() public view {
        assertEq(alphaSwap.PAUSER_ROLE(), keccak256("PAUSER_ROLE"));
        assertEq(alphaSwap.PAUSER_ROLE(), PAUSER_ROLE);
    }

    function test_constructor_grants_pauser_role_to_default_admin() public view {
        assertTrue(alphaSwap.hasRole(PAUSER_ROLE, admin));
        assertTrue(alphaSwap.hasRole(DEFAULT_ADMIN_ROLE, admin));
    }

    function test_pauser_without_admin_can_pause() public {
        assertFalse(alphaSwap.hasRole(DEFAULT_ADMIN_ROLE, pauser));

        vm.prank(pauser);
        alphaSwap.pause();
        assertTrue(alphaSwap.paused());
    }

    function test_pauser_cannot_unpause() public {
        vm.prank(pauser);
        alphaSwap.pause();

        vm.prank(pauser);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, pauser, DEFAULT_ADMIN_ROLE)
        );
        alphaSwap.unpause();

        assertTrue(alphaSwap.paused());
    }

    function test_admin_can_unpause_after_pauser_paused() public {
        vm.prank(pauser);
        alphaSwap.pause();

        vm.prank(admin);
        alphaSwap.unpause();
        assertFalse(alphaSwap.paused());
    }

    function test_admin_can_pause_with_role_from_construction() public {
        vm.prank(admin);
        alphaSwap.pause();
        assertTrue(alphaSwap.paused());
    }

    function test_pause_reverts_when_caller_lacks_pauser_role() public {
        address rando = makeAddr("rando");

        vm.prank(rando);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, rando, PAUSER_ROLE)
        );
        alphaSwap.pause();
    }

    function test_admin_can_grant_pauser_role_and_grantee_can_pause() public {
        address fresh = makeAddr("freshPauser");

        vm.prank(admin);
        alphaSwap.grantRole(PAUSER_ROLE, fresh);

        vm.prank(fresh);
        alphaSwap.pause();
        assertTrue(alphaSwap.paused());
    }

    /// @dev Compromised pauser key recovery: admin revokes and the old pauser is locked out.
    function test_admin_revoke_pauser_role_locks_out_compromised_pauser() public {
        vm.prank(admin);
        alphaSwap.revokeRole(PAUSER_ROLE, pauser);

        vm.prank(pauser);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, pauser, PAUSER_ROLE)
        );
        alphaSwap.pause();

        assertFalse(alphaSwap.paused());
    }

    function test_admin_can_unpause_after_renouncing_pauser_role() public {
        vm.prank(pauser);
        alphaSwap.pause();

        vm.prank(admin);
        alphaSwap.renounceRole(PAUSER_ROLE, admin);
        assertFalse(alphaSwap.hasRole(PAUSER_ROLE, admin));

        vm.prank(admin);
        alphaSwap.unpause();
        assertFalse(alphaSwap.paused());
    }

    /// @dev A pause triggered by a non-admin pauser blocks swaps exactly like an admin pause.
    function test_swapAlphaForErc20_reverts_when_paused_by_non_admin_pauser() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).setRemoveStakeReleaseAmount(QUOTED_TAO_WEI);
        mockRouter.setAmountOutToReturn(TOKEN_OUT_AMOUNT);

        vm.prank(pauser);
        alphaSwap.pause();

        vm.prank(user);
        vm.expectRevert(Pausable.EnforcedPause.selector);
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

        vm.prank(admin);
        alphaSwap.unpause();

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

    function test_setFeeBps_success_zero_and_max_allowed() public {
        _setFeeBps(0);
        assertEq(alphaSwap.feeBps(), 0);

        _setFeeBps(9999);
        assertEq(alphaSwap.feeBps(), 9999);
    }

    function test_setFeeBps_revert_at_10_000() public {
        vm.prank(admin);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidConfig.selector);
        alphaSwap.setFeeBps(10_000);
    }

    function test_setFeeBps_revert_non_admin() public {
        vm.prank(user);
        vm.expectRevert();
        alphaSwap.setFeeBps(FEE_BPS);
    }

    function test_setDelegatorHotkey_success() public {
        bytes32 newHotkey = bytes32(uint256(0x5555));
        vm.prank(admin);
        alphaSwap.setDelegatorHotkey(newHotkey);
        assertEq(alphaSwap.delegatorHotkey(), newHotkey);
    }

    function test_setDelegatorHotkey_revert_zero() public {
        vm.prank(admin);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidConfig.selector);
        alphaSwap.setDelegatorHotkey(bytes32(0));
    }

    function test_setDelegatorHotkey_revert_non_admin() public {
        vm.prank(user);
        vm.expectRevert();
        alphaSwap.setDelegatorHotkey(bytes32(uint256(0x5555)));
    }

    // ============================================================================
    // -------------------- claimFee — access control & validation ----------------
    // ============================================================================

    function test_claimFee_revert_non_claimer() public {
        address[] memory tokens = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        tokens[0] = address(tokenOut);
        amounts[0] = 1;

        vm.prank(user);
        vm.expectRevert();
        alphaSwap.claimFee(tokens, amounts, makeAddr("receiver"));
    }

    function test_claimFee_revert_array_length_mismatch() public {
        vm.prank(admin);
        alphaSwap.grantRole(FEE_CLAIMER_ROLE, feeClaimer);

        address[] memory tokens = new address[](1);
        uint256[] memory amounts = new uint256[](2);
        tokens[0] = address(tokenOut);
        amounts[0] = 1;
        amounts[1] = 2;

        vm.prank(feeClaimer);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidConfig.selector);
        alphaSwap.claimFee(tokens, amounts, makeAddr("receiver"));
    }

    function test_claimFee_revert_zero_receiver() public {
        vm.prank(admin);
        alphaSwap.grantRole(FEE_CLAIMER_ROLE, feeClaimer);

        address[] memory tokens = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        tokens[0] = address(tokenOut);
        amounts[0] = 1;

        vm.prank(feeClaimer);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.claimFee(tokens, amounts, address(0));
    }

    function test_claimFee_revert_native_transfer_failed() public {
        EthRejecter rejecter = new EthRejecter();

        vm.prank(admin);
        alphaSwap.grantRole(FEE_CLAIMER_ROLE, feeClaimer);

        uint256 claimAmount = 1 ether;
        vm.deal(address(alphaSwap), claimAmount);

        address[] memory tokens = new address[](1);
        uint256[] memory amounts = new uint256[](1);
        tokens[0] = NATIVE_TOKEN;
        amounts[0] = claimAmount;

        vm.prank(feeClaimer);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__TransferFailed.selector);
        alphaSwap.claimFee(tokens, amounts, address(rejecter));
    }

    // ============================================================================
    // -------------------- getBalances ------------------------------------------
    // ============================================================================

    function test_getBalances_returns_native_and_erc20() public {
        uint256 nativeAmount = 1 ether;
        uint256 erc20Amount = 1234;

        vm.deal(address(alphaSwap), nativeAmount);
        tokenOut.mint(address(alphaSwap), erc20Amount);

        address[] memory tokens = new address[](2);
        tokens[0] = NATIVE_TOKEN;
        tokens[1] = address(tokenOut);

        uint256[] memory balances = alphaSwap.getBalances(tokens);

        assertEq(balances[0], nativeAmount);
        assertEq(balances[1], erc20Amount);
    }

    // ============================================================================
    // -------------------- swapErc20ForErc20 — validation -------------------------
    // ============================================================================

    function test_setProxyFeeBps_success_zero_and_max_allowed() public {
        _setProxyFeeBps(0);
        assertEq(alphaSwap.proxyFeeBps(), 0);

        _setProxyFeeBps(9999);
        assertEq(alphaSwap.proxyFeeBps(), 9999);
    }

    function test_setProxyFeeBps_revert_at_10_000() public {
        vm.prank(admin);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidConfig.selector);
        alphaSwap.setProxyFeeBps(10_000);
    }

    function test_setProxyFeeBps_revert_non_admin() public {
        vm.prank(user);
        vm.expectRevert();
        alphaSwap.setProxyFeeBps(PROXY_FEE_BPS);
    }

    function test_swapErc20ForErc20_revert_zero_amount_in() public {
        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidAmount.selector);
        alphaSwap.swapErc20ForErc20(
            address(tokenIn), address(tokenOut), 0, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapErc20ForErc20_revert_zero_token_in() public {
        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.swapErc20ForErc20(
            address(0), address(tokenOut), SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapErc20ForErc20_revert_zero_token_out() public {
        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.swapErc20ForErc20(
            address(tokenIn), address(0), SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapErc20ForErc20_revert_same_token() public {
        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.swapErc20ForErc20(
            address(tokenIn), address(tokenIn), SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapErc20ForErc20_revert_expired_deadline() public {
        vm.warp(deadline + 1);

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__TimestampPassed.selector);
        alphaSwap.swapErc20ForErc20(
            address(tokenIn), address(tokenOut), SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapErc20ForErc20_revert_proxy_fee_exceeds_max() public {
        _setProxyFeeBps(PROXY_FEE_BPS);

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__ProxyFeeExceedsMax.selector);
        alphaSwap.swapErc20ForErc20(
            address(tokenIn), address(tokenOut), SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, PROXY_FEE_BPS - 1
        );
    }

    function test_swapErc20ForErc20_revert_wtao_to_native_zero_coldkey() public {
        vm.startPrank(user);
        mockWeth.approve(address(alphaSwap), STAKE_NATIVE_WEI);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidRecipient.selector);
        alphaSwap.swapErc20ForErc20(
            address(mockWeth), NATIVE_TOKEN, STAKE_NATIVE_WEI, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForErc20_revert_invalid_token_pair() public {
        ERC20Mock other = new ERC20Mock();
        other.mint(user, SWAP_AMOUNT_IN);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        other.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.swapErc20ForErc20(
            address(tokenIn), address(other), SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForErc20_native_in_revert_msg_value_mismatch() public {
        vm.deal(user, STAKE_NATIVE_WEI);

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidAmount.selector);
        alphaSwap.swapErc20ForErc20{value: STAKE_NATIVE_WEI - 1}(
            NATIVE_TOKEN, address(tokenOut), STAKE_NATIVE_WEI, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapErc20ForErc20_revert_native_to_wtao() public {
        vm.deal(user, STAKE_NATIVE_WEI);

        vm.prank(user);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.swapErc20ForErc20{value: STAKE_NATIVE_WEI}(
            NATIVE_TOKEN, address(mockWeth), STAKE_NATIVE_WEI, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
    }

    function test_swapErc20ForErc20_revert_msg_value_on_usdc_to_wtao_path() public {
        vm.deal(user, 1 ether);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.swapErc20ForErc20{value: 1 wei}(
            address(tokenIn), address(mockWeth), SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForErc20_revert_msg_value_on_wtao_to_usdc_path() public {
        vm.deal(user, 1 ether);

        vm.startPrank(user);
        mockWeth.approve(address(alphaSwap), STAKE_NATIVE_WEI);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.swapErc20ForErc20{value: 1 wei}(
            address(mockWeth), address(tokenOut), STAKE_NATIVE_WEI, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForErc20_revert_msg_value_on_wtao_to_native_path() public {
        vm.deal(user, 1 ether);

        vm.startPrank(user);
        mockWeth.approve(address(alphaSwap), STAKE_NATIVE_WEI);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.swapErc20ForErc20{value: 1 wei}(
            address(mockWeth), NATIVE_TOKEN, STAKE_NATIVE_WEI, 0, EXPLICIT_COLDKEY, POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForErc20_revert_msg_value_on_usdc_to_native_path() public {
        vm.deal(user, 1 ether);

        vm.startPrank(user);
        tokenIn.approve(address(alphaSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__InvalidCall.selector);
        alphaSwap.swapErc20ForErc20{value: 1 wei}(
            address(tokenIn), NATIVE_TOKEN, SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForErc20_revert_router_not_set_for_swap_path() public {
        TaoAlphaSwap unsetRouterSwap = new TaoAlphaSwap(address(mockWeth), admin, HOTKEY);

        vm.startPrank(user);
        tokenIn.approve(address(unsetRouterSwap), SWAP_AMOUNT_IN);
        vm.expectRevert(TaoAlphaSwap.TaoAlphaSwap__SwapRouterNotSet.selector);
        unsetRouterSwap.swapErc20ForErc20(
            address(tokenIn), address(mockWeth), SWAP_AMOUNT_IN, 0, bytes32(0), POOL_FEE, deadline, MAX_FEE_BPS
        );
        vm.stopPrank();
    }

    function test_swapErc20ForErc20_wtao_to_native_substrate_no_router_required() public {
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

    function test_transferTaoToSubstrate_revert_zero_coldkey() public {
        SubtensorStakingLibHarness harness = new SubtensorStakingLibHarness();
        vm.deal(address(harness), 1 ether);

        vm.expectRevert(SubtensorStakingLib.SubtensorStakingLib__InvalidRecipient.selector);
        harness.transfer(bytes32(0), 1 wei);
    }
}

/// @dev Exposes `SubtensorStakingLib.transferTaoToSubstrate` for branch coverage.
contract SubtensorStakingLibHarness {
    function transfer(
        bytes32 recipientColdkey,
        uint256 amount
    ) external {
        SubtensorStakingLib.transferTaoToSubstrate(recipientColdkey, amount);
    }
}
