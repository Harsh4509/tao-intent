// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Test} from "forge-std/Test.sol";

import {RootSettlerV2} from "../../src/contracts/RootSettlerV2.sol";
import {AddressToBytes32} from "../../src/libraries/AddressConversion.sol";
import {MockUSDC} from "../mocks/MockUSDC.sol";

contract RootSettlerV2Test is Test {
    using AddressToBytes32 for address;

    function test_fundsReceived_then_claim_pays_the_proof_recipient() public {
        address admin = makeAddr("admin");
        address recipient = makeAddr("recipient");
        uint256 amount = 10e6;

        MockUSDC usdc = new MockUSDC();
        RootSettlerV2 settler = new RootSettlerV2(address(usdc), admin, makeAddr("lzEndpoint"), makeAddr("trustedOApp"));

        usdc.mint(admin, settler.bondAmount());
        usdc.mint(address(settler), amount);
        vm.startPrank(admin);
        usdc.approve(address(settler), settler.bondAmount());
        settler.grantRole(settler.FUNDS_RECEIVED_CALLER(), admin);
        settler.fundsReceived(block.chainid, 0, block.timestamp, amount, 0);

        bytes32 leaf = keccak256(abi.encode(recipient, address(usdc).toBytes32(), amount));
        uint256[] memory blocks_ = new uint256[](settler.getSupportedChains().length);
        settler.proposeRootBundle(blocks_, blocks_, leaf, bytes32(0));
        vm.stopPrank();

        vm.warp(block.timestamp + settler.liveness() + 1);
        settler.claim(amount, settler.bundleId(), recipient, new bytes32[](0));

        assertEq(usdc.balanceOf(recipient), amount);
        assertEq(settler.totalAvailablePayment(), 0);
    }
}
