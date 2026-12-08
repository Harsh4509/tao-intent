// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/console2.sol";

import {FullSettler} from "../../../src/contracts/FullSettler.sol";
import {RootSettler} from "../../../src/contracts/RootSettler.sol";
import {ForkTestBase} from "../ForkTestBase.sol";

/// @dev Read-only topology smoke: origin FullSettler, dest TaoFullSettler, root RootSettler.
abstract contract TopologySmokeForkSuite is ForkTestBase {
    function setUp() public virtual {
        setUpForkSuite();
    }

    function testFork_OriginFullSettlerConfigured() public {
        string memory rpc = _requireEnv(forkEnv.originRpcEnv);
        vm.createSelectFork(rpc);
        assertEq(block.chainid, forkEnv.originChainId);

        assertTrue(originConfig.fullSettler != address(0), "origin fullSettler not configured");
        assertTrue(originConfig.usdcAddress != address(0), "origin USDC not configured");
        assertTrue(originConfig.wethAddress != address(0), "origin wETH not configured");
        assertEq(originConfig.settlementChainId, forkEnv.rootChainId, "settlement chain should be root chain");

        FullSettler settler = FullSettler(payable(originConfig.fullSettler));
        assertLe(settler.protocolFeeBps(), 10_000, "protocol fee within bounds");

        console2.log("Origin FullSettler:", originConfig.fullSettler);
        console2.log("Settlement chain:", originConfig.settlementChainId);
    }

    function testFork_DestTaoFullSettlerConfigured() public {
        string memory rpc = _requireEnv(forkEnv.destRpcEnv);
        vm.createSelectFork(rpc);
        assertEq(block.chainid, forkEnv.destChainId);

        assertTrue(destConfig.fullSettler != address(0), "dest fullSettler not configured");
        assertTrue(destConfig.usdcAddress != address(0), "dest USDC not configured");
        assertTrue(destConfig.wethAddress != address(0), "dest wETH not configured");
        assertEq(destConfig.settlementChainId, forkEnv.rootChainId, "settlement chain should be root chain");

        FullSettler settler = FullSettler(payable(destConfig.fullSettler));
        assertLe(settler.protocolFeeBps(), 10_000, "protocol fee within bounds");

        console2.log("Dest TaoFullSettler:", destConfig.fullSettler);
    }

    function testFork_RootSettlerConfigured() public {
        string memory rpc = _requireEnv(forkEnv.rootRpcEnv);
        vm.createSelectFork(rpc);
        assertEq(block.chainid, forkEnv.rootChainId);

        assertTrue(rootConfig.rootSettlerAddress != address(0), "root RootSettler not configured");

        RootSettler root = RootSettler(payable(rootConfig.rootSettlerAddress));
        uint256 bundleId = root.bundleId();
        assertGe(bundleId, 0, "bundleId readable");

        console2.log("RootSettler:", rootConfig.rootSettlerAddress);
        console2.log("bundleId:", bundleId);
    }
}
