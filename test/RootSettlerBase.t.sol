// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";

import {MockUSDC} from "./mocks/MockUSDC.sol";
import {RootSettler} from "../src/contracts/RootSettler.sol";
import {IRootSettler} from "../src/interfaces/IRootSettler.sol";

abstract contract RootSettlerBase is Test {
    RootSettler public settler;
    MockUSDC public usdc;

    bytes32 constant USDC_ADDR = bytes32(uint256(uint160(0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913)));

    address public admin = makeAddr("admin");
    address public lzEndpoint = makeAddr("lzEndpoint");
    address public trustedComposeOApp = makeAddr("trustedComposeOApp");
    address public proposer = makeAddr("proposer");
    address public disputer = makeAddr("disputer");
    address public solver1 = makeAddr("solver1");
    address public solver2 = makeAddr("solver2");
    address public chainSettler = makeAddr("chainSettler");

    bytes32 public constant DEFAULT_ADMIN_ROLE = 0x00;

    bytes32 public REWARDS_ROOT;
    bytes32[] public SOLVER1_PROOF;
    bytes32[] public SOLVER2_PROOF;
    uint256 public CLAIM_AMOUNT1;
    uint256 public CLAIM_AMOUNT2;

    uint256[] public supportedChains;

    uint256 bondAmount = 1000e6;
    uint256 solver1AmountToClaim = 10e6;
    uint256 solver2AmountToClaim = 20e6;

    function setUp() public virtual {
        string memory root = vm.projectRoot();
        string memory path = string.concat(root, "/test/rewards_data.json");
        string memory json = vm.readFile(path);

        string memory key = string.concat("$.", "1");
        REWARDS_ROOT = vm.parseJsonBytes32(json, string.concat(key, ".root"));
        SOLVER1_PROOF = vm.parseJsonBytes32Array(json, string.concat(key, ".solver1_proof"));
        SOLVER2_PROOF = vm.parseJsonBytes32Array(json, string.concat(key, ".solver2_proof"));
        CLAIM_AMOUNT1 = vm.parseJsonUint(json, string.concat(key, ".solver1_amount"));
        CLAIM_AMOUNT2 = vm.parseJsonUint(json, string.concat(key, ".solver2_amount"));

        vm.startPrank(admin);
        settler = new RootSettler(address(uint160(uint256(USDC_ADDR))), admin, lzEndpoint, trustedComposeOApp);
        supportedChains = settler.getSupportedChains();
        vm.stopPrank();

        MockUSDC mockImplementation = new MockUSDC();
        vm.etch(address(settler.i_bondToken()), address(mockImplementation).code);
        usdc = MockUSDC(address(settler.i_bondToken()));

        usdc.mint(proposer, 10_000e6);
        usdc.mint(disputer, 10_000e6);

        vm.prank(proposer);
        usdc.approve(address(settler), type(uint256).max);

        vm.prank(disputer);
        usdc.approve(address(settler), type(uint256).max);

        vm.prank(admin);
        settler.setChainSettler(5, chainSettler);
    }

    // --- Helpers ---

    function _createProposal() internal {
        _createProposalWithRoot(REWARDS_ROOT, 0);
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
        bytes32 proposerRole = settler.PROPOSER_ROLE();
        vm.prank(admin);
        settler.grantRole(proposerRole, proposer);

        uint256[] memory initBlocks = new uint256[](supportedChains.length);
        uint256[] memory endBlocks = new uint256[](supportedChains.length);
        bytes32 slowRelayRoot = bytes32(0);

        if (totalClaimsAmount > 0) {
            usdc.mint(address(settler), totalClaimsAmount);
            bytes32 fundsReceivedRole = settler.FUNDS_RECEIVED_CALLER();
            vm.startPrank(admin);
            settler.grantRole(fundsReceivedRole, admin);
            settler.fundsReceived(block.chainid, bundleId, block.timestamp, totalClaimsAmount, 0);
            vm.stopPrank();
        }

        vm.prank(proposer);
        settler.proposeRootBundle(initBlocks, endBlocks, repaymentRoot, slowRelayRoot);
    }

    function _createDispute() internal {
        IRootSettler.RootBundle memory correctBundle = IRootSettler.RootBundle({
            challengePeriodEndTimestamp: 0,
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
    ) internal pure returns (bytes32) {
        return keccak256(abi.encode(recipient, amount));
    }

    function _getAssemblyLeaf(
        address recipient,
        uint256 amount
    ) internal pure returns (bytes32 leaf) {
        assembly {
            let ptr := mload(0x40)
            mstore(ptr, recipient)
            mstore(add(ptr, 0x20), amount)
            leaf := keccak256(ptr, 0x40)
        }
    }
}
