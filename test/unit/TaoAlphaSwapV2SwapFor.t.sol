// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

import {TaoAlphaSwapV2} from "../../src/contracts/TaoAlphaSwapV2.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {IGammaPrecompile, IGAMMA_PRECOMPILE} from "../../src/interfaces/external/IGammaPrecompile.sol";
import {IStakingPrecompile, ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {
    ISubtensorBalanceTransfer,
    ISUBTENSOR_BALANCE_TRANSFER_ADDRESS
} from "../../src/interfaces/external/ISubtensorBalanceTransfer.sol";
import {MockGammaPrecompile} from "../mocks/MockGammaPrecompile.sol";
import {BaseTaoAlphaSwapV2Test} from "../utils/BaseTaoAlphaSwapV2Test.sol";

contract TaoAlphaSwapV2SwapForTest is BaseTaoAlphaSwapV2Test {
    uint256 internal constant USER_KEY = 0xA11CE;
    uint256 internal constant OTHER_KEY = 0xB0B;
    bytes32 internal constant DEPOSIT = bytes32(uint256(0x5555));
    address internal relayer = makeAddr("relayer");

    /// @dev Hard-coded EIP-712 preimages (same pattern as `FullSettlerV2OpenFor.t.sol`).
    string internal constant SWAP_INSTRUCTIONS_TYPE =
        "SwapInstructions(uint8 kind,address tokenIn,address tokenOut,uint256 amountIn,uint256 minAmountOut,uint32 netuid,address vault,bytes32 recipientColdkey,uint24 poolFee,uint32 deadline,uint16 maxFeeBps,uint256 minUnitsOut,uint256 minAlphaOut,uint256 minTaoOut,uint256 minStakeToUnstake,bytes32 delegatorHotkey,uint32 netuidOut,address vaultOut,bytes32 depositHotkey)";
    string internal constant SWAP_FOR_TYPE =
        "SwapFor(address user,uint256 nonce,SwapInstructions instructions)SwapInstructions(uint8 kind,address tokenIn,address tokenOut,uint256 amountIn,uint256 minAmountOut,uint32 netuid,address vault,bytes32 recipientColdkey,uint24 poolFee,uint32 deadline,uint16 maxFeeBps,uint256 minUnitsOut,uint256 minAlphaOut,uint256 minTaoOut,uint256 minStakeToUnstake,bytes32 delegatorHotkey,uint32 netuidOut,address vaultOut,bytes32 depositHotkey)";
    bytes32 internal constant EIP712_DOMAIN_TYPEHASH =
        keccak256("EIP712Domain(string name,string version,uint256 chainId,address verifyingContract)");
    /// @dev `cast keccak` of `SWAP_INSTRUCTIONS_TYPE` / `SWAP_FOR_TYPE`.
    bytes32 internal constant EXPECTED_SWAP_INSTRUCTIONS_TYPEHASH =
        0x684642de05420e146a8b1d15c4b006b43d689ca5f767040534265382e8982ee0;
    bytes32 internal constant EXPECTED_SWAP_FOR_TYPEHASH =
        0x9589dfc38fd06e8815337fd26f13c4d466e52ba2890a9783507bddada652e00d;
    /// @dev eth_abi / viem `hashTypedData` vector for `_vectorInstructions()` (address-independent).
    bytes32 internal constant EXPECTED_INSTRUCTIONS_HASH =
        0xc4a0bb2fed915b5db8e1c1fe0384f3e4d19c33b6709f3abc560161938f32534d;

    function setUp() public override {
        super.setUp();
        user = vm.addr(USER_KEY);
        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, user),
            abi.encode(USER_COLDKEY)
        );
        tokenIn.mint(user, 1000 ether);
        mockWeth.mint(user, 1000 ether);
        tokenOut.mint(address(mockRouter), 1000 ether);
        vm.deal(user, 1000 ether);
        vm.startPrank(user);
        tokenIn.approve(address(v2), type(uint256).max);
        mockWeth.approve(address(v2), type(uint256).max);
        wstTao.approve(address(v2), type(uint256).max);
        alphaVault.approve(address(v2), type(uint256).max);
        vm.stopPrank();
    }

    function test_swapFor_erc20_pulls_and_pays_the_signer() public {
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), address(mockWeth), AMOUNT, NET);
        bytes memory sig = _sign(USER_KEY, user, 0, s);

        uint256 userBefore = mockWeth.balanceOf(user);
        uint256 relayerBefore = mockWeth.balanceOf(relayer);
        uint256 tokenBefore = tokenIn.balanceOf(user);

        vm.expectEmit(true, true, false, true, address(v2));
        emit TaoAlphaSwapV2.Swapped(
            user,
            TaoAlphaSwapV2.SwapKind.Erc20ForErc20,
            address(0),
            address(tokenIn),
            address(mockWeth),
            0,
            bytes32(0),
            AMOUNT,
            NET,
            FEE,
            0
        );
        vm.prank(relayer);
        uint256 out = v2.swapFor(user, s, sig);

        assertEq(out, NET);
        assertEq(mockWeth.balanceOf(user), userBefore + NET);
        assertEq(mockWeth.balanceOf(relayer), relayerBefore);
        assertEq(tokenIn.balanceOf(user), tokenBefore - AMOUNT);
        assertEq(v2.userNonce(user), 1);
    }

    function test_swapFor_nativeOut_pays_the_signer() public {
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), NATIVE_TOKEN, AMOUNT, NET);
        bytes memory sig = _sign(USER_KEY, user, 0, s);

        uint256 userBefore = user.balance;
        uint256 relayerBefore = relayer.balance;
        uint256 tokenBefore = tokenIn.balanceOf(user);

        vm.prank(relayer);
        assertEq(v2.swapFor(user, s, sig), NET);
        assertEq(user.balance - userBefore, NET);
        assertEq(relayer.balance, relayerBefore);
        assertEq(tokenIn.balanceOf(user), tokenBefore - AMOUNT);
    }

    function test_swapFor_wstOut_pays_the_signer() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForWstTao);
        s.tokenIn = address(mockWeth);
        s.vault = address(wstTao);
        s.minUnitsOut = UNITS;
        s.minAmountOut = NET;
        bytes memory sig = _sign(USER_KEY, user, 0, s);

        uint256 userBefore = wstTao.balanceOf(user);
        uint256 relayerBefore = wstTao.balanceOf(relayer);
        uint256 wBefore = mockWeth.balanceOf(user);

        vm.prank(relayer);
        assertEq(v2.swapFor(user, s, sig), NET);
        assertEq(wstTao.balanceOf(user) - userBefore, NET);
        assertEq(wstTao.balanceOf(relayer), relayerBefore);
        assertEq(mockWeth.balanceOf(user), wBefore - AMOUNT);
    }

    function test_swapFor_wstAlphaOut_pays_the_signer() public {
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForWstAlpha);
        s.tokenIn = address(tokenIn);
        s.vault = address(alphaVault);
        s.minUnitsOut = UNITS;
        s.minAlphaOut = UNITS;
        s.minAmountOut = NET;
        bytes memory sig = _sign(USER_KEY, user, 0, s);

        uint256 userBefore = alphaVault.balanceOf(user);
        uint256 relayerBefore = alphaVault.balanceOf(relayer);
        uint256 tokenBefore = tokenIn.balanceOf(user);

        vm.prank(relayer);
        assertEq(v2.swapFor(user, s, sig), NET);
        assertEq(alphaVault.balanceOf(user) - userBefore, NET);
        assertEq(alphaVault.balanceOf(relayer), relayerBefore);
        assertEq(tokenIn.balanceOf(user), tokenBefore - AMOUNT);
    }

    function test_swapFor_wtaoIn_pulls_the_signer() public {
        mockRouter.setAmountOutToReturn(ERC_GROSS);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(mockWeth), address(tokenOut), AMOUNT, ERC_NET);
        bytes memory sig = _sign(USER_KEY, user, 0, s);

        uint256 wBefore = mockWeth.balanceOf(user);
        uint256 outBefore = tokenOut.balanceOf(user);
        uint256 relayerOut = tokenOut.balanceOf(relayer);

        vm.prank(relayer);
        assertEq(v2.swapFor(user, s, sig), ERC_NET);
        assertEq(mockWeth.balanceOf(user), wBefore - AMOUNT);
        assertEq(tokenOut.balanceOf(user) - outBefore, ERC_NET);
        assertEq(tokenOut.balanceOf(relayer), relayerOut);
    }

    function test_swapFor_wtaoToNative_pulls_the_signer() public {
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(mockWeth), NATIVE_TOKEN, AMOUNT, AMOUNT);
        s.recipientColdkey = EXPLICIT_COLDKEY;
        bytes memory sig = _sign(USER_KEY, user, 0, s);

        vm.mockCall(
            ISUBTENSOR_BALANCE_TRANSFER_ADDRESS,
            abi.encodeWithSelector(ISubtensorBalanceTransfer.transfer.selector, EXPLICIT_COLDKEY),
            abi.encode()
        );

        uint256 wBefore = mockWeth.balanceOf(user);
        vm.expectCall(
            ISUBTENSOR_BALANCE_TRANSFER_ADDRESS,
            AMOUNT,
            abi.encodeWithSelector(ISubtensorBalanceTransfer.transfer.selector, EXPLICIT_COLDKEY)
        );
        vm.prank(relayer);
        assertEq(v2.swapFor(user, s, sig), AMOUNT);
        assertEq(mockWeth.balanceOf(user), wBefore - AMOUNT);
    }

    function test_swapFor_wst_pulls_and_pays_the_signer() public {
        wstTao.mint(user, AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.WstTaoForErc20);
        s.vault = address(wstTao);
        s.tokenOut = address(mockWeth);
        s.minAmountOut = NET;
        bytes memory sig = _sign(USER_KEY, user, 0, s);

        uint256 before = mockWeth.balanceOf(user);
        vm.prank(relayer);
        assertEq(v2.swapFor(user, s, sig), NET);
        assertEq(mockWeth.balanceOf(user) - before, NET);
        assertEq(v2.userNonce(user), 1);
    }

    function test_swapFor_alphaOut_uses_signer_mapped_coldkey() public {
        uint256 stakeRao = NET / UNIT;
        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForAlpha);
        s.tokenIn = address(mockWeth);
        s.minAlphaOut = stakeRao;
        s.minAmountOut = stakeRao;
        s.recipientColdkey = bytes32(0);
        bytes memory sig = _sign(USER_KEY, user, 0, s);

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
        vm.prank(relayer);
        assertEq(v2.swapFor(user, s, sig), stakeRao);
        assertEq(v2.userNonce(user), 1);
    }

    function test_swapFor_erc20_for_gamma_credits_signed_deposit() public {
        vm.etch(IGAMMA_PRECOMPILE, address(new MockGammaPrecompile()).code);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setCredit(type(uint64).max);

        TaoAlphaSwapV2.SwapInstructions memory s = _ix(TaoAlphaSwapV2.SwapKind.Erc20ForGamma);
        s.tokenIn = address(tokenIn);
        s.depositHotkey = DEPOSIT;
        s.recipientColdkey = EXPLICIT_COLDKEY;
        s.minAmountOut = NET / 1e9;
        mockRouter.setAmountOutToReturn(AMOUNT);
        bytes memory sig = _sign(USER_KEY, user, 0, s);

        uint256 tokenBefore = tokenIn.balanceOf(user);
        vm.prank(relayer);
        assertEq(v2.swapFor(user, s, sig), NET / 1e9);
        assertEq(tokenIn.balanceOf(user), tokenBefore - AMOUNT);
        assertEq(v2.userNonce(user), 1);

        (, bytes32 owner, uint64 balance,,,) =
            IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(uint16(NETUID), DEPOSIT);
        assertEq(owner, EXPLICIT_COLDKEY);
        assertEq(balance, NET / 1e9);
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).transferCalls(), 1);
    }

    function test_swapFor_invalidateNonce_burns_outstanding_signature() public {
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), address(mockWeth), AMOUNT, NET);
        bytes memory sig = _sign(USER_KEY, user, 0, s);

        vm.expectEmit(true, false, false, true, address(v2));
        emit TaoAlphaSwapV2.NonceInvalidated(user, 1);
        vm.prank(user);
        v2.invalidateNonce();
        assertEq(v2.userNonce(user), 1);

        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidSignature.selector);
        vm.prank(relayer);
        v2.swapFor(user, s, sig);

        bytes memory next = _sign(USER_KEY, user, 1, s);
        vm.prank(relayer);
        assertEq(v2.swapFor(user, s, next), NET);
        assertEq(v2.userNonce(user), 2);
    }

    function test_swapFor_reverts_when_deadline_too_far() public {
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), address(mockWeth), AMOUNT, NET);
        s.deadline = uint32(block.timestamp + v2.MAX_SWAP_FOR_DEADLINE_DURATION() + 1);
        bytes memory sig = _sign(USER_KEY, user, 0, s);

        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__DeadlineTooFar.selector);
        vm.prank(relayer);
        v2.swapFor(user, s, sig);
        assertEq(v2.userNonce(user), 0);
    }

    function test_swapFor_reverts_when_user_param_does_not_match_signer() public {
        address other = vm.addr(OTHER_KEY);
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), address(mockWeth), AMOUNT, NET);

        bytes memory sigForUser = _sign(USER_KEY, user, 0, s);
        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidSignature.selector);
        vm.prank(relayer);
        v2.swapFor(other, s, sigForUser);

        bytes memory sigForOther = _sign(OTHER_KEY, other, 0, s);
        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidSignature.selector);
        vm.prank(relayer);
        v2.swapFor(user, s, sigForOther);
    }

    function test_swapFor_reverts_on_replay_bad_sig_and_deadline() public {
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), address(mockWeth), AMOUNT, NET);
        bytes memory sig = _sign(USER_KEY, user, 0, s);

        vm.prank(relayer);
        v2.swapFor(user, s, sig);

        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidSignature.selector);
        vm.prank(relayer);
        v2.swapFor(user, s, sig);

        bytes memory bad = _sign(OTHER_KEY, user, 1, s);
        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidSignature.selector);
        vm.prank(relayer);
        v2.swapFor(user, s, bad);

        TaoAlphaSwapV2.SwapInstructions memory expired = s;
        expired.deadline = uint32(block.timestamp - 1);
        bytes memory expiredSig = _sign(USER_KEY, user, 1, expired);
        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__TimestampPassed.selector);
        vm.prank(relayer);
        v2.swapFor(user, expired, expiredSig);
    }

    function test_swapFor_reverts_for_value_native_and_alpha_in() public {
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), address(mockWeth), AMOUNT, NET);
        bytes memory sig = _sign(USER_KEY, user, 0, s);

        vm.deal(relayer, 1);
        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
        vm.prank(relayer);
        v2.swapFor{value: 1}(user, s, sig);

        TaoAlphaSwapV2.SwapInstructions memory nativeIn = _erc20(NATIVE_TOKEN, address(tokenOut), AMOUNT, ERC_NET);
        bytes memory nativeSig = _sign(USER_KEY, user, 0, nativeIn);
        vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
        vm.prank(relayer);
        v2.swapFor(user, nativeIn, nativeSig);

        TaoAlphaSwapV2.SwapKind[5] memory forbidden = [
            TaoAlphaSwapV2.SwapKind.AlphaForErc20,
            TaoAlphaSwapV2.SwapKind.AlphaForWstAlpha,
            TaoAlphaSwapV2.SwapKind.AlphaForWstTao,
            TaoAlphaSwapV2.SwapKind.AlphaForWstAlphaOther,
            TaoAlphaSwapV2.SwapKind.AlphaForGamma
        ];
        for (uint256 i; i < forbidden.length; ++i) {
            TaoAlphaSwapV2.SwapInstructions memory a = _ix(forbidden[i]);
            a.delegatorHotkey = HOTKEY;
            a.minTaoOut = 1;
            bytes memory aSig = _sign(USER_KEY, user, 0, a);
            vm.expectRevert(TaoAlphaSwapV2.TaoAlphaSwapV2__InvalidCall.selector);
            vm.prank(relayer);
            v2.swapFor(user, a, aSig);
        }
    }

    function test_swap_still_pulls_and_pays_msg_sender() public {
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory s = _erc20(address(tokenIn), address(mockWeth), AMOUNT, NET);
        uint256 before = mockWeth.balanceOf(user);
        vm.prank(user);
        assertEq(v2.swap(s), NET);
        assertEq(mockWeth.balanceOf(user) - before, NET);
        assertEq(v2.userNonce(user), 0);
    }

    function test_swapFor_eip712_matches_hardcoded_vectors() public {
        assertEq(keccak256(bytes(SWAP_INSTRUCTIONS_TYPE)), EXPECTED_SWAP_INSTRUCTIONS_TYPEHASH);
        assertEq(keccak256(bytes(SWAP_FOR_TYPE)), EXPECTED_SWAP_FOR_TYPEHASH);
        assertEq(v2.SWAP_INSTRUCTIONS_TYPEHASH(), EXPECTED_SWAP_INSTRUCTIONS_TYPEHASH);
        assertEq(v2.SWAP_FOR_TYPEHASH(), EXPECTED_SWAP_FOR_TYPEHASH);

        TaoAlphaSwapV2.SwapInstructions memory s = _vectorInstructions();
        bytes32 instructionsHash = _hashInstructionsLocal(s);
        assertEq(instructionsHash, EXPECTED_INSTRUCTIONS_HASH);
        assertEq(v2.hashInstructions(s), EXPECTED_INSTRUCTIONS_HASH);

        bytes32 structHash = keccak256(abi.encode(EXPECTED_SWAP_FOR_TYPEHASH, user, uint256(0), instructionsHash));
        bytes32 digest = MessageHashUtils.toTypedDataHash(_domainSeparatorLocal(), structHash);
        assertEq(digest, MessageHashUtils.toTypedDataHash(v2.domainSeparator(), structHash));

        // A signature built only from the local (non-contract) hashing path must be accepted.
        mockRouter.setAmountOutToReturn(AMOUNT);
        TaoAlphaSwapV2.SwapInstructions memory live = _erc20(address(tokenIn), address(mockWeth), AMOUNT, NET);
        bytes memory sig = _sign(USER_KEY, user, 0, live);
        vm.prank(relayer);
        assertEq(v2.swapFor(user, live, sig), NET);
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

    function _vectorInstructions() private pure returns (TaoAlphaSwapV2.SwapInstructions memory s) {
        s.kind = TaoAlphaSwapV2.SwapKind.Erc20ForErc20;
        s.tokenIn = address(0xa11ce00000000000000000000000000000000001);
        s.tokenOut = address(0xA11CE00000000000000000000000000000000002);
        s.amountIn = 1 ether;
        s.minAmountOut = 0.9 ether;
        s.netuid = 7;
        s.vault = address(0xA11Ce00000000000000000000000000000000003);
        s.recipientColdkey = bytes32(uint256(0x4444444444444444444444444444444444444444444444444444444444444444));
        s.poolFee = 3000;
        s.deadline = 1_700_000_000;
        s.maxFeeBps = 100;
        s.minUnitsOut = 1000;
        s.minAlphaOut = 2000;
        s.minTaoOut = 3000;
        s.minStakeToUnstake = 4000;
        s.delegatorHotkey = bytes32(uint256(0x1111111111111111111111111111111111111111111111111111111111111111));
        s.netuidOut = 9;
        s.vaultOut = address(0xa11CE00000000000000000000000000000000004);
        s.depositHotkey = bytes32(uint256(0x5555555555555555555555555555555555555555555555555555555555555555));
    }

    function _sign(
        uint256 key,
        address signer,
        uint256 nonce,
        TaoAlphaSwapV2.SwapInstructions memory s
    ) private view returns (bytes memory) {
        bytes32 structHash =
            keccak256(abi.encode(keccak256(bytes(SWAP_FOR_TYPE)), signer, nonce, _hashInstructionsLocal(s)));
        bytes32 digest = MessageHashUtils.toTypedDataHash(_domainSeparatorLocal(), structHash);
        (uint8 v, bytes32 r, bytes32 s_) = vm.sign(key, digest);
        return abi.encodePacked(r, s_, v);
    }

    function _hashInstructionsLocal(
        TaoAlphaSwapV2.SwapInstructions memory s
    ) private pure returns (bytes32) {
        return keccak256(
            bytes.concat(
                abi.encode(
                    keccak256(bytes(SWAP_INSTRUCTIONS_TYPE)),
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

    function _domainSeparatorLocal() private view returns (bytes32) {
        return keccak256(
            abi.encode(EIP712_DOMAIN_TYPEHASH, keccak256("TaoAlphaSwapV2"), keccak256("1"), block.chainid, address(v2))
        );
    }
}
