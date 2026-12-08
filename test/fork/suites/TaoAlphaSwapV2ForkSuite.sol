// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {console2} from "forge-std/console2.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {IWETH9} from "../../../src/interfaces/external/IWETH9.sol";
import {TaoAlphaSwapV2} from "../../../src/contracts/TaoAlphaSwapV2.sol";
import {ForkTestBase} from "../ForkTestBase.sol";

interface IUniswapV3PoolLiquidity {
    function liquidity() external view returns (uint128);
}

interface IDecimals {
    function decimals() external view returns (uint8);
}

/// @dev Shared TaoAlphaSwapV2 smoke and plain ERC-20 swaps on the destination (Subtensor) fork.
abstract contract TaoAlphaSwapV2ForkSuite is ForkTestBase {
    uint256 private constant NATIVE_OR_WTAO_IN = 1 ether;
    uint256 private constant USDC_WHOLE_UNITS = 100;

    function setUp() public virtual {
        setUpForkSuite();
        _initDestFork();
    }

    function testFork_TaoAlphaSwapV2_DeploymentSmoke() public {
        _selectDestFork();

        address alphaSwapAddr = destConfig.taoAlphaSwapV2;
        if (alphaSwapAddr == address(0)) {
            vm.skip(true);
        }

        console2.log("Fork testing TaoAlphaSwapV2 on chainId:", block.chainid);
        assertEq(block.chainid, forkEnv.destChainId, "wrong fork chain");

        TaoAlphaSwapV2 alphaSwap = TaoAlphaSwapV2(payable(alphaSwapAddr));
        address router = alphaSwap.router();
        bytes32 hotkey = alphaSwap.delegatorHotkey();
        uint16 fee = alphaSwap.feeBps();

        assertTrue(router != address(0), "router must be set");
        assertEq(router, destConfig.routerAddress, "router must match chains.json");
        assertTrue(hotkey != bytes32(0), "delegatorHotkey must be set");
        assertLt(fee, 10_000, "feeBps must be below 100%");
        assertEq(address(alphaSwap.i_WTAO()), destConfig.wethAddress, "i_WTAO must match chains.json");
        assertEq(address(alphaSwap.i_wstTao()), destConfig.wstTao, "i_wstTao must match chains.json");
        assertEq(address(alphaSwap.i_registry()), destConfig.wstAlphaRegistry, "i_registry must match chains.json");
        assertFalse(alphaSwap.paused(), "must not be paused");
        assertTrue(
            alphaSwap.hasRole(alphaSwap.DEFAULT_ADMIN_ROLE(), destConfig.defaultAdmin),
            "defaultAdmin must hold DEFAULT_ADMIN_ROLE"
        );
        if (destConfig.operationalRoles.feeClaimer != address(0)) {
            assertTrue(
                alphaSwap.hasRole(alphaSwap.FEE_CLAIMER_ROLE(), destConfig.operationalRoles.feeClaimer),
                "feeClaimer must hold FEE_CLAIMER_ROLE"
            );
        }

        console2.log("TaoAlphaSwapV2:", alphaSwapAddr);
        console2.log("Router:", router);
        console2.log("Fee bps:", fee);
    }

    function testFork_TaoAlphaSwapV2_NativeToUsdc() public {
        TaoAlphaSwapV2 alphaSwap = _selectReadySwap();
        address user = makeAddr("nativeToUsdc");
        vm.deal(user, NATIVE_OR_WTAO_IN);
        _swapAndCheckFee(
            alphaSwap, user, alphaSwap.NATIVE_TOKEN(), destConfig.usdcAddress, NATIVE_OR_WTAO_IN, NATIVE_OR_WTAO_IN
        );
    }

    function testFork_TaoAlphaSwapV2_WtaoToUsdc() public {
        TaoAlphaSwapV2 alphaSwap = _selectReadySwap();
        address user = makeAddr("wtaoToUsdc");
        vm.deal(user, NATIVE_OR_WTAO_IN);
        vm.prank(user);
        IWETH9(destConfig.wethAddress).deposit{value: NATIVE_OR_WTAO_IN}();
        vm.prank(user);
        IERC20(destConfig.wethAddress).approve(address(alphaSwap), NATIVE_OR_WTAO_IN);
        _swapAndCheckFee(alphaSwap, user, destConfig.wethAddress, destConfig.usdcAddress, NATIVE_OR_WTAO_IN, 0);
    }

    function testFork_TaoAlphaSwapV2_UsdcToWtao() public {
        TaoAlphaSwapV2 alphaSwap = _selectReadySwap();
        address user = makeAddr("usdcToWtao");
        uint256 amountIn = _usdcAmount();
        _fundToken(destConfig.usdcAddress, user, amountIn);
        vm.prank(user);
        IERC20(destConfig.usdcAddress).approve(address(alphaSwap), amountIn);
        _swapAndCheckFee(alphaSwap, user, destConfig.usdcAddress, destConfig.wethAddress, amountIn, 0);
    }

    function testFork_TaoAlphaSwapV2_UsdcToNative() public {
        TaoAlphaSwapV2 alphaSwap = _selectReadySwap();
        address user = makeAddr("usdcToNative");
        uint256 amountIn = _usdcAmount();
        _fundToken(destConfig.usdcAddress, user, amountIn);
        vm.prank(user);
        IERC20(destConfig.usdcAddress).approve(address(alphaSwap), amountIn);
        _swapAndCheckFee(alphaSwap, user, destConfig.usdcAddress, alphaSwap.NATIVE_TOKEN(), amountIn, 0);
    }

    /// @dev Skip when V2 is undeployed or the configured wTAO/USDC pool has no liquidity.
    function _selectReadySwap() internal returns (TaoAlphaSwapV2 alphaSwap) {
        _selectDestFork();
        bool poolReady = _poolHasLiquidity();
        if (destConfig.taoAlphaSwapV2 == address(0) || !poolReady) {
            if (destConfig.taoAlphaSwapV2 != address(0)) {
                console2.log("SKIP: wTAO/USDC pool missing or empty");
            }
            vm.skip(true);
        }
        alphaSwap = TaoAlphaSwapV2(payable(destConfig.taoAlphaSwapV2));
    }

    function _poolHasLiquidity() internal view returns (bool) {
        address pool = destConfig.wethUsdcPoolAddress;
        if (pool == address(0) || pool.code.length == 0) {
            return false;
        }
        return IUniswapV3PoolLiquidity(pool).liquidity() > 0;
    }

    function _usdcAmount() internal view returns (uint256) {
        return USDC_WHOLE_UNITS * 10 ** uint256(IDecimals(destConfig.usdcAddress).decimals());
    }

    function _liveErc20Swap(
        address tokenIn,
        address tokenOut,
        uint256 amountIn
    ) internal view returns (TaoAlphaSwapV2.SwapInstructions memory s) {
        s.kind = TaoAlphaSwapV2.SwapKind.Erc20ForErc20;
        s.tokenIn = tokenIn;
        s.tokenOut = tokenOut;
        s.amountIn = amountIn;
        s.poolFee = destConfig.defaultPoolFee;
        s.deadline = uint32(block.timestamp + 1 days);
        s.maxFeeBps = 9999;
        s.depositHotkey = bytes32(0);
    }

    function _swapAndCheckFee(
        TaoAlphaSwapV2 alphaSwap,
        address user,
        address tokenIn,
        address tokenOut,
        uint256 amountIn,
        uint256 value
    ) internal {
        uint256 userBefore = _assetBalance(alphaSwap, tokenOut, user);
        uint256 routerBefore = _assetBalance(alphaSwap, tokenOut, address(alphaSwap));
        vm.prank(user);
        uint256 amountOut = alphaSwap.swap{value: value}(_liveErc20Swap(tokenIn, tokenOut, amountIn));
        uint256 userGain = _assetBalance(alphaSwap, tokenOut, user) - userBefore;
        uint256 fee = _assetBalance(alphaSwap, tokenOut, address(alphaSwap)) - routerBefore;
        assertEq(amountOut, userGain, "amountOut must be the caller balance increase");
        assertGt(amountOut, 0, "swap must produce output");
        assertEq(fee, (amountOut + fee) * alphaSwap.feeBps() / 10_000, "fee must match feeBps");
    }

    function _assetBalance(
        TaoAlphaSwapV2 alphaSwap,
        address token,
        address account
    ) internal view returns (uint256) {
        if (token == alphaSwap.NATIVE_TOKEN()) {
            return account.balance;
        }
        return IERC20(token).balanceOf(account);
    }
}
