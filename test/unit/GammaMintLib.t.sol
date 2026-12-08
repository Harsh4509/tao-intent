// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";

import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {IGammaPrecompile, IGAMMA_PRECOMPILE} from "../../src/interfaces/external/IGammaPrecompile.sol";
import {ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {GammaMintLib} from "../../src/libraries/GammaMintLib.sol";
import {MockGammaPrecompile} from "../mocks/MockGammaPrecompile.sol";
import {MockStakingPrecompile} from "../utils/MockStakingPrecompile.sol";

contract GammaMintLibHarness {
    function poolHotkey() public view returns (bytes32) {
        return keccak256(abi.encode(address(this), "gamma-pool"));
    }

    function mintTao(
        uint16 netuid,
        uint64 amountRao,
        uint64 minOut,
        bytes32 depositHotkey,
        bytes32 recipientColdkey
    ) external returns (uint256) {
        return GammaMintLib.mintTaoAndTransfer(poolHotkey(), netuid, amountRao, minOut, depositHotkey, recipientColdkey);
    }

    function mintStake(
        uint16 netuid,
        bytes32 stakeHotkey,
        uint64 alphaAmount,
        uint64 minOut,
        bytes32 depositHotkey,
        bytes32 recipientColdkey
    ) external returns (uint256) {
        return GammaMintLib.mintStakeAndTransfer(
            poolHotkey(), netuid, stakeHotkey, alphaAmount, minOut, depositHotkey, recipientColdkey
        );
    }

    function sweep(
        bytes32 hotkey,
        uint16 netuid,
        bytes32 toColdkey
    ) external {
        GammaMintLib.sweepDeposit(hotkey, netuid, toColdkey);
    }

    receive() external payable {}
}

contract GammaMintLibTest is Test {
    uint16 internal constant NETUID = 1;
    bytes32 internal constant HOTKEY = bytes32(uint256(0x1111));
    /// @dev Mapped coldkey of the harness (payer / pool owner).
    bytes32 internal constant SELF_COLDKEY = bytes32(uint256(0x2222));
    /// @dev User deposit owner — must differ from SELF_COLDKEY.
    bytes32 internal constant RECIPIENT = bytes32(uint256(0x4444));
    bytes32 internal constant STAKE_HOTKEY = bytes32(uint256(0x3333));

    GammaMintLibHarness internal harness;
    MockGammaPrecompile internal gamma;

    function setUp() public {
        gamma = new MockGammaPrecompile();
        vm.etch(IGAMMA_PRECOMPILE, address(gamma).code);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setCredit(type(uint64).max);
        vm.etch(ISTAKING_ADDRESS, address(new MockStakingPrecompile()).code);
        vm.deal(ISTAKING_ADDRESS, 100 ether);

        harness = new GammaMintLibHarness();
        // Spare above ED so full debit is possible when requested.
        vm.deal(address(harness), 10 ether + MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).EXISTENTIAL_DEPOSIT_WEI());
        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(harness)),
            abi.encode(SELF_COLDKEY)
        );
    }

    function test_mintTaoAndTransfer_credits_the_deposit_via_pool_hotkey() public {
        uint256 beforeWei = address(harness).balance;
        uint64 beforeFree = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaBalance(NETUID, RECIPIENT);
        uint256 delta = harness.mintTao(NETUID, 1e9, 1, HOTKEY, RECIPIENT);
        assertEq(delta, 1e9);
        (,, uint64 bal,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(NETUID, HOTKEY);
        assertEq(bal, 1e9);
        assertEq(address(harness).balance, beforeWei - 1e9 * 1e9);
        assertEq(IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaBalance(NETUID, RECIPIENT), beforeFree);
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).lastMintHotkey(), harness.poolHotkey());
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).lastTransferOriginHotkey(), harness.poolHotkey());
        (bool poolExists,,,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(NETUID, harness.poolHotkey());
        assertFalse(poolExists);
    }

    function test_mintTao_succeeds_when_payer_holds_exactly_msg_value_under_ed() public {
        uint256 value = uint256(1e9) * 1e9;
        vm.deal(address(harness), value);
        uint256 delta = harness.mintTao(NETUID, 1e9, 1, HOTKEY, RECIPIENT);
        assertEq(delta, 1e9);
        assertEq(address(harness).balance, MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).EXISTENTIAL_DEPOSIT_WEI());
    }

    function test_mintTao_reverts_on_over_debit() public {
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setForceOverDebit(true);
        vm.expectRevert(GammaMintLib.GammaMintLib__DebitMismatch.selector);
        harness.mintTao(NETUID, 1e9, 1, HOTKEY, RECIPIENT);
    }

    function test_mintTao_reverts_when_native_debit_is_skipped() public {
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setSkipNativeDebit(true);
        vm.expectRevert(GammaMintLib.GammaMintLib__DebitMismatch.selector);
        harness.mintTao(NETUID, 1e9, 1, HOTKEY, RECIPIENT);
    }

    function test_mintStakeAndTransfer_burns_stake_and_credits_the_deposit() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).creditStake(STAKE_HOTKEY, SELF_COLDKEY, NETUID, 500);
        uint256 delta = harness.mintStake(NETUID, STAKE_HOTKEY, 500, 1, HOTKEY, RECIPIENT);
        assertEq(delta, 500);
        assertEq(MockStakingPrecompile(payable(ISTAKING_ADDRESS)).getStake(STAKE_HOTKEY, SELF_COLDKEY, NETUID), 0);
        (bool poolExists,,,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(NETUID, harness.poolHotkey());
        assertFalse(poolExists);
    }

    function test_mintStake_accepts_minus_one_burn() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).creditStake(STAKE_HOTKEY, SELF_COLDKEY, NETUID, 500);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setStakeBurnDelta(-1);
        uint256 delta = harness.mintStake(NETUID, STAKE_HOTKEY, 500, 1, HOTKEY, RECIPIENT);
        assertEq(delta, 500);
        assertEq(MockStakingPrecompile(payable(ISTAKING_ADDRESS)).getStake(STAKE_HOTKEY, SELF_COLDKEY, NETUID), 1);
    }

    function test_mintTao_reverts_on_foreign_deposit_preflight() public {
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).seedDeposit(NETUID, HOTKEY, bytes32(uint256(0xBAD)), 1);
        vm.expectRevert(GammaMintLib.GammaMintLib__InvalidDeposit.selector);
        harness.mintTao(NETUID, 1e9, 1, HOTKEY, RECIPIENT);
    }

    function test_mintStake_reverts_when_stake_burn_is_skipped() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).creditStake(STAKE_HOTKEY, SELF_COLDKEY, NETUID, 500);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setSkipStakeBurn(true);
        vm.expectRevert(GammaMintLib.GammaMintLib__DebitMismatch.selector);
        harness.mintStake(NETUID, STAKE_HOTKEY, 500, 1, HOTKEY, RECIPIENT);
    }

    function test_mintStake_accepts_plus_one_burn() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).creditStake(STAKE_HOTKEY, SELF_COLDKEY, NETUID, 501);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setStakeBurnDelta(1);
        uint256 delta = harness.mintStake(NETUID, STAKE_HOTKEY, 500, 1, HOTKEY, RECIPIENT);
        assertEq(delta, 500);
        assertEq(MockStakingPrecompile(payable(ISTAKING_ADDRESS)).getStake(STAKE_HOTKEY, SELF_COLDKEY, NETUID), 0);
    }

    function test_mintStake_reverts_on_over_burn_by_two() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).creditStake(STAKE_HOTKEY, SELF_COLDKEY, NETUID, 502);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setStakeBurnDelta(2);
        vm.expectRevert(GammaMintLib.GammaMintLib__DebitMismatch.selector);
        harness.mintStake(NETUID, STAKE_HOTKEY, 500, 1, HOTKEY, RECIPIENT);
    }

    function test_mintStake_reverts_on_under_burn_by_two() public {
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).creditStake(STAKE_HOTKEY, SELF_COLDKEY, NETUID, 500);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setStakeBurnDelta(-2);
        vm.expectRevert(GammaMintLib.GammaMintLib__DebitMismatch.selector);
        harness.mintStake(NETUID, STAKE_HOTKEY, 500, 1, HOTKEY, RECIPIENT);
    }

    function test_mintTao_reverts_on_self_recipient() public {
        vm.expectRevert(GammaMintLib.GammaMintLib__SelfRecipient.selector);
        harness.mintTao(NETUID, 1e9, 1, HOTKEY, SELF_COLDKEY);
    }

    function test_sweepDeposit_moves_owned_balance_to_free() public {
        bytes32 otherCold = bytes32(uint256(0x9999));
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).seedDeposit(NETUID, HOTKEY, SELF_COLDKEY, 100);
        harness.sweep(HOTKEY, NETUID, otherCold);
        (bool exists,,,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(NETUID, HOTKEY);
        assertFalse(exists);
        assertEq(IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaBalance(NETUID, otherCold), 100);
    }

    function test_sweepDeposit_reverts_on_zero_or_self_or_foreign() public {
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).seedDeposit(NETUID, HOTKEY, SELF_COLDKEY, 100);

        vm.expectRevert(GammaMintLib.GammaMintLib__InvalidDeposit.selector);
        harness.sweep(HOTKEY, NETUID, bytes32(0));

        vm.expectRevert(GammaMintLib.GammaMintLib__InvalidDeposit.selector);
        harness.sweep(HOTKEY, NETUID, SELF_COLDKEY);

        bytes32 foreignHotkey = bytes32(uint256(0xABCD));
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).seedDeposit(NETUID, foreignHotkey, RECIPIENT, 50);
        vm.expectRevert(GammaMintLib.GammaMintLib__InvalidDeposit.selector);
        harness.sweep(foreignHotkey, NETUID, RECIPIENT);
    }

    function test_mintTao_reverts_when_transfer_credits_a_foreign_owner() public {
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setForcedOwner(bytes32(uint256(0xBAD)));
        vm.expectRevert(GammaMintLib.GammaMintLib__InvalidDeposit.selector);
        harness.mintTao(NETUID, 1e9, 1, HOTKEY, RECIPIENT);
    }

    function test_mintTao_reverts_when_transfer_amount_diverges() public {
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setTransferAmountOverride(1);
        vm.expectRevert(GammaMintLib.GammaMintLib__TransferMismatch.selector);
        harness.mintTao(NETUID, 1e9, 1, HOTKEY, RECIPIENT);
    }

    /// @dev Leftover gamma already at the pool hotkey stays there: only the mint's own credit
    ///      (pool balance delta) moves to the recipient.
    function test_mintTao_forwards_only_the_pool_delta_when_pool_holds_leftover() public {
        MockGammaPrecompile mock = MockGammaPrecompile(payable(IGAMMA_PRECOMPILE));
        bytes32 pool = harness.poolHotkey();
        mock.seedDeposit(NETUID, pool, SELF_COLDKEY, 2e8);
        uint256 delta = harness.mintTao(NETUID, 1e9, 1, HOTKEY, RECIPIENT);
        assertEq(delta, mock.lastCredited());
        assertEq(delta, 1e9);
        (,, uint64 bal,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(NETUID, HOTKEY);
        assertEq(bal, 1e9);
        (bool poolExists,, uint64 poolBal,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(NETUID, pool);
        assertTrue(poolExists);
        assertEq(poolBal, 2e8);
    }

    function test_mintStake_forwards_only_the_pool_delta_when_pool_holds_leftover() public {
        MockGammaPrecompile mock = MockGammaPrecompile(payable(IGAMMA_PRECOMPILE));
        bytes32 pool = harness.poolHotkey();
        mock.seedDeposit(NETUID, pool, SELF_COLDKEY, 2e8);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).creditStake(STAKE_HOTKEY, SELF_COLDKEY, NETUID, 500);
        uint256 delta = harness.mintStake(NETUID, STAKE_HOTKEY, 500, 1, HOTKEY, RECIPIENT);
        assertEq(delta, mock.lastCredited());
        assertEq(delta, 500);
        (,, uint64 bal,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(NETUID, HOTKEY);
        assertEq(bal, 500);
        (bool poolExists,, uint64 poolBal,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(NETUID, pool);
        assertTrue(poolExists);
        assertEq(poolBal, 2e8);
    }

    function test_mintTao_reverts_when_pool_hotkey_deposit_is_foreign() public {
        bytes32 pool = harness.poolHotkey();
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).seedDeposit(NETUID, pool, bytes32(uint256(0xBAD)), 1);
        vm.expectRevert(GammaMintLib.GammaMintLib__InvalidDeposit.selector);
        harness.mintTao(NETUID, 1e9, 1, HOTKEY, RECIPIENT);
    }

    function test_mintStake_reverts_when_pool_hotkey_deposit_is_foreign() public {
        bytes32 pool = harness.poolHotkey();
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).seedDeposit(NETUID, pool, bytes32(uint256(0xBAD)), 1);
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).creditStake(STAKE_HOTKEY, SELF_COLDKEY, NETUID, 500);
        vm.expectRevert(GammaMintLib.GammaMintLib__InvalidDeposit.selector);
        harness.mintStake(NETUID, STAKE_HOTKEY, 500, 1, HOTKEY, RECIPIENT);
    }

    function test_mintTao_reverts_when_credited_delta_is_zero() public {
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setCredit(0);
        vm.expectRevert(GammaMintLib.GammaMintLib__InvalidAmount.selector);
        harness.mintTao(NETUID, 1e9, 0, HOTKEY, RECIPIENT);
    }
}
