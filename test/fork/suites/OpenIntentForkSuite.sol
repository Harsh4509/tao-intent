// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/console2.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {FullSettler} from "../../../src/contracts/FullSettler.sol";
import {OnchainCrossChainOrder} from "../../../src/interfaces/external/ERC7683.sol";
import {IFullSettler} from "../../../src/interfaces/IFullSettler.sol";
import {ForkTestBase} from "../ForkTestBase.sol";

/// @dev Shared open-intent fork tests (origin → dest). Env binders supply chain/RPC matrix.
abstract contract OpenIntentForkSuite is ForkTestBase {
    uint256 public constant OPEN_AMOUNT = 10e6;

    function setUp() public virtual {
        setUpForkSuite();
        _requireEnv(forkEnv.originRpcEnv);
    }

    function testFork_OpenIntent() public {
        console2.log("Fork testing open on chainId:", block.chainid);

        assertTrue(
            originConfig.usdcAddress != address(0) && originConfig.defaultAdmin != address(0)
                && originConfig.fullSettler != address(0),
            "origin config incomplete"
        );

        address deployer = originConfig.defaultAdmin;
        vm.deal(deployer, 1 ether);
        _fundToken(originConfig.usdcAddress, deployer, OPEN_AMOUNT);

        FullSettler settler = FullSettler(payable(originConfig.fullSettler));
        _ensureDestinationSettler(settler, originConfig, destConfig);

        uint256 balanceEscrowedBefore = settler.balanceEscrowed();
        uint256 balanceInFeesBefore = settler.balanceInFees();
        uint16 protocolFeeBps = settler.protocolFeeBps();
        uint256 expectedProtocolFee = (OPEN_AMOUNT * protocolFeeBps) / 10_000;

        vm.startPrank(deployer);
        IERC20(originConfig.usdcAddress).approve(address(settler), OPEN_AMOUNT);

        IFullSettler.InputOrderData memory inputOrderData =
            _buildInputOrderData(originConfig, deployer, OPEN_AMOUNT, forkEnv.destChainId, destConfig.usdcAddress, "");

        OnchainCrossChainOrder memory order = OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 days),
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(inputOrderData)
        });

        settler.open(order);
        vm.stopPrank();

        assertEq(
            settler.balanceEscrowed() - balanceEscrowedBefore,
            OPEN_AMOUNT - expectedProtocolFee,
            "balanceEscrowed should increase by input minus protocol fee"
        );
        assertEq(
            settler.balanceInFees() - balanceInFeesBefore,
            expectedProtocolFee,
            "balanceInFees should increase by protocol fee"
        );
    }

    function testFork_OpenIntent_WithWethSwap() public {
        console2.log("Fork testing (wETH swap) on chainId:", block.chainid);

        if (originConfig.wethAddress == address(0) || originConfig.routerAddress == address(0)) vm.skip(true);

        address deployer = originConfig.defaultAdmin;
        vm.deal(deployer, 1 ether);

        FullSettler settler = FullSettler(payable(originConfig.fullSettler));

        if (settler.router() == address(0)) {
            vm.prank(originConfig.defaultAdmin);
            settler.setRouter(originConfig.routerAddress);
        }
        assertTrue(settler.router() != address(0), "settler router must be set for wETH swap test");

        _ensureDestinationSettler(settler, originConfig, destConfig);

        uint24 poolFee = originConfig.defaultPoolFee;
        if (poolFee == 0) vm.skip(true);
        _requireOriginWethUsdcPool();

        uint256 wethAmount = 1 ether;
        deal(originConfig.wethAddress, deployer, wethAmount + 1 ether);

        uint256 balanceEscrowedBefore = settler.balanceEscrowed();

        IFullSettler.InputOrderData memory inputOrderData = IFullSettler.InputOrderData({
            user: deployer,
            inputTokenToSwapFrom: originConfig.wethAddress,
            poolFee: poolFee,
            inputAmountToSwapFrom: wethAmount,
            swapDeadline: uint32(block.timestamp + 60),
            inputToken: originConfig.usdcAddress,
            inputAmount: OPEN_AMOUNT,
            outputToken: destConfig.usdcAddress,
            outputAmount: OPEN_AMOUNT,
            destinationChainId: forkEnv.destChainId,
            recipient: bytes32(uint256(uint160(deployer))),
            maxProtocolFeeBps: type(uint16).max,
            subtensorData: "",
            refundTo: deployer
        });

        OnchainCrossChainOrder memory order = OnchainCrossChainOrder({
            fillDeadline: uint32(block.timestamp + 1 days),
            orderDataType: settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            orderData: abi.encode(inputOrderData)
        });

        vm.startPrank(deployer);
        IERC20(originConfig.wethAddress).approve(address(settler), wethAmount);
        settler.open(order);
        vm.stopPrank();

        assertGe(
            settler.balanceEscrowed() - balanceEscrowedBefore,
            OPEN_AMOUNT,
            "balanceEscrowed should increase by at least OPEN_AMOUNT after wETH swap"
        );
    }
}
