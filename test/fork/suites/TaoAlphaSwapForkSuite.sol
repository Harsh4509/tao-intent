// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/console2.sol";

import {TaoAlphaSwap} from "../../../src/contracts/TaoAlphaSwap.sol";
import {ForkTestBase} from "../ForkTestBase.sol";

/// @dev Shared TaoAlphaSwap smoke on the destination (Subtensor) fork.
abstract contract TaoAlphaSwapForkSuite is ForkTestBase {
    function setUp() public virtual {
        setUpForkSuite();
        _initDestFork();
    }

    function testFork_TaoAlphaSwap_DeploymentSmoke() public {
        _selectDestFork();

        address alphaSwapAddr = _resolveAlphaSwapAddress();
        if (alphaSwapAddr == address(0)) {
            vm.skip(true);
        }

        console2.log("Fork testing TaoAlphaSwap on chainId:", block.chainid);
        assertEq(block.chainid, forkEnv.destChainId, "wrong fork chain");

        TaoAlphaSwap alphaSwap = TaoAlphaSwap(payable(alphaSwapAddr));
        address router = alphaSwap.router();
        bytes32 hotkey = alphaSwap.delegatorHotkey();
        uint16 fee = alphaSwap.feeBps();
        uint16 proxyFee = alphaSwap.proxyFeeBps();

        assertTrue(router != address(0), "router must be set");
        assertTrue(hotkey != bytes32(0), "delegatorHotkey must be set");
        assertLt(fee, 10_000, "feeBps must be below 100%");
        assertLt(proxyFee, 10_000, "proxyFeeBps must be below 100%");

        console2.log("TaoAlphaSwap:", alphaSwapAddr);
        console2.log("Router:", router);
        console2.log("Fee bps:", fee);
        console2.log("Proxy fee bps:", proxyFee);
    }
}
