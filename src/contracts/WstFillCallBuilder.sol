// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IDestinationSettler} from "../interfaces/external/ERC7683.sol";
import {IFullSettlerV2} from "../interfaces/IFullSettlerV2.sol";
import {IV3SwapRouter} from "../interfaces/external/IV3SwapRouter.sol";
import {IWETH9} from "../interfaces/external/IWETH9.sol";
import {IStakingPrecompile, ISTAKING_ADDRESS} from "../interfaces/external/IStakingPrecompile.sol";
import {SolverExecutor} from "./SolverExecutor.sol";

interface IVaultPreview {
    function previewDeposit(
        uint256 assets
    ) external view returns (uint256 units);
}

interface IWstTaoDeposit {
    function deposit(
        address receiver,
        uint256 minUnitsOut
    ) external payable returns (uint256 units, uint256 stakeAdded);
}

interface IWstAlphaDeposit {
    function hotkey() external view returns (bytes32);
    function i_netuid() external view returns (uint256);

    function deposit(
        uint256 alphaAmount,
        address receiver,
        uint256 minUnitsOut
    ) external returns (uint256 units, uint256 alphaAdded);
}

/// @title WstFillCallBuilder
/// @notice Stateless calldata builder for a solver-owned executor's wst fill batch.
contract WstFillCallBuilder {
    uint256 internal constant RAO_PER_WEI = 1e9;

    struct WstTaoFillParams {
        address executor;
        address owner;
        address usdc;
        uint256 usdcAmount;
        address swapRouter;
        address wtao;
        uint24 poolFee;
        uint256 minWtaoOut;
        address wstTao;
        uint256 minUnitsOut;
        address settler;
        bytes32 orderId;
        bytes originData;
        uint256 outputAmount;
    }

    struct WstAlphaFillParams {
        address executor;
        address owner;
        address usdc;
        uint256 usdcAmount;
        address swapRouter;
        address wtao;
        uint24 poolFee;
        uint256 minWtaoOut;
        address wstAlpha;
        uint256 alphaAmount;
        uint256 minUnitsOut;
        address settler;
        bytes32 orderId;
        bytes originData;
        uint256 outputAmount;
    }

    error WstFillCallBuilder__ZeroAddress();
    error WstFillCallBuilder__UnitsShort(uint256 tokenWei, uint256 outputAmount);
    error WstFillCallBuilder__TaoNotWholeRao();

    /// @notice `assetsIn` is TAO wei for wstTao and alpha RAO for wstAlpha, matching that vault's `previewDeposit`.
    function previewTokenWei(
        address vault,
        uint256 assetsIn
    ) external view returns (uint256 units, uint256 tokenWei) {
        units = IVaultPreview(vault).previewDeposit(assetsIn);
        tokenWei = units * RAO_PER_WEI;
    }

    function buildWstTaoCalls(
        WstTaoFillParams calldata params
    ) public pure returns (SolverExecutor.Call[] memory calls) {
        _requireAddresses(
            params.executor, params.owner, params.usdc, params.swapRouter, params.wtao, params.wstTao, params.settler
        );
        require(params.minWtaoOut % RAO_PER_WEI == 0, WstFillCallBuilder__TaoNotWholeRao());
        _requireUnits(params.minUnitsOut, params.outputAmount);
        calls = new SolverExecutor.Call[](7);
        calls[0] = _transferFrom(params.usdc, params.owner, params.executor, params.usdcAmount);
        calls[1] = _approve(params.usdc, params.swapRouter, params.usdcAmount);
        calls[2] = _swap(
            params.swapRouter,
            params.usdc,
            params.wtao,
            params.poolFee,
            params.executor,
            params.usdcAmount,
            params.minWtaoOut
        );
        calls[3] = _withdraw(params.wtao, params.minWtaoOut);
        calls[4] = SolverExecutor.Call({
            target: params.wstTao,
            value: params.minWtaoOut,
            data: abi.encodeCall(IWstTaoDeposit.deposit, (params.executor, params.minUnitsOut))
        });
        calls[5] = _approve(params.wstTao, params.settler, params.outputAmount);
        calls[6] = _fill(params.settler, params.orderId, params.originData);
    }

    /// @notice Same batch as `buildWstTaoCalls`, with the V2 fill that passes `payTo`.
    function buildWstTaoCallsV2(
        WstTaoFillParams calldata params,
        address payTo
    ) external pure returns (SolverExecutor.Call[] memory calls) {
        calls = buildWstTaoCalls(params);
        calls[6] = _fillV2(params.settler, params.orderId, params.originData, payTo);
    }

    function buildWstAlphaCalls(
        WstAlphaFillParams calldata params
    ) public view returns (SolverExecutor.Call[] memory calls) {
        _requireAddresses(
            params.executor, params.owner, params.usdc, params.swapRouter, params.wtao, params.wstAlpha, params.settler
        );
        bytes32 hotkey = IWstAlphaDeposit(params.wstAlpha).hotkey();
        uint256 netuid = IWstAlphaDeposit(params.wstAlpha).i_netuid();
        require(hotkey != bytes32(0), WstFillCallBuilder__ZeroAddress());
        require(params.minWtaoOut % RAO_PER_WEI == 0, WstFillCallBuilder__TaoNotWholeRao());
        _requireUnits(params.minUnitsOut, params.outputAmount);
        calls = new SolverExecutor.Call[](9);
        calls[0] = _transferFrom(params.usdc, params.owner, params.executor, params.usdcAmount);
        calls[1] = _approve(params.usdc, params.swapRouter, params.usdcAmount);
        calls[2] = _swap(
            params.swapRouter,
            params.usdc,
            params.wtao,
            params.poolFee,
            params.executor,
            params.usdcAmount,
            params.minWtaoOut
        );
        calls[3] = _withdraw(params.wtao, params.minWtaoOut);
        calls[4] = SolverExecutor.Call({
            target: ISTAKING_ADDRESS,
            value: 0,
            data: abi.encodeCall(IStakingPrecompile.addStake, (hotkey, params.minWtaoOut / RAO_PER_WEI, netuid))
        });
        calls[5] = SolverExecutor.Call({
            target: ISTAKING_ADDRESS,
            value: 0,
            data: abi.encodeCall(IStakingPrecompile.approve, (params.wstAlpha, netuid, params.alphaAmount))
        });
        calls[6] = SolverExecutor.Call({
            target: params.wstAlpha,
            value: 0,
            data: abi.encodeCall(IWstAlphaDeposit.deposit, (params.alphaAmount, params.executor, params.minUnitsOut))
        });
        calls[7] = _approve(params.wstAlpha, params.settler, params.outputAmount);
        calls[8] = _fill(params.settler, params.orderId, params.originData);
    }

    /// @notice Same batch as `buildWstAlphaCalls`, with the V2 fill that passes `payTo`.
    function buildWstAlphaCallsV2(
        WstAlphaFillParams calldata params,
        address payTo
    ) external view returns (SolverExecutor.Call[] memory calls) {
        calls = buildWstAlphaCalls(params);
        calls[8] = _fillV2(params.settler, params.orderId, params.originData, payTo);
    }

    function _requireAddresses(
        address executor,
        address owner,
        address usdc,
        address swapRouter,
        address wtao,
        address vault,
        address settler
    ) internal pure {
        require(
            executor != address(0) && owner != address(0) && usdc != address(0) && swapRouter != address(0)
                && wtao != address(0) && vault != address(0) && settler != address(0),
            WstFillCallBuilder__ZeroAddress()
        );
    }

    function _requireUnits(
        uint256 minUnitsOut,
        uint256 outputAmount
    ) internal pure {
        uint256 tokenWei = minUnitsOut * RAO_PER_WEI;
        require(tokenWei >= outputAmount, WstFillCallBuilder__UnitsShort(tokenWei, outputAmount));
    }

    function _transferFrom(
        address token,
        address from,
        address to,
        uint256 amount
    ) internal pure returns (SolverExecutor.Call memory) {
        return
            SolverExecutor.Call({
                target: token, value: 0, data: abi.encodeCall(IERC20.transferFrom, (from, to, amount))
            });
    }

    function _approve(
        address token,
        address spender,
        uint256 amount
    ) internal pure returns (SolverExecutor.Call memory) {
        return SolverExecutor.Call({target: token, value: 0, data: abi.encodeCall(IERC20.approve, (spender, amount))});
    }

    function _swap(
        address router,
        address tokenIn,
        address tokenOut,
        uint24 poolFee,
        address recipient,
        uint256 amountIn,
        uint256 amountOutMinimum
    ) internal pure returns (SolverExecutor.Call memory) {
        IV3SwapRouter.ExactInputSingleParams memory swapParams = IV3SwapRouter.ExactInputSingleParams({
            tokenIn: tokenIn,
            tokenOut: tokenOut,
            fee: poolFee,
            recipient: recipient,
            amountIn: amountIn,
            amountOutMinimum: amountOutMinimum,
            sqrtPriceLimitX96: 0
        });
        return SolverExecutor.Call({
            target: router, value: 0, data: abi.encodeCall(IV3SwapRouter.exactInputSingle, (swapParams))
        });
    }

    function _withdraw(
        address wtao,
        uint256 amount
    ) internal pure returns (SolverExecutor.Call memory) {
        return SolverExecutor.Call({target: wtao, value: 0, data: abi.encodeCall(IWETH9.withdraw, (amount))});
    }

    function _fill(
        address settler,
        bytes32 orderId,
        bytes memory originData
    ) internal pure returns (SolverExecutor.Call memory) {
        return SolverExecutor.Call({
            target: settler, value: 0, data: abi.encodeCall(IDestinationSettler.fill, (orderId, originData, bytes("")))
        });
    }

    function _fillV2(
        address settler,
        bytes32 orderId,
        bytes memory originData,
        address payTo
    ) internal pure returns (SolverExecutor.Call memory) {
        return SolverExecutor.Call({
            target: settler,
            value: 0,
            data: abi.encodeCall(
                IDestinationSettler.fill,
                (orderId, originData, abi.encode(IFullSettlerV2.FillData({payTo: payTo, swapData: bytes("")})))
            )
        });
    }
}
