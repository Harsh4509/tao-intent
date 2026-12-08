// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Test} from "forge-std/Test.sol";

import {TaoGammaMintHelper} from "../../src/contracts/TaoGammaMintHelper.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {IGammaPrecompile, IGAMMA_PRECOMPILE} from "../../src/interfaces/external/IGammaPrecompile.sol";
import {ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {INEURON_ADDRESS} from "../../src/interfaces/external/INeuronPrecompile.sol";
import {GammaPoolHotkeyLib} from "../../src/libraries/GammaPoolHotkeyLib.sol";
import {MockGammaPrecompile} from "../mocks/MockGammaPrecompile.sol";
import {MockNeuronPrecompile} from "../mocks/MockNeuronPrecompile.sol";
import {MockStakingPrecompile} from "../utils/MockStakingPrecompile.sol";
import {NeuronEtch} from "../utils/NeuronEtch.sol";

/// @dev Minimal consumer so unit tests can satisfy the bidirectional bind check.
contract MockGammaHelperConsumer {
    address public i_gammaHelper;

    constructor(
        address helper_
    ) {
        i_gammaHelper = helper_;
    }
}

contract TaoGammaMintHelperTest is Test {
    uint16 internal constant NETUID = 1;
    uint64 internal constant AMOUNT_RAO = 1e9;
    bytes32 internal constant HOTKEY = bytes32(uint256(0x1111));
    bytes32 internal constant SELF_COLDKEY = bytes32(uint256(0x2222));
    bytes32 internal constant RECIPIENT = bytes32(uint256(0x4444));

    TaoGammaMintHelper internal helper;
    MockGammaPrecompile internal gamma;
    MockGammaHelperConsumer internal settlerConsumer;

    address internal owner = makeAddr("owner");
    address internal settler;
    address internal stranger = makeAddr("stranger");
    address internal recoverTo = makeAddr("recoverTo");

    function setUp() public {
        gamma = new MockGammaPrecompile();
        vm.etch(IGAMMA_PRECOMPILE, address(gamma).code);
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).setCredit(type(uint64).max);
        vm.etch(ISTAKING_ADDRESS, address(new MockStakingPrecompile()).code);
        vm.deal(ISTAKING_ADDRESS, 100 ether);
        NeuronEtch.etch();

        helper = new TaoGammaMintHelper(owner);
        settlerConsumer = new MockGammaHelperConsumer(address(helper));
        settler = address(settlerConsumer);
        vm.prank(owner);
        helper.setSettler(settler);

        vm.mockCall(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, address(helper)),
            abi.encode(SELF_COLDKEY)
        );
    }

    function test_mintTaoAndTransfer_onlySettler() public {
        uint256 value = uint256(AMOUNT_RAO) * 1e9;
        vm.deal(stranger, value);
        vm.expectRevert(TaoGammaMintHelper.TaoGammaMintHelper__OnlySettler.selector);
        vm.prank(stranger);
        helper.mintTaoAndTransfer{value: value}(NETUID, AMOUNT_RAO, 1, HOTKEY, RECIPIENT);
    }

    function test_mintTaoAndTransfer_exactValue() public {
        uint256 value = uint256(AMOUNT_RAO) * 1e9;
        vm.deal(settler, value + 1);

        vm.expectRevert(TaoGammaMintHelper.TaoGammaMintHelper__InvalidValue.selector);
        vm.prank(settler);
        helper.mintTaoAndTransfer{value: value + 1}(NETUID, AMOUNT_RAO, 1, HOTKEY, RECIPIENT);

        vm.expectRevert(TaoGammaMintHelper.TaoGammaMintHelper__InvalidValue.selector);
        vm.prank(settler);
        helper.mintTaoAndTransfer{value: value - 1}(NETUID, AMOUNT_RAO, 1, HOTKEY, RECIPIENT);
    }

    function test_mintTaoAndTransfer_credits_deposit() public {
        uint256 value = uint256(AMOUNT_RAO) * 1e9;
        vm.deal(settler, value);

        vm.prank(settler);
        uint256 delta = helper.mintTaoAndTransfer{value: value}(NETUID, AMOUNT_RAO, 1, HOTKEY, RECIPIENT);

        assertEq(delta, AMOUNT_RAO);
        (,, uint64 bal,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(NETUID, HOTKEY);
        assertEq(bal, AMOUNT_RAO);
        assertEq(address(helper).balance, MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).EXISTENTIAL_DEPOSIT_WEI());
        assertEq(helper.i_poolHotkey(), keccak256(abi.encode(address(helper), "gamma-pool")));
        assertEq(MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).lastMintHotkey(), helper.i_poolHotkey());
        (bool poolExists,,,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(NETUID, helper.i_poolHotkey());
        assertFalse(poolExists);
    }

    function test_constructor_reverts_when_pool_hotkey_already_owned() public {
        address predicted = vm.computeCreateAddress(address(this), vm.getNonce(address(this)));
        bytes32 pool = keccak256(abi.encode(predicted, "gamma-pool"));
        // Subtensor associate is a no-op success when owned; constructor must still fail Owner check.
        MockNeuronPrecompile(payable(INEURON_ADDRESS)).setOwner(pool, bytes32(uint256(0xBAD)));
        vm.expectRevert(GammaPoolHotkeyLib.GammaPoolHotkeyLib__OwnerMismatch.selector);
        new TaoGammaMintHelper(owner);
    }

    function test_setSettler_once() public {
        TaoGammaMintHelper fresh = new TaoGammaMintHelper(owner);
        MockGammaHelperConsumer freshSettler = new MockGammaHelperConsumer(address(fresh));

        vm.expectRevert(TaoGammaMintHelper.TaoGammaMintHelper__ZeroAddress.selector);
        vm.prank(owner);
        fresh.setSettler(address(0));

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        vm.prank(stranger);
        fresh.setSettler(address(freshSettler));

        // Consumer pointing at a different helper must fail the bidirectional check.
        MockGammaHelperConsumer wrong = new MockGammaHelperConsumer(address(helper));
        vm.expectRevert(TaoGammaMintHelper.TaoGammaMintHelper__InvalidSettler.selector);
        vm.prank(owner);
        fresh.setSettler(address(wrong));

        vm.prank(owner);
        fresh.setSettler(address(freshSettler));
        assertEq(fresh.settler(), address(freshSettler));

        MockGammaHelperConsumer other = new MockGammaHelperConsumer(address(fresh));
        vm.expectRevert(TaoGammaMintHelper.TaoGammaMintHelper__SettlerAlreadySet.selector);
        vm.prank(owner);
        fresh.setSettler(address(other));
    }

    function test_recoverNative_owner_and_nonOwner() public {
        // Force native onto the helper (no open receive).
        vm.deal(address(helper), 1 ether);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        vm.prank(stranger);
        helper.recoverNative(recoverTo);

        vm.expectRevert(TaoGammaMintHelper.TaoGammaMintHelper__ZeroAddress.selector);
        vm.prank(owner);
        helper.recoverNative(address(0));

        uint256 beforeBal = recoverTo.balance;
        vm.prank(owner);
        helper.recoverNative(recoverTo);
        assertEq(address(helper).balance, 0);
        assertEq(recoverTo.balance, beforeBal + 1 ether);
    }

    function test_sweepGammaDeposit_owner_only_and_drains() public {
        bytes32 treasury = bytes32(uint256(0x9999));
        MockGammaPrecompile(payable(IGAMMA_PRECOMPILE)).seedDeposit(NETUID, HOTKEY, SELF_COLDKEY, 77);

        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableUnauthorizedAccount.selector, stranger));
        vm.prank(stranger);
        helper.sweepGammaDeposit(HOTKEY, NETUID, treasury);

        vm.prank(owner);
        helper.sweepGammaDeposit(HOTKEY, NETUID, treasury);

        (bool exists,,,,,) = IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaDeposit(NETUID, HOTKEY);
        assertFalse(exists);
        assertEq(IGammaPrecompile(IGAMMA_PRECOMPILE).getGammaBalance(NETUID, treasury), 77);
    }

    function test_receive_and_fallback_revert() public {
        vm.deal(stranger, 1 ether);
        vm.prank(stranger);
        (bool okReceive,) = address(helper).call{value: 1}("");
        assertFalse(okReceive);

        vm.prank(stranger);
        (bool okFallback,) = address(helper).call{value: 1}(hex"dead");
        assertFalse(okFallback);
    }

    function test_constructor_reverts_for_zero_owner() public {
        vm.expectRevert(abi.encodeWithSelector(Ownable.OwnableInvalidOwner.selector, address(0)));
        new TaoGammaMintHelper(address(0));
    }
}
