// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/console2.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {FullSettler} from "../../../src/contracts/FullSettler.sol";
import {IFullSettler} from "../../../src/interfaces/IFullSettler.sol";
import {SettlerCommonLib} from "../../../src/libraries/SettlerCommonLib.sol";
import {ForkTestBase} from "../ForkTestBase.sol";

/// @dev Shared fill-intent fork tests on destination for origin → dest intents.
abstract contract FillIntentForkSuite is ForkTestBase {
    using SettlerCommonLib for IFullSettler.OrderData;

    uint256 public constant FILL_AMOUNT = 10e6;

    function setUp() public virtual {
        setUpForkSuite();
        _initOriginAndDestForks();
        _requireOperationalRoles(originConfig.operationalRoles);
    }

    function testFork_OperationalRolesGranted() public {
        FullSettler settler = _destinationSettler();
        assertTrue(settler.hasRole(settler.SOLVER_ROLE(), originConfig.operationalRoles.solver));
        assertTrue(settler.hasRole(settler.BRIDGER_ROLE(), originConfig.operationalRoles.bridger));
        assertTrue(settler.hasRole(settler.REFUNDER_ROLE(), originConfig.operationalRoles.refunder));
    }

    function testFork_FillIntent() public {
        FullSettler settler = _destinationSettler();
        console2.log("Fork testing fill on chainId:", block.chainid);
        address solver = originConfig.operationalRoles.solver;
        address recipient = 0xA6cc9397d29b631b69782e5F7fB9801224C8FA90;
        uint256 previousBalance = IERC20(destConfig.usdcAddress).balanceOf(recipient);

        IFullSettler.OrderData memory orderData =
            _buildFillOrderData(originConfig, destConfig, recipient, recipient, FILL_AMOUNT, 0);
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        vm.deal(solver, 1 ether);
        _fundToken(destConfig.usdcAddress, solver, FILL_AMOUNT);
        vm.startPrank(solver);
        IERC20(destConfig.usdcAddress).approve(address(settler), FILL_AMOUNT);
        settler.fill(orderId, originData, "");
        vm.stopPrank();

        assertEq(IERC20(destConfig.usdcAddress).balanceOf(recipient), previousBalance + FILL_AMOUNT);
    }

    function testFork_FillIntent_WithSwap() public {
        FullSettler settler = _destinationSettler();
        if (destConfig.wethAddress == address(0) || destConfig.routerAddress == address(0)) vm.skip(true);
        uint24 poolFee = destConfig.defaultPoolFee;
        if (poolFee == 0) vm.skip(true);
        address destPool = destConfig.wethUsdcPoolAddress;
        if (destPool == address(0) || destPool.code.length == 0) {
            console2.log("SKIP: WETH/USDC pool not configured or not deployed on dest chain");
            vm.skip(true);
        }

        if (settler.router() == address(0)) {
            vm.prank(destConfig.defaultAdmin);
            settler.setRouter(destConfig.routerAddress);
        }

        address solver = originConfig.operationalRoles.solver;
        address recipient = solver;

        IFullSettler.OrderData memory orderData =
            _buildFillOrderData(originConfig, destConfig, recipient, recipient, FILL_AMOUNT, 0);
        bytes32 orderId = orderData.orderIdentifier();
        bytes memory originData = abi.encode(orderData);

        // Enough wrapped-native to cover FILL_AMOUNT USDC after pool fees/slippage.
        // 1 ether is oversized for ~10 USDC on ETH/Base; on Subtensor wTAO it is still modest.
        uint256 wethAmount = 1 ether;
        _fundToken(destConfig.wethAddress, solver, wethAmount);

        bytes memory fillerData = abi.encode(
            IFullSettler.SwapData({
                poolFee: poolFee,
                inputToken: destConfig.wethAddress,
                inputAmount: wethAmount,
                swapDeadline: uint32(block.timestamp + 60),
                refundAddress: solver
            })
        );

        vm.startPrank(solver);
        IERC20(destConfig.wethAddress).approve(address(settler), wethAmount);
        settler.fill(orderId, originData, fillerData);
        vm.stopPrank();

        assertGe(IERC20(destConfig.usdcAddress).balanceOf(recipient), FILL_AMOUNT);
    }

    function _destinationSettler() internal returns (FullSettler settler) {
        _selectDestFork();
        settler = FullSettler(payable(destConfig.fullSettler));
    }
}
