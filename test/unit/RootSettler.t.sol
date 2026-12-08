// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {IAccessControl} from "@openzeppelin/contracts/access/IAccessControl.sol";
import {OFTComposeMsgCodec} from "@layerzerolabs/lz-evm-oapp-v2/contracts/oft/libs/OFTComposeMsgCodec.sol";

import {Pausable} from "@openzeppelin/contracts/utils/Pausable.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";
import {RootSettler} from "../../src/contracts/RootSettler.sol";
import {IRootSettler} from "../../src/interfaces/IRootSettler.sol";

contract RootSettlerTest is Test {
    RootSettler public settler;
    MockUSDC public usdc;

    // Hardcoded address from the contract
    bytes32 constant USDC_ADDR = bytes32(uint256(uint160(0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913)));

    address public admin = makeAddr("admin");
    /// @dev Must match `msg.sender` for `lzCompose` (LayerZero endpoint).
    address public lzEndpoint = makeAddr("lzEndpoint");
    /// @dev Must match `lzCompose` `from` (trusted OFT/OApp).
    address public trustedComposeOApp = makeAddr("trustedComposeOApp");
    address public proposer = makeAddr("proposer");
    address public disputer = makeAddr("disputer");
    address public solver1 = makeAddr("solver1");
    address public solver2 = makeAddr("solver2");
    address public chainSettler = makeAddr("chainSettler");
    /// @dev Holds `PAUSER_ROLE` only; never `DEFAULT_ADMIN_ROLE`.
    address public pauser = makeAddr("pauser");
    address public feeClaimer = makeAddr("feeClaimer");

    bytes32 public constant DEFAULT_ADMIN_ROLE = 0x00;
    bytes32 public constant PROPOSER_ROLE = keccak256("PROPOSER_ROLE");
    bytes32 public constant DISPUTE_RESOLVER_ROLE = keccak256("DISPUTE_RESOLVER_ROLE");
    bytes32 public constant PAUSER_ROLE = keccak256("PAUSER_ROLE");
    bytes32 public constant FEE_CLAIMER_ROLE = keccak256("FEE_CLAIMER_ROLE");

    bytes32 public REWARDS_ROOT;
    bytes32[] public SOLVER1_PROOF;
    bytes32[] public SOLVER2_PROOF;
    uint256 public CLAIM_AMOUNT1;
    uint256 public CLAIM_AMOUNT2;

    uint256[] public supportedChains;

    uint256 bondAmount = 1000e6;
    uint256 solver1AmountToClaim = 10e6;
    uint256 solver2AmountToClaim = 20e6;
    uint32 internal constant TEST_SRC_EID = 40_231;

    function setUp() public {
        string memory root = vm.projectRoot();
        string memory path = string.concat(root, "/test/rewards_data.json");
        string memory json = vm.readFile(path);

        // For now we only use Ethereum
        string memory key = string.concat("$.", "1");
        REWARDS_ROOT = vm.parseJsonBytes32(json, string.concat(key, ".root"));
        SOLVER1_PROOF = vm.parseJsonBytes32Array(json, string.concat(key, ".solver1_proof"));
        SOLVER2_PROOF = vm.parseJsonBytes32Array(json, string.concat(key, ".solver2_proof"));
        CLAIM_AMOUNT1 = vm.parseJsonUint(json, string.concat(key, ".solver1_amount")); // 10 USDC
        CLAIM_AMOUNT2 = vm.parseJsonUint(json, string.concat(key, ".solver2_amount")); // 20 USDC

        vm.startPrank(admin);
        settler = new RootSettler(address(uint160(uint256(USDC_ADDR))), admin, lzEndpoint, trustedComposeOApp);
        supportedChains = settler.getSupportedChains();
        vm.stopPrank();

        MockUSDC mockImplementation = new MockUSDC();
        vm.etch(address(settler.i_bondToken()), address(mockImplementation).code);
        usdc = MockUSDC(address(settler.i_bondToken()));

        usdc.mint(proposer, 10_000e6);
        usdc.mint(disputer, 10_000e6);

        // Approve contract
        vm.prank(proposer);
        usdc.approve(address(settler), type(uint256).max);

        vm.prank(disputer);
        usdc.approve(address(settler), type(uint256).max);

        // lzCompose tests encode `fromChain` 5; RootSettler requires chainSettlers[5] == composeFrom.
        vm.prank(admin);
        settler.setChainSettler(5, chainSettler);

        // Dedicated pauser: can pause, cannot unpause.
        vm.prank(admin);
        settler.grantRole(PAUSER_ROLE, pauser);
    }

    function _encodeLzComposeMessage(
        address composeFromSource,
        uint256 fromChain,
        uint256 bundleId_,
        uint256 sentAtTimestamp,
        uint256 paymentAmount,
        uint256 feeAmount,
        uint256 actualReceivedAmount
    ) internal pure returns (bytes memory) {
        bytes memory composePayload = abi.encode(fromChain, bundleId_, sentAtTimestamp, paymentAmount, feeAmount);
        bytes memory composed = abi.encodePacked(bytes32(uint256(uint160(composeFromSource))), composePayload);
        return OFTComposeMsgCodec.encode(1, TEST_SRC_EID, actualReceivedAmount, composed);
    }

    /* =================================================================================
                                    CONFIGURATION TESTS
       ================================================================================= */

    function testInitialState() public view {
        assertEq(settler.bondAmount(), 1000e6);
        assertEq(settler.liveness(), 7200);
        assertTrue(settler.hasRole(DEFAULT_ADMIN_ROLE, admin));
        assertEq(settler.i_layerZeroEndpoint(), lzEndpoint);
        assertEq(settler.i_trustedComposeOApp(), trustedComposeOApp);
    }

    function test_constructor_reverts_when_usdc_address_zero() public {
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        new RootSettler(address(0), admin, lzEndpoint, trustedComposeOApp);
    }

    function test_constructor_reverts_when_default_admin_zero() public {
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        new RootSettler(address(uint160(uint256(USDC_ADDR))), address(0), lzEndpoint, trustedComposeOApp);
    }

    function test_constructor_reverts_when_layer_zero_endpoint_zero() public {
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        new RootSettler(address(uint160(uint256(USDC_ADDR))), admin, address(0), trustedComposeOApp);
    }

    function test_constructor_reverts_when_trusted_compose_oapp_zero() public {
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        new RootSettler(address(uint160(uint256(USDC_ADDR))), admin, lzEndpoint, address(0));
    }

    /* =================================================================================
                            fundsReceived & lzCompose tests
       ================================================================================= */

    function test_fundsReceived_emits_event_when_caller_has_role() public {
        vm.startPrank(admin);
        settler.grantRole(settler.FUNDS_RECEIVED_CALLER(), admin);
        vm.stopPrank();

        uint256 fromChain = 1;
        uint256 sentAt = block.timestamp;
        uint256 bundleId_ = 1;
        uint256 paymentAmount = 100e6;
        uint256 feeAmount = 10e6;
        usdc.mint(address(settler), paymentAmount + feeAmount);
        bytes32 transferKey = keccak256(abi.encode(admin, fromChain, bundleId_, sentAt, paymentAmount, feeAmount));
        vm.prank(admin);
        vm.expectEmit(true, true, false, true);
        emit IRootSettler.FundsReceived(
            transferKey, fromChain, bundleId_, sentAt, paymentAmount, feeAmount, paymentAmount + feeAmount
        );
        settler.fundsReceived(fromChain, bundleId_, sentAt, paymentAmount, feeAmount);
    }

    function test_fundsReceived_reverts_when_caller_lacks_role() public {
        vm.prank(proposer);
        vm.expectRevert();
        settler.fundsReceived(1, 1, block.timestamp, 100e6, 0);
    }

    function test_lzCompose_emits_FundsReceived_when_endpoint_and_trusted_from() public {
        uint256 fromChain = 5;
        uint256 bundleId_ = 1;
        uint256 sentAt = 1_700_000_000;
        uint256 paymentAmount = 200e6;
        uint256 feeAmount = 20e6;
        bytes memory message = _encodeLzComposeMessage(
            chainSettler, fromChain, bundleId_, sentAt, paymentAmount, feeAmount, paymentAmount + feeAmount
        );
        usdc.mint(address(settler), paymentAmount + feeAmount);

        bytes32 transferKey = keccak256("lz-compose-transfer");
        vm.prank(lzEndpoint);
        vm.expectEmit(true, true, false, true);
        emit IRootSettler.FundsReceived(
            transferKey, fromChain, bundleId_, sentAt, paymentAmount, feeAmount, paymentAmount + feeAmount
        );
        settler.lzCompose(trustedComposeOApp, transferKey, message, address(0), "");
    }

    /// @dev composeFrom inside the OFT compose wire format must match chainSettlers[fromChain] (source FullSettler).
    function test_lzCompose_reverts_when_composeFrom_in_message_is_not_trusted_settler() public {
        address untrustedComposeFrom = makeAddr("untrustedComposeFrom");

        uint256 fromChain = 5;
        uint256 bundleId_ = 1;
        uint256 sentAt = 1_700_000_000;
        uint256 paymentAmount = 200e6;
        uint256 feeAmount = 20e6;
        uint256 actualReceivedAmount = paymentAmount + feeAmount;

        bytes memory message = _encodeLzComposeMessage(
            untrustedComposeFrom, fromChain, bundleId_, sentAt, paymentAmount, feeAmount, actualReceivedAmount
        );

        vm.prank(lzEndpoint);
        vm.expectRevert(IRootSettler.RootSettler__InvalidLzComposeFrom.selector);
        settler.lzCompose(trustedComposeOApp, bytes32(0), message, address(0), "");
    }

    function test_lzCompose_reverts_when_caller_not_layer_zero_endpoint() public {
        bytes memory message = _encodeLzComposeMessage(chainSettler, 5, 1, block.timestamp, 200e6, 0, 200e6);
        vm.prank(proposer);
        vm.expectRevert(IRootSettler.RootSettler__InvalidLayerZeroEndpoint.selector);
        settler.lzCompose(trustedComposeOApp, bytes32(0), message, address(0), "");
    }

    function test_lzCompose_reverts_when_from_not_trusted_oapp() public {
        bytes memory message = _encodeLzComposeMessage(chainSettler, 5, 1, block.timestamp, 200e6, 0, 200e6);
        vm.prank(lzEndpoint);
        vm.expectRevert(IRootSettler.RootSettler__InvalidComposeFrom.selector);
        settler.lzCompose(makeAddr("otherOApp"), bytes32(0), message, address(0), "");
    }

    function test_fundsReceived_tracks_bundle_payment_and_fees() public {
        vm.startPrank(admin);
        settler.grantRole(settler.FUNDS_RECEIVED_CALLER(), admin);
        vm.stopPrank();

        uint256 bundleId_ = 1;
        uint256 paymentAmount = 100e6;
        uint256 feeAmount = 7e6;
        usdc.mint(address(settler), paymentAmount + feeAmount);

        vm.prank(admin);
        settler.fundsReceived(block.chainid, bundleId_, block.timestamp, paymentAmount, feeAmount);

        assertEq(settler.totalAvailablePayment(), paymentAmount);
        assertEq(settler.totalAvailableFees(), feeAmount);
    }

    function test_fundsReceived_reverts_on_duplicate() public {
        vm.startPrank(admin);
        settler.grantRole(settler.FUNDS_RECEIVED_CALLER(), admin);
        vm.stopPrank();

        uint256 fromChain = block.chainid;
        uint256 bundleId_ = 1;
        uint256 sentAt = block.timestamp;
        uint256 paymentAmount = 100e6;
        uint256 feeAmount = 7e6;
        usdc.mint(address(settler), (paymentAmount + feeAmount) * 2);

        vm.startPrank(admin);
        settler.fundsReceived(fromChain, bundleId_, sentAt, paymentAmount, feeAmount);

        assertEq(settler.totalAvailablePayment(), paymentAmount);
        assertEq(settler.totalAvailableFees(), feeAmount);

        vm.expectRevert(IRootSettler.RootSettler__AlreadyAccounted.selector);
        settler.fundsReceived(fromChain, bundleId_, sentAt, paymentAmount, feeAmount);
        vm.stopPrank();

        assertEq(settler.totalAvailablePayment(), paymentAmount);
        assertEq(settler.totalAvailableFees(), feeAmount);
    }

    function test_lzCompose_shortfall_is_absorbed_by_message_fees_first() public {
        uint256 bundleId_ = 1;
        uint256 paymentAmount = 100e6;
        uint256 feeAmount = 20e6;
        uint256 actualReceived = 110e6; // 10e6 shortfall consumed from message fees
        bytes memory message = _encodeLzComposeMessage(
            chainSettler, 5, bundleId_, block.timestamp, paymentAmount, feeAmount, actualReceived
        );
        usdc.mint(address(settler), actualReceived);

        vm.prank(lzEndpoint);
        settler.lzCompose(trustedComposeOApp, bytes32(0), message, address(0), "");

        assertEq(settler.totalAvailablePayment(), paymentAmount);
        assertEq(settler.totalAvailableFees(), 10e6);
    }

    function test_lzCompose_reverts_when_shortfall_exceeds_message_fees() public {
        uint256 bundleId_ = 1;
        uint256 paymentAmount = 100e6;
        uint256 feeAmount = 5e6;
        uint256 actualReceived = 90e6; // 15e6 shortfall -> 5 from message fees, remaining 10e6 should revert
        bytes memory message = _encodeLzComposeMessage(
            chainSettler, 5, bundleId_, block.timestamp, paymentAmount, feeAmount, actualReceived
        );
        usdc.mint(address(settler), actualReceived);

        vm.prank(lzEndpoint);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.lzCompose(trustedComposeOApp, bytes32(0), message, address(0), "");
    }

    function test_setChainSettler_sets_mapping_when_admin() public {
        uint256 chainId = 5;
        address settlerAddress = makeAddr("srcSettler");

        vm.prank(admin);
        settler.setChainSettler(chainId, settlerAddress);

        assertEq(settler.chainSettlers(chainId), settlerAddress);
    }

    function test_setChainSettler_reverts_when_not_admin() public {
        vm.prank(proposer);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, proposer, DEFAULT_ADMIN_ROLE
            )
        );
        settler.setChainSettler(5, makeAddr("srcSettler"));
    }

    function test_setChainSettler_reverts_when_chainId_is_0() public {
        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.setChainSettler(0, makeAddr("srcSettler"));
    }

    function testSetLiveness() public {
        vm.prank(admin);
        settler.setLiveness(3600);
        assertEq(settler.liveness(), 3600);
    }

    function testRevertSetLivenessNotAdmin() public {
        vm.prank(proposer);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, proposer, DEFAULT_ADMIN_ROLE
            )
        );
        settler.setLiveness(3600);
    }

    function testRevertSetLivenessTooLowInvalidValue() public {
        uint32 minLiveness = settler.MIN_LIVENESS();
        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.setLiveness(minLiveness - 1);
    }

    function testRevertSetLivenessTooBigInvalidValue() public {
        uint32 maxLiveness = settler.MAX_LIVENESS();
        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.setLiveness(maxLiveness + 1);
    }

    function testSetBond() public {
        vm.prank(admin);
        settler.setBond(2000e6);
        assertEq(settler.bondAmount(), 2000e6);
    }

    function test_withdrawFees_success() public {
        vm.startPrank(admin);
        settler.grantRole(settler.FUNDS_RECEIVED_CALLER(), admin);
        settler.grantRole(FEE_CLAIMER_ROLE, feeClaimer);
        vm.stopPrank();

        uint256 feeAmount = 15e6;
        uint256 withdrawAmount = 6e6;
        address feeRecipient = makeAddr("feeRecipient");
        usdc.mint(address(settler), feeAmount);

        vm.prank(admin);
        settler.fundsReceived(block.chainid, 1, block.timestamp, 0, feeAmount);
        assertEq(settler.totalAvailableFees(), feeAmount);

        uint256 recipientBefore = usdc.balanceOf(feeRecipient);
        vm.prank(feeClaimer);
        settler.withdrawFees(feeRecipient, withdrawAmount);

        assertEq(usdc.balanceOf(feeRecipient), recipientBefore + withdrawAmount);
        assertEq(settler.totalAvailableFees(), feeAmount - withdrawAmount);
    }

    function test_withdrawFees_reverts_if_not_fee_claimer() public {
        vm.prank(proposer);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, proposer, FEE_CLAIMER_ROLE)
        );
        settler.withdrawFees(proposer, 1);
    }

    function test_withdrawFees_reverts_if_amount_exceeds_available_fees() public {
        vm.prank(admin);
        settler.grantRole(FEE_CLAIMER_ROLE, feeClaimer);

        vm.prank(feeClaimer);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.withdrawFees(admin, 1);
    }

    function test_withdrawFees_reverts_if_admin_without_fee_claimer_role() public {
        vm.prank(admin);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, admin, FEE_CLAIMER_ROLE)
        );
        settler.withdrawFees(admin, 1);
    }

    function test_FEE_CLAIMER_ROLE_matches_keccak_of_name() public view {
        assertEq(settler.FEE_CLAIMER_ROLE(), keccak256("FEE_CLAIMER_ROLE"));
        assertEq(settler.FEE_CLAIMER_ROLE(), FEE_CLAIMER_ROLE);
    }

    function test_FEE_CLAIMER_ROLE_not_granted_to_admin_at_construct() public view {
        assertFalse(settler.hasRole(FEE_CLAIMER_ROLE, admin));
    }

    function test_unaccountedBalance_returns_balance_minus_accounted_buckets() public {
        usdc.mint(address(settler), 100e6);

        assertEq(settler.unaccountedBalance(), 100e6);

        vm.startPrank(admin);
        settler.grantRole(settler.FUNDS_RECEIVED_CALLER(), admin);
        settler.fundsReceived(block.chainid, 1, block.timestamp, 60e6, 10e6);
        vm.stopPrank();

        assertEq(settler.unaccountedBalance(), 30e6);
    }

    function test_accountOrphanFunds_credits_payment_and_fees() public {
        uint256 orphanAmount = 50e6;
        uint256 paymentAmount = 40e6;
        uint256 feeAmount = 10e6;
        uint256 fromChain = 11_155_111;
        uint256 bundleId_ = 7;
        bytes32 guid = keccak256("orphan-credit-test");
        uint256 sentAt = block.timestamp;

        usdc.mint(address(settler), orphanAmount);
        assertEq(settler.unaccountedBalance(), orphanAmount);

        vm.expectEmit();
        emit IRootSettler.OrphanFundsAccounted(guid, fromChain, bundleId_, paymentAmount, feeAmount);

        vm.prank(admin);
        settler.accountOrphanFunds(guid, fromChain, bundleId_, sentAt, paymentAmount, feeAmount, orphanAmount);

        assertEq(settler.totalAvailablePayment(), paymentAmount);
        assertEq(settler.totalAvailableFees(), feeAmount);
        assertEq(settler.unaccountedBalance(), 0);
        assertTrue(settler.accountedTransfers(guid));
    }

    function test_accountOrphanFunds_reverts_if_not_admin() public {
        bytes32 guid = keccak256("orphan-not-admin");
        usdc.mint(address(settler), 10e6);

        vm.prank(proposer);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, proposer, DEFAULT_ADMIN_ROLE
            )
        );
        settler.accountOrphanFunds(guid, 1, 1, block.timestamp, 10e6, 0, 10e6);
    }

    function test_accountOrphanFunds_reverts_if_zero_actualReceived() public {
        bytes32 guid = keccak256("orphan-zero-received");
        usdc.mint(address(settler), 10e6);

        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.accountOrphanFunds(guid, 1, 1, block.timestamp, 0, 0, 0);
    }

    function test_accountOrphanFunds_reverts_if_exceeds_unaccounted() public {
        bytes32 guid = keccak256("orphan-exceeds-unaccounted");
        usdc.mint(address(settler), 10e6);

        vm.prank(admin);
        vm.expectRevert(abi.encodeWithSelector(IRootSettler.RootSettler__NotEnoughUnaccountedBalance.selector, 10e6));
        settler.accountOrphanFunds(guid, 1, 1, block.timestamp, 8e6, 3e6, 11e6);
    }

    function test_accountOrphanFunds_works_when_paused() public {
        bytes32 guid = keccak256("orphan-when-paused");
        usdc.mint(address(settler), 25e6);

        vm.prank(admin);
        settler.pause();

        vm.prank(admin);
        settler.accountOrphanFunds(guid, 945, 3, block.timestamp, 20e6, 5e6, 25e6);

        assertEq(settler.totalAvailablePayment(), 20e6);
        assertEq(settler.totalAvailableFees(), 5e6);
        assertEq(settler.unaccountedBalance(), 0);
    }

    function test_accountOrphanFunds_then_lzCompose_retry_same_guid_no_double_credit() public {
        bytes32 guid = keccak256("orphan-then-lzcompose");
        uint256 fromChain = 5;
        uint256 bundleId_ = 1;
        uint256 sentAt = 1_700_000_000;
        uint256 paymentAmount = 200e6;
        uint256 feeAmount = 20e6;
        uint256 actualReceived = paymentAmount + feeAmount;

        usdc.mint(address(settler), actualReceived);

        vm.prank(admin);
        settler.accountOrphanFunds(guid, fromChain, bundleId_, sentAt, paymentAmount, feeAmount, actualReceived);

        assertEq(settler.totalAvailablePayment(), paymentAmount);
        assertEq(settler.totalAvailableFees(), feeAmount);

        bytes memory message = _encodeLzComposeMessage(
            chainSettler, fromChain, bundleId_, sentAt, paymentAmount, feeAmount, actualReceived
        );

        vm.prank(lzEndpoint);
        settler.lzCompose(trustedComposeOApp, guid, message, address(0), "");

        assertEq(settler.totalAvailablePayment(), paymentAmount);
        assertEq(settler.totalAvailableFees(), feeAmount);
        assertTrue(settler.accountedTransfers(guid));
    }

    function test_lzCompose_then_accountOrphanFunds_same_guid_reverts() public {
        bytes32 guid = keccak256("lzcompose-then-orphan");
        uint256 fromChain = 5;
        uint256 bundleId_ = 1;
        uint256 sentAt = 1_700_000_000;
        uint256 paymentAmount = 200e6;
        uint256 feeAmount = 20e6;
        uint256 actualReceived = paymentAmount + feeAmount;

        bytes memory message = _encodeLzComposeMessage(
            chainSettler, fromChain, bundleId_, sentAt, paymentAmount, feeAmount, actualReceived
        );
        usdc.mint(address(settler), actualReceived);

        vm.prank(lzEndpoint);
        settler.lzCompose(trustedComposeOApp, guid, message, address(0), "");

        assertEq(settler.totalAvailablePayment(), paymentAmount);
        assertEq(settler.totalAvailableFees(), feeAmount);

        // Mint extra so accountOrphanFunds passes the unaccounted-balance gate and
        // reverts on the duplicate transfer key inside _accountIncomingFunds.
        usdc.mint(address(settler), actualReceived);

        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__AlreadyAccounted.selector);
        settler.accountOrphanFunds(guid, fromChain, bundleId_, sentAt, paymentAmount, feeAmount, actualReceived);
    }

    function test_fundsReceived_then_accountOrphanFunds_same_transferKey_reverts() public {
        vm.startPrank(admin);
        settler.grantRole(settler.FUNDS_RECEIVED_CALLER(), admin);
        vm.stopPrank();

        uint256 fromChain = 5;
        uint256 bundleId_ = 1;
        uint256 sentAt = 1_700_000_000;
        uint256 paymentAmount = 200e6;
        uint256 feeAmount = 20e6;
        uint256 actualReceived = paymentAmount + feeAmount;

        usdc.mint(address(settler), actualReceived);

        bytes32 transferKey = keccak256(abi.encode(admin, fromChain, bundleId_, sentAt, paymentAmount, feeAmount));

        vm.prank(admin);
        settler.fundsReceived(fromChain, bundleId_, sentAt, paymentAmount, feeAmount);

        assertEq(settler.totalAvailablePayment(), paymentAmount);
        assertEq(settler.totalAvailableFees(), feeAmount);

        // Mint extra so accountOrphanFunds passes the unaccounted-balance gate and
        // reverts on the duplicate transfer key inside _accountIncomingFunds.
        usdc.mint(address(settler), actualReceived);

        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__AlreadyAccounted.selector);
        settler.accountOrphanFunds(transferKey, fromChain, bundleId_, sentAt, paymentAmount, feeAmount, actualReceived);
    }

    function testRevertSetBondNotAdmin() public {
        vm.prank(proposer);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, proposer, DEFAULT_ADMIN_ROLE
            )
        );
        settler.setBond(2000e6);
    }

    function testRevertSetBondTooLow() public {
        uint256 minBondAmount = settler.MIN_BOND_AMOUNT();
        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.setBond(minBondAmount - 1);
    }

    function testRevertSetBondTooHigh() public {
        uint256 maxBondAmount = settler.MAX_BOND_AMOUNT();
        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.setBond(maxBondAmount + 1);
    }

    /* =================================================================================
                                    PROPOSAL TESTS
       ================================================================================= */

    function testProposeRootBundle() public {
        _createProposal();
        uint256 bundleId = settler.bundleId();
        (bytes32 repaymentRoot,, address prop, uint32 challengePeriodEndTimestamp,) =
            settler.rootBundleProposals(bundleId);

        assertEq(prop, proposer);
        assertEq(repaymentRoot, REWARDS_ROOT);
        assertEq(challengePeriodEndTimestamp, block.timestamp + 7200);
        assertEq(settler.bundleId(), 1);
        assertEq(usdc.balanceOf(address(settler)), 1000e6); // Bond taken
    }

    function testCantProposeTwoRootBundlesIfChallengeTimeNotExpired() public {
        _createProposal();

        uint256[] memory initBlocks = new uint256[](supportedChains.length);
        uint256[] memory endBlocks = new uint256[](supportedChains.length);
        vm.startPrank(proposer);
        vm.expectRevert(IRootSettler.RootSettler__ChallengePeriodNotEnded.selector);
        settler.proposeRootBundle(initBlocks, endBlocks, REWARDS_ROOT, bytes32(0));

        vm.warp(block.timestamp + 7201); // Past liveness
        settler.proposeRootBundle(initBlocks, endBlocks, REWARDS_ROOT, bytes32(0));
    }

    function testCantProposeWithBlocksDifferentLengthOrInvalidRoot() public {
        vm.prank(admin);
        settler.grantRole(PROPOSER_ROLE, proposer);

        vm.startPrank(proposer);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.proposeRootBundle(
            new uint256[](supportedChains.length - 1), new uint256[](supportedChains.length), REWARDS_ROOT, bytes32(0)
        );

        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.proposeRootBundle(
            new uint256[](supportedChains.length), new uint256[](supportedChains.length - 1), REWARDS_ROOT, bytes32(0)
        );

        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.proposeRootBundle(
            new uint256[](supportedChains.length - 1),
            new uint256[](supportedChains.length - 1),
            REWARDS_ROOT,
            bytes32(0)
        );

        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.proposeRootBundle(
            new uint256[](supportedChains.length), new uint256[](supportedChains.length), bytes32(0), bytes32(0)
        );

        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.proposeRootBundle(
            new uint256[](supportedChains.length - 1), new uint256[](supportedChains.length), bytes32(0), bytes32(0)
        );

        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.proposeRootBundle(
            new uint256[](supportedChains.length), new uint256[](supportedChains.length - 1), bytes32(0), bytes32(0)
        );

        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.proposeRootBundle(
            new uint256[](supportedChains.length - 1), new uint256[](supportedChains.length - 1), bytes32(0), bytes32(0)
        );
    }

    /* =================================================================================
                                    DISPUTE TESTS
       ================================================================================= */

    function testCreateDispute() public {
        // Setup proposal
        _createProposal();

        _createDispute();

        // Check bond accumulation (Proposer bond + Disputer bond)
        assertEq(usdc.balanceOf(address(settler)), 2000e6);
    }

    function testRevertDisputeTimeEnded() public {
        _createProposal();
        vm.warp(block.timestamp + 7201); // Past liveness

        IRootSettler.RootBundle memory bundle;

        vm.prank(disputer);
        vm.expectRevert(IRootSettler.RootSettler__ChallengePeriodEnded.selector);
        settler.createDisputeRootBundle(bundle);
    }

    function testResolveDisputeDisputeIsCorrect() public {
        _createProposal();

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });
        assertEq(usdc.balanceOf(disputer), 10_000e6);

        assertEq(usdc.balanceOf(address(settler)), 1000e6); // From proposer

        vm.prank(disputer);
        settler.createDisputeRootBundle(correctBundle);

        assertEq(usdc.balanceOf(address(settler)), 2000e6);

        // Resolve
        vm.prank(admin);
        settler.resolveDispute(correctBundle);

        // Disputer doesn't get anything but once a new root bundle is proposed he will get back all his money back
        assertEq(usdc.balanceOf(disputer), 9000e6); // Started with 10k, paid 1k

        uint256 bundleId = settler.bundleId();

        // Proposal should be updated
        (bytes32 repaymentRoot1,,,,) = settler.rootBundleProposals(bundleId);
        assertEq(repaymentRoot1, bytes32(uint256(999)));
    }

    function testResolveDisputeDisputeIsCorrectDisputerMoneyBackOnNewBundle() public {
        _createProposal();

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });
        assertEq(usdc.balanceOf(disputer), 10_000e6);

        assertEq(usdc.balanceOf(address(settler)), 1000e6); // From proposer

        vm.prank(disputer);
        settler.createDisputeRootBundle(correctBundle);

        assertEq(usdc.balanceOf(address(settler)), 2000e6);

        // Resolve
        vm.prank(admin);
        settler.resolveDispute(correctBundle);

        // Disputer doesn't get anything but once a new root bundle is proposed he will get back all his money back
        assertEq(usdc.balanceOf(disputer), 9000e6); // Started with 10k, paid 1k

        uint256 bundleId = settler.bundleId();

        // Proposal should be updated
        (bytes32 repaymentRoot2,,,,) = settler.rootBundleProposals(bundleId);
        assertEq(repaymentRoot2, bytes32(uint256(999)));

        vm.warp(block.timestamp + 7201);
        _createProposal();

        assertEq(usdc.balanceOf(disputer), 11_000e6); // Started with 10k, paid 1k and won dispute so gets back 2k
    }

    function testCreateDisputeRevertWithEmptyRoot() public {
        _createProposal();

        IRootSettler.RootBundle memory wrongBundle; // Empty

        vm.prank(disputer);
        vm.expectRevert(IRootSettler.RootSettler__InvalidRootBundle.selector);
        settler.createDisputeRootBundle(wrongBundle);
    }

    /// @dev Same repaymentRoot as the active bundle makes resolveDispute treat the dispute as lost (matchesOriginal
    /// before matchesDispute), burning the disputer bond into currentBondAmount for the original proposer.
    function testRevertCreateDisputeDuplicateRepaymentRoot() public {
        _createProposal();

        uint256 disputerBalBefore = usdc.balanceOf(disputer);
        assertEq(usdc.balanceOf(address(settler)), bondAmount);

        IRootSettler.RootBundle memory duplicateBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: REWARDS_ROOT,
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(disputer);
        vm.expectRevert(IRootSettler.RootSettler__DuplicateDisputeRoot.selector);
        settler.createDisputeRootBundle(duplicateBundle);

        assertEq(usdc.balanceOf(disputer), disputerBalBefore);
        assertEq(usdc.balanceOf(address(settler)), bondAmount);
        (,,,, IRootSettler.Dispute status) = settler.rootBundleProposals(settler.bundleId());
        assertEq(uint256(status), uint256(IRootSettler.Dispute.NOT_DISPUTED));
    }

    function testRevertCreateDisputeDuplicateRepaymentRootEvenIfSlowRelayDiffers() public {
        _createProposal();

        IRootSettler.RootBundle memory duplicateBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: REWARDS_ROOT,
            slowRelayRoot: bytes32(uint256(1)),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(disputer);
        vm.expectRevert(IRootSettler.RootSettler__DuplicateDisputeRoot.selector);
        settler.createDisputeRootBundle(duplicateBundle);
    }

    function testResolveDisputeDisputeIsIncorrect() public {
        _createProposal();

        IRootSettler.RootBundle memory wrongBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0, // irrelevant for input
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(disputer);
        settler.createDisputeRootBundle(wrongBundle);

        // Pass a bundle matching the original proposal roots to indicate original wins
        IRootSettler.RootBundle memory originalBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: REWARDS_ROOT,
            slowRelayRoot: bytes32(0),
            proposer: address(0),
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(originalBundle);

        // Proposer don't get bond back yet, but will when a new root bundle is proposed
        assertEq(usdc.balanceOf(proposer), 9000e6);

        // Contract balance 1000
        assertEq(usdc.balanceOf(address(settler)), 2000e6);
    }

    function testResolveDisputeDisputeIsIncorrectProposerMoneyBackOnNewBundle() public {
        _createProposal();

        IRootSettler.RootBundle memory wrongBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0, // irrelevant for input
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(disputer);
        settler.createDisputeRootBundle(wrongBundle);

        // Pass a bundle matching the original proposal roots to indicate original wins
        IRootSettler.RootBundle memory originalBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: REWARDS_ROOT,
            slowRelayRoot: bytes32(0),
            proposer: address(0),
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(originalBundle);

        // Proposer don't get bond back yet, but will when a new root bundle is proposed
        assertEq(usdc.balanceOf(proposer), 9000e6);

        // Contract balance 2000
        assertEq(usdc.balanceOf(address(settler)), 2000e6);

        vm.warp(block.timestamp + 7201);
        _createProposal();

        assertEq(usdc.balanceOf(proposer), 10_000e6); // Started with 10k, paid 1k and won dispute so gets back 2k, but 1k is used for the new bond
        assertEq(usdc.balanceOf(disputer), 9000e6); // Started with 10k, paid 1k and lost dispute so gets back 1k
    }

    function testRevertCreateDisputeWithAlreadyDisputedBundle() public {
        _createProposal();
        _createDispute();

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0, // irrelevant for input
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(disputer);
        vm.expectRevert(IRootSettler.RootSettler__AlreadyDisputed.selector);
        settler.createDisputeRootBundle(correctBundle);
    }

    function testRevertResolveDisputeWithAlreadyDisputedBundle() public {
        _createProposal();
        _createDispute();

        // Pass a bundle matching the dispute roots
        IRootSettler.RootBundle memory disputeBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: address(0),
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.startPrank(admin);
        settler.resolveDispute(disputeBundle);

        vm.expectRevert(IRootSettler.RootSettler__NotInDispute.selector);
        settler.resolveDispute(disputeBundle);
    }

    /* =================================================================================
                                    EXECUTION (CLAIM) TESTS
       ================================================================================= */

    function testClaimSuccess() public {
        _createProposalWithClaims(CLAIM_AMOUNT1 + CLAIM_AMOUNT2);

        // 1. Advance time
        vm.warp(block.timestamp + 7201);

        // 3. Claim for Claimer 1
        vm.prank(solver1);
        settler.claim(solver1AmountToClaim, settler.bundleId(), solver1, SOLVER1_PROOF);

        assertEq(usdc.balanceOf(solver1), solver1AmountToClaim);
        assertTrue(settler.claims(1, solver1));
    }

    function testClaimButProposerNotRefunded() public {
        _createProposalWithClaims(CLAIM_AMOUNT1 + CLAIM_AMOUNT2);
        vm.warp(block.timestamp + 7201);

        uint256 bundleId = settler.bundleId();

        // Claim 1
        settler.claim(solver1AmountToClaim, bundleId, solver1, SOLVER1_PROOF);
        // Balance: 1000(bond) + 30(fund) - 10(out) = 1020. No refund yet.
        assertEq(usdc.balanceOf(proposer), 9000e6); // Still minus bond

        // Claim 2
        settler.claim(solver2AmountToClaim, bundleId, solver2, SOLVER2_PROOF);
        // Balance: 1020 - 20(out) = 1000.

        assertEq(usdc.balanceOf(proposer), 9000e6);
        assertEq(usdc.balanceOf(address(settler)), 1000e6);
    }

    function testClaimButProposerRefundedOnNewRootBundle() public {
        _createProposalWithClaims(CLAIM_AMOUNT1 + CLAIM_AMOUNT2);
        vm.warp(block.timestamp + 7201);

        uint256 bundleId = settler.bundleId();

        // Claim 1
        settler.claim(solver1AmountToClaim, bundleId, solver1, SOLVER1_PROOF);
        // Balance: 1000(bond) + 30(fund) - 10(out) = 1020. No refund yet.
        assertEq(usdc.balanceOf(proposer), 9000e6); // Still minus bond

        // Claim 2
        settler.claim(solver2AmountToClaim, bundleId, solver2, SOLVER2_PROOF);
        // Balance: 1020 - 20(out) = 1000.

        assertEq(usdc.balanceOf(proposer), 9000e6);
        assertEq(usdc.balanceOf(address(settler)), 1000e6);

        // Create new proposal
        _createProposal();
        vm.warp(block.timestamp + 7201);

        // Since proposer is same user these amounts won't change
        assertEq(usdc.balanceOf(proposer), 9000e6);
        assertEq(usdc.balanceOf(address(settler)), 1000e6);
    }

    function testClaimRevertsForUninitializedBundle() public {
        uint256 uninitializedBundleId = settler.bundleId() + 99;

        (bytes32 repaymentRoot3,,,,) = settler.rootBundleProposals(uninitializedBundleId);
        assertEq(repaymentRoot3, bytes32(0));

        bytes32[] memory emptyProof = new bytes32[](0);
        bytes32[] memory fakeProof = new bytes32[](1);
        fakeProof[0] = bytes32(uint256(1));

        vm.expectRevert(IRootSettler.RootSettler__InvalidMerkleProof.selector);
        settler.claim(100e6, uninitializedBundleId, solver1, emptyProof);

        vm.expectRevert(IRootSettler.RootSettler__InvalidMerkleProof.selector);
        settler.claim(100e6, uninitializedBundleId, solver1, fakeProof);
    }

    function testRevertExecuteTimeNotPassed() public {
        _createProposal();
        uint256 bundleId = settler.bundleId();
        vm.expectRevert(IRootSettler.RootSettler__ChallengePeriodNotEnded.selector);
        settler.claim(100e6, bundleId, solver1, SOLVER1_PROOF);
    }

    function testRevertExecuteInvalidProof() public {
        _createProposal();
        vm.warp(block.timestamp + 7201);

        uint256 bundleId = settler.bundleId();
        vm.expectRevert(IRootSettler.RootSettler__InvalidMerkleProof.selector);
        // Wrong amount for solver1
        settler.claim(999e6, bundleId, solver1, SOLVER1_PROOF);
    }

    function testRevertExecuteDoubleClaim() public {
        _createProposalWithClaims(CLAIM_AMOUNT1 + CLAIM_AMOUNT2);
        vm.warp(block.timestamp + 7201);
        uint256 bundleId = settler.bundleId();
        settler.claim(solver1AmountToClaim, bundleId, solver1, SOLVER1_PROOF);

        vm.expectRevert(IRootSettler.RootSettler__AlreadyClaimed.selector);
        settler.claim(solver1AmountToClaim, bundleId, solver1, SOLVER1_PROOF);
    }

    function testClaimRevertsWhenTotalAvailablePaymentIsInsufficient() public {
        _createProposalWithClaims(CLAIM_AMOUNT1);
        vm.warp(block.timestamp + 7201);

        uint256 bundleId = settler.bundleId();
        vm.expectRevert(IRootSettler.RootSettler__InsufficientBundleFunds.selector);
        settler.claim(CLAIM_AMOUNT2, bundleId, solver2, SOLVER2_PROOF);
    }

    function testClaimIntermediateClaimNoRefund() public {
        _createProposalWithClaims(CLAIM_AMOUNT1 + CLAIM_AMOUNT2);

        vm.warp(block.timestamp + 7201);

        uint256 bundleId = settler.bundleId();

        // Execute FIRST claim only
        vm.prank(solver1);
        settler.claim(CLAIM_AMOUNT1, bundleId, solver1, SOLVER1_PROOF);

        // We verify the bond is NOT refunded yet
        // 9000 means they still haven't received the 1000 bond back
        assertEq(usdc.balanceOf(proposer), 9000e6);
        // Contract still holds the bond (1000) + the remaining claim amount (amount2)
        assertEq(usdc.balanceOf(address(settler)), 1000e6 + CLAIM_AMOUNT2);
    }

    // Test for keccak256 to check that the assembly implementation equals the solidity standard.
    // Fuzz test
    function testAssemblyMatchesStandard(
        address recipient,
        uint256 amount
    ) public pure {
        bytes32 standardHash = _getStandardLeaf(recipient, amount);
        bytes32 assemblyHash = _getAssemblyLeaf(recipient, amount);

        assertEq(standardHash, assemblyHash);
    }

    function testSpecificValues() public pure {
        address recipient = 0x1234567890123456789012345678901234567890;
        uint256 amount = 1 ether;

        bytes32 standardHash = _getStandardLeaf(recipient, amount);
        bytes32 assemblyHash = _getAssemblyLeaf(recipient, amount);

        assertEq(standardHash, assemblyHash);
    }

    function testRevertClaimWhenBundleInDispute() public {
        _createProposal();
        _createDispute();

        // Warp past liveness so the timestamp check passes, but dispute was never resolved
        vm.warp(block.timestamp + 7201);

        uint256 bundleId = settler.bundleId();
        vm.expectRevert(IRootSettler.RootSettler__BundleInDispute.selector);
        settler.claim(solver1AmountToClaim, bundleId, solver1, SOLVER1_PROOF);
    }

    function testResolveDisputeBothWrong() public {
        // Use a different root for the proposal so correctBundle matches neither
        _createProposalWithRoot(bytes32(uint256(888)), 0);
        _createDispute();

        uint256 currentBundleId = settler.bundleId();
        assertEq(usdc.balanceOf(address(settler)), 2000e6);

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            repaymentRoot: REWARDS_ROOT,
            slowRelayRoot: bytes32(0),
            proposer: admin,
            challengePeriodEndTimestamp: 0,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(correctBundle);

        // Both bonds slashed into treasury, not currentBondAmount
        assertEq(settler.treasuryAmount(), 2000e6);
        assertEq(settler.currentBondAmount(), 0);

        // bundleId unchanged — current slot overwritten with the correct bundle
        assertEq(settler.bundleId(), currentBundleId);

        // Bundle replaced with correct roots and BOTH_WRONG status, immediately claimable
        (bytes32 root,,,, IRootSettler.Dispute status) = settler.rootBundleProposals(currentBundleId);
        assertEq(root, REWARDS_ROOT);
        assertEq(uint256(status), uint256(IRootSettler.Dispute.BOTH_WRONG));

        // Solvers can claim immediately (challengePeriodEndTimestamp = 0) after liquidity is accounted.
        usdc.mint(address(settler), 30e6);
        vm.startPrank(admin);
        settler.grantRole(settler.FUNDS_RECEIVED_CALLER(), admin);
        settler.fundsReceived(block.chainid, currentBundleId, block.timestamp, 30e6, 0);
        vm.stopPrank();
        settler.claim(solver1AmountToClaim, currentBundleId, solver1, SOLVER1_PROOF);
        assertEq(usdc.balanceOf(solver1), solver1AmountToClaim);
    }

    function testResolveDisputeRevertsWithEmptyCorrectBundle() public {
        _createProposal();
        _createDispute();

        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidRootBundle.selector);
        settler.resolveDispute(_emptyBundle());
    }

    function testWithdraw() public {
        // Use a different root for the proposal so correctBundle matches neither (BOTH_WRONG)
        _createProposalWithRoot(bytes32(uint256(888)), 0);
        _createDispute();

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            repaymentRoot: REWARDS_ROOT,
            slowRelayRoot: bytes32(0),
            proposer: admin,
            challengePeriodEndTimestamp: 0,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(admin);
        settler.resolveDispute(correctBundle);

        assertEq(settler.treasuryAmount(), 2000e6);

        address treasury = makeAddr("treasury");
        vm.prank(admin);
        vm.expectEmit(true, true, true, true);
        emit IRootSettler.Withdrawn(treasury, 2000e6);
        settler.withdraw(treasury);

        assertEq(settler.treasuryAmount(), 0);
        assertEq(usdc.balanceOf(treasury), 2000e6);
    }

    function test_withdrawFunds_by_current_proposer_after_challenge_period() public {
        _createProposal();

        uint256 bundleId_ = settler.bundleId();
        (,, address prop, uint32 endTimestamp,) = settler.rootBundleProposals(bundleId_);
        assertEq(prop, proposer);

        // Move past challenge period
        vm.warp(uint256(endTimestamp) + 1);

        uint256 bondBefore = settler.currentBondAmount();
        uint256 proposerBefore = usdc.balanceOf(proposer);

        vm.prank(proposer);
        settler.withdrawFunds(proposer);

        assertEq(usdc.balanceOf(proposer), proposerBefore + bondBefore);
        assertEq(settler.currentBondAmount(), 0);
    }

    function test_withdrawFunds_by_admin_to_alt_recipient() public {
        _createProposal();

        uint256 bundleId_ = settler.bundleId();
        (,, address prop, uint32 endTimestamp,) = settler.rootBundleProposals(bundleId_);
        assertEq(prop, proposer);

        address altRecipient = makeAddr("altBondRecipient");

        // Simulate USDC blacklisting of the proposer so admin override is allowed.
        usdc.setBlacklisted(proposer, true);

        vm.warp(uint256(endTimestamp) + 1);

        uint256 bondBefore = settler.currentBondAmount();
        uint256 altBefore = usdc.balanceOf(altRecipient);

        vm.prank(admin);
        settler.withdrawFunds(altRecipient);

        assertEq(usdc.balanceOf(altRecipient), altBefore + bondBefore);
        assertEq(settler.currentBondAmount(), 0);
    }

    function test_withdrawFunds_reverts_for_admin_if_proposer_not_blacklisted() public {
        _createProposal();

        uint256 bundleId_ = settler.bundleId();
        (,, address prop, uint32 endTimestamp,) = settler.rootBundleProposals(bundleId_);
        assertEq(prop, proposer);

        address altRecipient = makeAddr("altBondRecipient");

        vm.warp(uint256(endTimestamp) + 1);

        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.withdrawFunds(altRecipient);
    }

    function test_withdrawFunds_reverts_if_caller_not_proposer_or_admin() public {
        _createProposal();

        uint256 bundleId_ = settler.bundleId();
        (,, address prop, uint32 endTimestamp,) = settler.rootBundleProposals(bundleId_);
        assertEq(prop, proposer);

        vm.warp(uint256(endTimestamp) + 1);

        address stranger = makeAddr("stranger");
        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, DEFAULT_ADMIN_ROLE
            )
        );
        settler.withdrawFunds(stranger);
    }

    function test_withdrawFunds_reverts_if_challenge_period_not_passed() public {
        _createProposal();

        uint256 bundleId_ = settler.bundleId();
        (,, address prop,,) = settler.rootBundleProposals(bundleId_);
        assertEq(prop, proposer);

        // Do not warp; still inside challenge period.
        vm.prank(proposer);
        vm.expectRevert(IRootSettler.RootSettler__ChallengePeriodNotEnded.selector);
        settler.withdrawFunds(proposer);
    }

    function test_withdrawFunds_reverts_if_bundle_in_dispute() public {
        _createProposal();
        _createDispute();

        uint256 bundleId_ = settler.bundleId();
        (,,, uint32 endTimestamp, IRootSettler.Dispute status) = settler.rootBundleProposals(bundleId_);
        assertEq(uint8(status), uint8(IRootSettler.Dispute.IN_DISPUTE));

        vm.warp(uint256(endTimestamp) + 1);
        vm.prank(proposer);
        vm.expectRevert(IRootSettler.RootSettler__BundleInDispute.selector);
        settler.withdrawFunds(proposer);
    }

    function test_withdrawFunds_reverts_if_recipient_is_zero() public {
        vm.prank(proposer);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.withdrawFunds(address(0));
    }

    function test_withdrawFunds_reverts_if_current_bundle_has_no_proposer() public {
        assertEq(settler.bundleId(), 0);
        vm.prank(proposer);
        vm.expectRevert(IRootSettler.RootSettler__InvalidRootBundle.selector);
        settler.withdrawFunds(proposer);
    }

    function test_withdrawFunds_reverts_if_bond_already_withdrawn() public {
        _createProposal();

        uint256 bundleId_ = settler.bundleId();
        (,, address prop, uint32 endTimestamp,) = settler.rootBundleProposals(bundleId_);
        assertEq(prop, proposer);

        vm.warp(uint256(endTimestamp) + 1);

        vm.startPrank(proposer);
        settler.withdrawFunds(proposer);
        vm.expectRevert(IRootSettler.RootSettler__NothingToWithdraw.selector);
        settler.withdrawFunds(proposer);
        vm.stopPrank();
    }

    function testWithdrawRevertsWhenNothingToWithdraw() public {
        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__NothingToWithdraw.selector);
        settler.withdraw(admin);
    }

    function testWithdrawRevertsForNonAdmin() public {
        vm.prank(disputer);
        vm.expectRevert();
        settler.withdraw(disputer);
    }

    function testRevertProposeWhenBundleInDispute() public {
        _createProposal();
        _createDispute();

        // Warp past liveness so the timestamp check passes, but dispute is unresolved
        vm.warp(block.timestamp + 7201);

        uint256[] memory initBlocks = new uint256[](supportedChains.length);
        uint256[] memory endBlocks = new uint256[](supportedChains.length);

        vm.prank(proposer);
        vm.expectRevert(IRootSettler.RootSettler__BundleInDispute.selector);
        settler.proposeRootBundle(initBlocks, endBlocks, REWARDS_ROOT, bytes32(0));
    }

    /* =================================================================================
                                SET SUPPORTED CHAINS TESTS
       ================================================================================= */

    function testSetSupportedChains() public {
        uint256[] memory newChains = new uint256[](3);
        newChains[0] = 1;
        newChains[1] = 8453;
        newChains[2] = 42_161;

        vm.prank(admin);
        vm.expectEmit(true, true, true, true);
        emit IRootSettler.SupportedChainsSet(newChains);
        settler.setSupportedChains(newChains);

        uint256[] memory stored = settler.getSupportedChains();
        assertEq(stored.length, 3);
        assertEq(stored[0], 1);
        assertEq(stored[1], 8453);
        assertEq(stored[2], 42_161);

        // supportedChains cache in the test must be updated for proposal tests
        supportedChains = stored;
    }

    function testRevertSetSupportedChainsNotAdmin() public {
        uint256[] memory newChains = new uint256[](1);
        newChains[0] = 1;

        vm.prank(disputer);
        vm.expectRevert();
        settler.setSupportedChains(newChains);
    }

    function testRevertSetSupportedChainsEmpty() public {
        uint256[] memory empty = new uint256[](0);

        vm.prank(admin);
        vm.expectRevert(IRootSettler.RootSettler__InvalidValue.selector);
        settler.setSupportedChains(empty);
    }

    /* =================================================================================
                                    PAUSABLE TESTS
       ================================================================================= */

    function testPauseOnlyAdmin() public {
        vm.prank(admin);
        settler.pause();
        assertTrue(settler.paused());
    }

    function testUnpauseOnlyAdmin() public {
        vm.prank(admin);
        settler.pause();

        vm.prank(admin);
        settler.unpause();
        assertFalse(settler.paused());
    }

    function testPauseRevertsForNonAdmin() public {
        vm.prank(disputer);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, disputer, PAUSER_ROLE)
        );
        settler.pause();
    }

    function testUnpauseRevertsForNonAdmin() public {
        vm.prank(admin);
        settler.pause();

        vm.prank(disputer);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, disputer, DEFAULT_ADMIN_ROLE
            )
        );
        settler.unpause();
    }

    function testProposeRootBundleRevertsWhenPaused() public {
        vm.prank(admin);
        settler.pause();

        vm.prank(admin);
        settler.grantRole(PROPOSER_ROLE, proposer);

        uint256[] memory initBlocks = new uint256[](supportedChains.length);
        uint256[] memory endBlocks = new uint256[](supportedChains.length);

        vm.prank(proposer);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        settler.proposeRootBundle(initBlocks, endBlocks, REWARDS_ROOT, bytes32(0));
    }

    function testClaimRevertsWhenPaused() public {
        _createProposalWithClaims(CLAIM_AMOUNT1 + CLAIM_AMOUNT2);
        vm.warp(block.timestamp + 7201);
        uint256 currentBundleId = settler.bundleId();

        vm.prank(admin);
        settler.pause();

        vm.prank(solver1);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        settler.claim(solver1AmountToClaim, currentBundleId, solver1, SOLVER1_PROOF);
    }

    function testCreateDisputeRevertsWhenPaused() public {
        _createProposal();

        vm.prank(admin);
        settler.pause();

        IRootSettler.RootBundle memory bundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(disputer);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        settler.createDisputeRootBundle(bundle);
    }

    function testLzCompose_succeedsWhenPaused_claimStillBlocked() public {
        _createProposalWithClaims(CLAIM_AMOUNT1);
        vm.warp(block.timestamp + 7201);
        uint256 currentBundleId = settler.bundleId();

        uint256 paymentAmount = 100e6;
        bytes memory message =
            _encodeLzComposeMessage(chainSettler, 5, 1, block.timestamp, paymentAmount, 0, paymentAmount);
        usdc.mint(address(settler), paymentAmount);

        vm.prank(admin);
        settler.pause();

        uint256 paymentBefore = settler.totalAvailablePayment();
        vm.prank(lzEndpoint);
        settler.lzCompose(trustedComposeOApp, bytes32(0), message, address(0), "");

        assertEq(settler.totalAvailablePayment(), paymentBefore + paymentAmount);

        vm.prank(solver1);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        settler.claim(solver1AmountToClaim, currentBundleId, solver1, SOLVER1_PROOF);
    }

    /* =================================================================================
                                    PAUSER_ROLE TESTS
       ================================================================================= */

    function test_PAUSER_ROLE_matches_keccak_of_name() public view {
        assertEq(settler.PAUSER_ROLE(), keccak256("PAUSER_ROLE"));
        assertEq(settler.PAUSER_ROLE(), PAUSER_ROLE);
    }

    function test_constructor_grants_pauser_role_to_default_admin() public view {
        assertTrue(settler.hasRole(PAUSER_ROLE, admin));
        assertTrue(settler.hasRole(DEFAULT_ADMIN_ROLE, admin));
    }

    function test_pauser_without_admin_can_pause() public {
        assertFalse(settler.hasRole(DEFAULT_ADMIN_ROLE, pauser));

        vm.prank(pauser);
        settler.pause();
        assertTrue(settler.paused());
    }

    function test_pauser_cannot_unpause() public {
        vm.prank(pauser);
        settler.pause();

        vm.prank(pauser);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, pauser, DEFAULT_ADMIN_ROLE)
        );
        settler.unpause();

        assertTrue(settler.paused());
    }

    function test_admin_can_unpause_after_pauser_paused() public {
        vm.prank(pauser);
        settler.pause();

        vm.prank(admin);
        settler.unpause();
        assertFalse(settler.paused());
    }

    function test_admin_can_pause_with_role_from_construction() public {
        vm.prank(admin);
        settler.pause();
        assertTrue(settler.paused());
    }

    function test_pause_reverts_when_caller_lacks_pauser_role() public {
        address rando = makeAddr("rando");

        vm.prank(rando);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, rando, PAUSER_ROLE)
        );
        settler.pause();
    }

    function test_admin_can_grant_pauser_role_and_grantee_can_pause() public {
        address fresh = makeAddr("freshPauser");

        vm.prank(admin);
        settler.grantRole(PAUSER_ROLE, fresh);

        vm.prank(fresh);
        settler.pause();
        assertTrue(settler.paused());
    }

    /// @dev Compromised pauser key recovery: admin revokes and the old pauser is locked out.
    function test_admin_revoke_pauser_role_locks_out_compromised_pauser() public {
        vm.prank(admin);
        settler.revokeRole(PAUSER_ROLE, pauser);

        vm.prank(pauser);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, pauser, PAUSER_ROLE)
        );
        settler.pause();

        assertFalse(settler.paused());
    }

    function test_admin_can_unpause_after_renouncing_pauser_role() public {
        vm.prank(pauser);
        settler.pause();

        vm.prank(admin);
        settler.renounceRole(PAUSER_ROLE, admin);
        assertFalse(settler.hasRole(PAUSER_ROLE, admin));

        vm.prank(admin);
        settler.unpause();
        assertFalse(settler.paused());
    }

    /// @dev A pause triggered by a non-admin pauser blocks entrypoints exactly like an admin pause.
    function test_proposeRootBundle_reverts_when_paused_by_non_admin_pauser() public {
        vm.prank(admin);
        settler.grantRole(PROPOSER_ROLE, proposer);

        vm.prank(pauser);
        settler.pause();

        uint256[] memory initBlocks = new uint256[](supportedChains.length);
        uint256[] memory endBlocks = new uint256[](supportedChains.length);

        vm.prank(proposer);
        vm.expectRevert(Pausable.EnforcedPause.selector);
        settler.proposeRootBundle(initBlocks, endBlocks, REWARDS_ROOT, bytes32(0));

        vm.prank(admin);
        settler.unpause();

        vm.prank(proposer);
        settler.proposeRootBundle(initBlocks, endBlocks, REWARDS_ROOT, bytes32(0));
    }

    /* =================================================================================
                                    ROLE ACCESS CONTROL TESTS
       ================================================================================= */

    function test_proposeRootBundle_reverts_when_caller_lacks_proposer_role() public {
        address stranger = makeAddr("stranger");
        uint256[] memory initBlocks = new uint256[](supportedChains.length);
        uint256[] memory endBlocks = new uint256[](supportedChains.length);

        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, PROPOSER_ROLE)
        );
        settler.proposeRootBundle(initBlocks, endBlocks, REWARDS_ROOT, bytes32(0));
    }

    function test_resolveDispute_reverts_when_caller_lacks_dispute_resolver_role() public {
        _createProposal();
        _createDispute();

        address stranger = makeAddr("stranger");
        IRootSettler.RootBundle memory bundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(stranger);
        vm.expectRevert(
            abi.encodeWithSelector(
                IAccessControl.AccessControlUnauthorizedAccount.selector, stranger, DISPUTE_RESOLVER_ROLE
            )
        );
        settler.resolveDispute(bundle);
    }

    function test_resolveDispute_succeeds_when_caller_has_dispute_resolver_role() public {
        _createProposal();

        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(disputer);
        settler.createDisputeRootBundle(correctBundle);

        // Grant DISPUTE_RESOLVER_ROLE to a dedicated resolver (not admin)
        address resolver = makeAddr("resolver");
        vm.prank(admin);
        settler.grantRole(DISPUTE_RESOLVER_ROLE, resolver);

        vm.prank(resolver);
        settler.resolveDispute(correctBundle);

        // Verify dispute was resolved — new root should be the disputer's proposed root
        uint256 bundleId = settler.bundleId();
        (bytes32 repaymentRoot,,,,) = settler.rootBundleProposals(bundleId);
        assertEq(repaymentRoot, bytes32(uint256(999)));
    }

    function testFunctionsWorkAfterUnpause() public {
        vm.prank(admin);
        settler.pause();

        vm.prank(admin);
        settler.unpause();

        // proposeRootBundle should work after unpause
        _createProposal();
    }

    // --- Helpers ---

    function _createProposal() internal {
        _createProposalWithClaims(0);
    }

    function _createProposalWithClaims(
        uint256 totalClaimsAmount
    ) internal {
        _createProposalWithRoot(REWARDS_ROOT, totalClaimsAmount);
    }

    function _createProposalWithRoot(
        bytes32 repaymentRoot,
        uint256 totalClaimsAmount
    ) internal {
        uint256 bundleId = settler.bundleId();
        vm.prank(admin);
        settler.grantRole(PROPOSER_ROLE, proposer);

        uint256[] memory initBlocks = new uint256[](supportedChains.length);
        uint256[] memory endBlocks = new uint256[](supportedChains.length);
        bytes32 slowRelayRoot = bytes32(0);

        if (totalClaimsAmount > 0) {
            usdc.mint(address(settler), totalClaimsAmount);
            bytes32 fundsReceivedRole = settler.FUNDS_RECEIVED_CALLER();
            vm.prank(admin);
            settler.grantRole(fundsReceivedRole, admin);
            vm.prank(admin);
            settler.fundsReceived(block.chainid, bundleId, block.timestamp, totalClaimsAmount, 0);
        }

        vm.prank(proposer);
        settler.proposeRootBundle(initBlocks, endBlocks, repaymentRoot, slowRelayRoot);
    }

    function _createDispute() internal {
        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0, // irrelevant for input
            repaymentRoot: bytes32(uint256(999)),
            slowRelayRoot: bytes32(0),
            proposer: disputer,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });

        vm.prank(disputer);
        settler.createDisputeRootBundle(correctBundle);
    }

    function _emptyBundle() internal pure returns (IRootSettler.RootBundle memory) {
        return IRootSettler.RootBundle({
            repaymentRoot: bytes32(0),
            slowRelayRoot: bytes32(0),
            proposer: address(0),
            challengePeriodEndTimestamp: 0,
            disputeStatus: IRootSettler.Dispute.NOT_DISPUTED
        });
    }

    function _getStandardLeaf(
        address recipient,
        uint256 amount
    ) private pure returns (bytes32) {
        return keccak256(abi.encode(recipient, amount));
    }

    function _getAssemblyLeaf(
        address recipient,
        uint256 amount
    ) private pure returns (bytes32 leaf) {
        assembly {
            let ptr := mload(0x40)

            mstore(ptr, recipient)
            mstore(add(ptr, 0x20), amount)

            leaf := keccak256(ptr, 0x40)
        }
    }
}
