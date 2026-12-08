// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

import {OftFullSettlerV2} from "./OftFullSettlerV2.sol";
import {IRootSettler} from "../../interfaces/IRootSettler.sol";

/**
 * @title SettlementChainFullSettlerV2
 * @notice V2 origin settler for the chain that already holds settlement USDC.
 * @dev The parent bridge calls Stargate. This override transfers that USDC to the root settler
 *      and notifies it in the same transaction. Pass `address(0)` for both wst addresses when this
 *      chain has no wst OFTs. Same-chain opens then revert. A chain that holds wst OFTs passes both.
 */
contract SettlementChainFullSettlerV2 is OftFullSettlerV2 {
    using SafeERC20 for IERC20;

    constructor(
        address usdcAddress,
        uint256 settlementChainId,
        address settlementChainUsdcAddress,
        address wethAddress,
        address defaultAdmin,
        address rootSettlerAddress,
        uint256 subtensorChainId,
        address stargateAdapter,
        uint32 dstEid,
        address wstTao,
        address wstAlphaRegistry
    )
        OftFullSettlerV2(
            usdcAddress,
            settlementChainId,
            settlementChainUsdcAddress,
            wethAddress,
            defaultAdmin,
            rootSettlerAddress,
            subtensorChainId,
            stargateAdapter,
            dstEid,
            wstTao,
            wstAlphaRegistry
        )
    {
        // Local USDC credit path: this settler must sit on the settlement chain with its USDC.
        require(
            usdcAddress == settlementChainUsdcAddress && settlementChainId == block.chainid,
            FullSettler__InvalidConfig()
        );
    }

    /// @dev The parent still checks escrow balances and deducts them before this call.
    ///      Stargate is not used. `dstEid` and the adapter stay in the constructor because the parent requires them.
    function _bridgeFundsToSettlementChain(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount,
        uint256 value
    ) internal override {
        require(value == 0, FullSettler__InvalidCall());
        uint256 totalAmount = paymentAmount + feeAmount;
        IERC20(i_usdcAddress).safeTransfer(i_rootSettlerAddress, totalAmount);
        IRootSettler(i_rootSettlerAddress)
            .fundsReceived(block.chainid, bundleId_, block.timestamp, paymentAmount, feeAmount);
    }
}
