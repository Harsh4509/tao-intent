// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TaoAlphaSwapV2} from "../../src/contracts/TaoAlphaSwapV2.sol";

/// @dev Test-only. Lives under `test/harnesses/` so `forge build --sizes` can skip it (EIP-170).
contract TaoAlphaSwapV2RouteHarness is TaoAlphaSwapV2 {
    constructor(
        address wtao,
        address wstTao_,
        address registry_,
        address admin,
        bytes32 hotkey
    ) TaoAlphaSwapV2(wtao, wstTao_, registry_, admin, hotkey) {}

    function routeUnhandled(
        SwapInstructions calldata s
    ) external returns (uint256 amountOut, uint256 fee) {
        // One past AlphaForGamma — keeps the unknown-kind arm covered as new SwapKinds land.
        return _route(uint8(SwapKind.AlphaForGamma) + 1, s);
    }
}
