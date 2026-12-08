// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";

import {DeploySettlers} from "../../script/DeploySettlers.s.sol";
import {RootSettler} from "../../src/contracts/RootSettler.sol";
import {LayerZeroFullSettler} from "../../src/contracts/bridge-specific-settlers/LayerZeroFullSettler.sol";
import {SettlementChainFullSettler} from "../../src/contracts/bridge-specific-settlers/SettlementChainFullSettler.sol";
import {TaoFullSettler} from "../../src/contracts/bridge-specific-settlers/TaoFullSettler.sol";

contract DeploySettlersTest is Test {
    DeploySettlers public deployScript;
    address public mockUSDCAdress = makeAddr("mockUSDC");
    address public rootSettlerAddress = makeAddr("rootSettler");
    address public settlementChainUsdc = makeAddr("settlementChainUsdc");
    address public stargateAdapter = makeAddr("stargateAdapter");

    uint256 public constant TEST_CHAIN_ID = 31_337;
    uint256 public constant SETTLEMENT_CHAIN_ID = 1;
    uint32 public constant DST_EID = 30_110;
    uint16 public constant SLIPPAGE_BPS = 50;
    uint256 public constant SUBTENSOR_CHAIN_ID = 945;

    address public constant CONFIG_LZ_ENDPOINT = 0x0000000000000000000000000000000000000e0E;
    address public constant CONFIG_TRUSTED_COMPOSE_OAPP = 0x0000000000000000000000000000000000000aa1;

    function setUp() public {
        deployScript = new DeploySettlers();
        vm.setEnv("SUBTENSOR_CHAIN_ID", vm.toString(SUBTENSOR_CHAIN_ID));
    }

    function test_deployRoot() public {
        vm.chainId(TEST_CHAIN_ID);
        RootSettler rootSettler = deployScript.deployRootSettler();

        // Verify deployment address is not zero
        assertTrue(address(rootSettler) != address(0), "RootSettler address should not be zero");

        // Verify configurations match
        assertEq(address(rootSettler.i_bondToken()), mockUSDCAdress, "USDC address mismatch");
        assertEq(rootSettler.i_layerZeroEndpoint(), CONFIG_LZ_ENDPOINT, "LayerZero endpoint mismatch");
        assertEq(rootSettler.i_trustedComposeOApp(), CONFIG_TRUSTED_COMPOSE_OAPP, "trusted compose OApp mismatch");
    }

    function test_deployLayerZero() public {
        vm.chainId(TEST_CHAIN_ID);
        LayerZeroFullSettler settler = deployScript.deployLayerZeroSettler();

        // Verify deployment address is not zero
        assertTrue(address(settler) != address(0), "LayerZeroFullSettler address should not be zero");

        // Verify configurations match
        assertEq(settler.i_usdcAddress(), mockUSDCAdress, "USDC address mismatch");
        assertEq(settler.i_settlementChainId(), SETTLEMENT_CHAIN_ID, "Settlement chain ID mismatch");
        assertEq(settler.i_subtensorChainId(), SUBTENSOR_CHAIN_ID, "Subtensor chain ID mismatch");
        assertEq(settler.i_rootSettlerAddress(), rootSettlerAddress, "Root settler address mismatch");
        assertEq(settler.i_stargateAdapter(), stargateAdapter, "Stargate adapter mismatch");
        assertEq(settler.i_bridgeDstEid(), DST_EID, "Destination EID mismatch");
    }

    function test_deploySettlementChain() public {
        vm.chainId(TEST_CHAIN_ID);
        SettlementChainFullSettler settler = deployScript.deploySettlementChainSettler();

        // Verify deployment address is not zero
        assertTrue(address(settler) != address(0), "SettlementChainFullSettler address should not be zero");

        // Verify configurations match
        assertEq(settler.i_usdcAddress(), mockUSDCAdress, "USDC address mismatch");
        assertEq(settler.i_settlementChainId(), SETTLEMENT_CHAIN_ID, "Settlement chain ID mismatch");
        assertEq(settler.i_subtensorChainId(), SUBTENSOR_CHAIN_ID, "Subtensor chain ID mismatch");
        assertEq(settler.i_rootSettlerAddress(), rootSettlerAddress, "Root settler address mismatch");
    }

    function test_deployTaoSettler() public {
        vm.chainId(TEST_CHAIN_ID);
        TaoFullSettler settler = deployScript.deployTaoSettler();

        // Verify deployment address is not zero
        assertTrue(address(settler) != address(0), "TaoFullSettler address should not be zero");

        // Verify configurations match (same as LayerZero)
        assertEq(settler.i_usdcAddress(), mockUSDCAdress, "USDC address mismatch");
        assertEq(settler.i_settlementChainId(), SETTLEMENT_CHAIN_ID, "Settlement chain ID mismatch");
        assertEq(settler.i_subtensorChainId(), SUBTENSOR_CHAIN_ID, "Subtensor chain ID mismatch");
        assertEq(settler.i_rootSettlerAddress(), rootSettlerAddress, "Root settler address mismatch");
        assertEq(settler.i_stargateAdapter(), stargateAdapter, "Stargate adapter mismatch");
        assertEq(settler.i_bridgeDstEid(), DST_EID, "Destination EID mismatch");
    }
}
