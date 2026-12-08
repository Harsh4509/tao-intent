// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {Test} from "forge-std/Test.sol";
import {stdJson} from "forge-std/StdJson.sol";

import {DeploySettlersV2} from "../../script/DeploySettlersV2.s.sol";
import {RootSettlerV2} from "../../src/contracts/RootSettlerV2.sol";
import {OftFullSettlerV2} from "../../src/contracts/bridge-specific-settlers/OftFullSettlerV2.sol";
import {
    SettlementChainFullSettlerV2
} from "../../src/contracts/bridge-specific-settlers/SettlementChainFullSettlerV2.sol";

/// @dev Runs the V2 deploy script against the real testnet entries in `script/config/chains.json`:
///      421614 records `dstEid` 0 and no wst contracts, 11155111 has both wst addresses.
contract DeploySettlersV2Test is Test {
    using stdJson for string;

    uint256 internal constant ARB_SEPOLIA = 421_614;
    uint256 internal constant SEPOLIA = 11_155_111;
    uint256 internal constant SUBTENSOR_CHAIN_ID = 945;
    uint32 internal constant ARB_SEPOLIA_EID = 40_231;

    DeploySettlersV2 internal deployScript;
    string internal chains;

    function setUp() public {
        deployScript = new DeploySettlersV2();
        vm.setEnv("SUBTENSOR_CHAIN_ID", vm.toString(SUBTENSOR_CHAIN_ID));
        chains = vm.readFile(string.concat(vm.projectRoot(), "/script/config/chains.json"));
    }

    function _addr(
        uint256 chainId,
        string memory field
    ) internal view returns (address) {
        return chains.readAddress(string.concat(".", vm.toString(chainId), field));
    }

    function test_deployRootSettlerV2() public {
        vm.chainId(ARB_SEPOLIA);
        RootSettlerV2 root = deployScript.deployRootSettlerV2();

        assertEq(address(root.i_bondToken()), _addr(ARB_SEPOLIA, ".usdcAddress"), "bond token");
        assertEq(root.i_layerZeroEndpoint(), _addr(ARB_SEPOLIA, ".layerZero.layerZeroEndpoint"), "endpoint");
        assertEq(root.i_trustedComposeOApp(), _addr(ARB_SEPOLIA, ".layerZero.trustedComposeOApp"), "compose OApp");
    }

    function test_deploySettlementChainSettlerV2_fallsBackToOwnEid() public {
        vm.chainId(ARB_SEPOLIA);
        assertEq(chains.readUint(".421614.layerZero.dstEid"), 0, "fixture: V1 records dstEid 0 here");

        SettlementChainFullSettlerV2 settler = deployScript.deploySettlementChainSettlerV2();

        assertEq(settler.i_bridgeDstEid(), ARB_SEPOLIA_EID, "dstEid falls back to the chain's own EID");
        assertEq(settler.i_rootSettlerAddress(), _addr(ARB_SEPOLIA, ".rootSettlerV2Address"), "V2 root");
        assertEq(settler.i_usdcAddress(), _addr(ARB_SEPOLIA, ".usdcAddress"), "usdc");
        assertEq(settler.i_stargateAdapter(), _addr(ARB_SEPOLIA, ".layerZero.stargateAdapter"), "adapter");
        assertEq(settler.i_subtensorChainId(), SUBTENSOR_CHAIN_ID, "subtensor chain");
        assertEq(address(settler.i_wstTao()), address(0), "no wstTao on 421614");
        assertEq(address(settler.i_wstAlphaRegistry()), address(0), "no wst registry on 421614");
    }

    function test_deployOftSettlerV2_keepsWstOrder() public {
        vm.chainId(SEPOLIA);
        OftFullSettlerV2 settler = deployScript.deployOftSettlerV2();

        assertEq(settler.i_rootSettlerAddress(), _addr(SEPOLIA, ".rootSettlerV2Address"), "V2 root");
        assertEq(settler.i_usdcAddress(), _addr(SEPOLIA, ".usdcAddress"), "usdc");
        assertEq(settler.i_settlementChainUsdcAddress(), _addr(SEPOLIA, ".settlementChainUsdcAddress"), "settle usdc");
        assertEq(settler.i_bridgeDstEid(), uint32(chains.readUint(".11155111.layerZero.dstEid")), "dstEid");
        assertEq(address(settler.i_wstTao()), _addr(SEPOLIA, ".wstTao"), "wstTao");
        assertEq(address(settler.i_wstAlphaRegistry()), _addr(SEPOLIA, ".wstAlphaRegistry"), "wst registry");
    }
}
