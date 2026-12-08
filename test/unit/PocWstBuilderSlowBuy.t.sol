// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {TaoFullSettlerV2PathsTest} from "./FullSettlerV2Paths.t.sol";
import {SolverExecutor} from "../../src/contracts/SolverExecutor.sol";
import {WstFillCallBuilder} from "../../src/contracts/WstFillCallBuilder.sol";
import {IFullSettlerV2} from "../../src/interfaces/IFullSettlerV2.sol";

/// @notice PoC: `buildWstTaoCallsV2` / `buildWstAlphaCallsV2` hard-code `value: 0` on the `fill` call.
///         A slow-buy (delivery) fill must pay the LayerZero fee as `msg.value` inside `fill`
///         (`_sendVaultOft`: `require(msg.value >= fee.nativeFee)`), so every slow-buy batch the
///         builder produces reverts.
/// Run: forge test --match-path test/unit/PocWstBuilderSlowBuy.t.sol --match-test test_poc -vvv
contract PocWstBuilderSlowBuyTest is TaoFullSettlerV2PathsTest {
    uint32 internal constant EID = 30_101; // e.g. Ethereum
    uint256 internal constant LZ_FEE = 1000;
    uint256 internal constant OUT = 2e12; // whole shared-decimal units, no dust

    function test_poc_v2BuilderSlowBuyFillAlwaysReverts() public {
        // Slow buy: user on Ethereum buys wstTAO; filled on Subtensor, OFT-delivered to the beneficiary.
        wstTao.setPeer(EID, bytes32(uint256(1)));
        wstTao.setNativeFee(LZ_FEE);
        IFullSettlerV2.OrderData memory order = _oftOrder(address(wstTao), OUT, EID);
        bytes32 orderId = keccak256(abi.encode(order));

        // The solver's executor is the filler (as documented). It holds the vault shares produced by the
        // earlier batch steps (USDC -> wTAO -> unwrap -> wstTao.deposit) and native TAO for the LZ fee.
        SolverExecutor exec = new SolverExecutor(solver);
        bytes32 solverRole = tao.SOLVER_ROLE();
        vm.prank(admin);
        tao.grantRole(solverRole, address(exec));
        wstTao.mint(address(exec), OUT);
        vm.deal(address(exec), 1 ether);

        // Build the batch with the V2 builder (the one M-77 recommends).
        WstFillCallBuilder builder = new WstFillCallBuilder();
        SolverExecutor.Call[] memory calls = builder.buildWstTaoCallsV2(_params(address(exec), orderId, order), payTo);
        SolverExecutor.Call memory fillCall = calls[6];
        assertEq(fillCall.target, address(tao), "last call is settler.fill");
        assertEq(fillCall.value, 0, "builder hard-codes zero native value on fill");

        // Execute the tail of the generated batch (approve settler + fill). The acquisition steps before
        // it are irrelevant to the failure and are replaced by minting the shares to the executor above.
        SolverExecutor.Call[] memory tail = new SolverExecutor.Call[](2);
        tail[0] = calls[5];
        tail[1] = fillCall;

        vm.deal(solver, LZ_FEE);
        vm.prank(solver);
        vm.expectRevert(
            abi.encodeWithSelector(
                SolverExecutor.SolverExecutor__CallFailed.selector,
                1,
                abi.encodeWithSelector(IFullSettlerV2.FullSettlerV2__InsufficientNativeFee.selector)
            )
        );
        exec.execute{value: LZ_FEE}(tail); // even funding `execute` does not help: the inner call sends 0
        assertEq(tao.fillRecords(orderId), bytes32(0), "slow buy never fills through the builder");

        // Control: the identical batch with only `value` patched to the LZ fee succeeds.
        tail[1].value = LZ_FEE;
        vm.prank(solver);
        exec.execute(tail);
        assertTrue(tao.fillRecords(orderId) != bytes32(0), "patched batch fills");
        assertEq(wstTao.sendCalls(), 1, "OFT sent to the beneficiary");
    }

    function _params(
        address exec,
        bytes32 orderId,
        IFullSettlerV2.OrderData memory order
    ) internal view returns (WstFillCallBuilder.WstTaoFillParams memory p) {
        p = WstFillCallBuilder.WstTaoFillParams({
            executor: exec,
            owner: solver,
            usdc: address(usdc),
            usdcAmount: 10e6,
            swapRouter: address(router),
            wtao: address(weth),
            poolFee: 500,
            minWtaoOut: 1e18,
            wstTao: address(wstTao),
            minUnitsOut: OUT / 1e9,
            settler: address(tao),
            orderId: orderId,
            originData: abi.encode(order),
            outputAmount: OUT
        });
    }
}
