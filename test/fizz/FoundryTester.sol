// SPDX-License-Identifier: MIT
pragma solidity >=0.6.2 <0.9.0;

import {Test} from "forge-std/Test.sol";
import {console} from "forge-std/console.sol";
import {Handlers} from "./handlers/Handlers.sol";

/// @notice Contract to be used for quick testing with Foundry
contract FoundryTester is Test, Handlers {
    modifier asActor() override {
        vm.startPrank(actor);
        _;
        vm.stopPrank();
    }

    function setUp() public {
        setup();
    }

    // forge test --match-test test_sequence -vvv
    function test_sequence() public {
        oftFullSettlerV2_open_clamped(1000e6);
        oftFullSettlerV2_fill_clamped(1000, actors[1]);
        oftFullSettlerV2_sendFundsToSettlementChain_clamped(1, 0);
        settlementChainFullSettler_open_clamped(1000e6);
        settlementChainFullSettler_sendFundsToSettlementChain_clamped(1, 0);
        rootSettler_proposeRootBundle_clamped(1e6);
        rootSettler_claim_clamped();
        taoAlphaSwapV2_swap_clamped(1000);
        batchExecutor_executeBatch_clamped(1);
        solverExecutor_sweepNative_clamped(1);
    }

    // forge test --match-test test_probe_v2_handlers -vv
    function test_probe_v2_handlers() public {
        for (uint8 k; k < 20; k++) {
            for (uint8 variant; variant < 4; variant++) {
                try this.taoAlphaSwapV2_swapKind_clamped(k, 5, variant) {
                    console.log("swapKind ok", k, variant);
                } catch (bytes memory err) {
                    console.log("swapKind REVERT", k, variant);
                    console.logBytes(err);
                }
            }
        }
        for (uint8 op; op < 3; op++) {
            try this.taoFullSettlerV2_fillSubtensor_clamped(op, 5, actors[1]) {
                console.log("subtensorFill ok", op + 1);
            } catch (bytes memory err) {
                console.log("subtensorFill REVERT", op + 1);
                console.logBytes(err);
            }
        }
        try this.taoAlphaSwapV2_swapFor_clamped(1e18, actors[1]) {
            console.log("swapFor ok");
        } catch (bytes memory err) {
            console.log("swapFor REVERT");
            console.logBytes(err);
        }
        try this.oftFullSettlerV2_openSameChain_clamped(5, 100e6, false) {
            console.log("openSameChain ok");
        } catch (bytes memory err) {
            console.log("openSameChain REVERT");
            console.logBytes(err);
        }
        try this.oftFullSettlerV2_fillSameChain_clamped(actors[2]) {
            console.log("fillSameChain ok");
        } catch (bytes memory err) {
            console.log("fillSameChain REVERT");
            console.logBytes(err);
        }
        try this.oftFullSettlerV2_openSameChain_clamped(5, 123_456_789, true) {
            console.log("openSameChain partial ok");
        } catch (bytes memory err) {
            console.log("openSameChain partial REVERT");
            console.logBytes(err);
        }
        try this.oftFullSettlerV2_openNative_clamped(1 ether, false) {
            console.log("openNative ok");
        } catch (bytes memory err) {
            console.log("openNative REVERT");
            console.logBytes(err);
        }
        try this.oftFullSettlerV2_openNative_clamped(0, true) {
            console.log("openNative ZERO ok");
        } catch (bytes memory err) {
            console.log("openNative ZERO REVERT");
            console.logBytes(err);
        }
    }

    /// @notice SP-41 must not fail when claimFee's receiver is the swap contract itself.
    function test_claimFee_selfReceiver() public {
        taoAlphaSwapV2_donateERC20(1e6);
        taoAlphaSwapV2_secondary(0, 1, 0, address(taoAlphaSwapV2));
    }

    // forge test --match-test test_settlementChainV2_sequence -vvv
    function test_settlementChainV2_sequence() public {
        uint256 rootBefore = usdc.balanceOf(address(rootSettler));
        settlementChainFullSettlerV2_open_clamped(1000e6);
        settlementChainFullSettlerV2_openFor_clamped(500e6, actors[1]);
        settlementChainFullSettlerV2_fill_clamped(1000, actors[1]);
        uint256 escrowBefore = settlementChainFullSettlerV2.balanceEscrowed();
        settlementChainFullSettlerV2_sendFunds_full(7);
        assertGt(usdc.balanceOf(address(rootSettler)), rootBefore, "local bridge credits root");
        assertLt(settlementChainFullSettlerV2.balanceEscrowed(), escrowBefore, "bridge lowers escrow");
        settlementChainFullSettlerV2_open_clamped(10e6);
        settlementChainFullSettlerV2_refund_clamped();
    }
}
