// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

// -------------------------------- OPENZEPPELIN --------------------------------
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {SafeERC20} from "@openzeppelin/contracts/token/ERC20/utils/SafeERC20.sol";

// --------------------------------- INTERNAL -----------------------------------
import {FullSettler} from "../FullSettler.sol";
import {IRootSettler} from "../../interfaces/IRootSettler.sol";

/**
 * @title SettlementChainFullSettler
 * @notice This contract is used as full settler on the same chain as the settlement chain, meaning that bridging funds is done by simply transferring the funds to the root settler.
 */
contract SettlementChainFullSettler is FullSettler {
    using SafeERC20 for IERC20;

    constructor(
        address usdcAddress,
        uint256 settlementChainId,
        address settlementChainUsdcAddress,
        address wethAddress,
        address defaultAdmin,
        address rootSettlerAddress,
        uint256 subtensorChainId
    )
        FullSettler(
            usdcAddress,
            settlementChainId,
            settlementChainUsdcAddress,
            wethAddress,
            defaultAdmin,
            rootSettlerAddress,
            subtensorChainId
        )
    {}

    /**
     * @inheritdoc FullSettler
     */
    function _bridgeFundsToSettlementChain(
        uint256 bundleId_,
        uint256 paymentAmount,
        uint256 feeAmount
    ) internal override {
        uint256 totalAmount = paymentAmount + feeAmount;
        IERC20(i_usdcAddress).safeTransfer(i_rootSettlerAddress, totalAmount);
        IRootSettler(i_rootSettlerAddress)
            .fundsReceived(block.chainid, bundleId_, block.timestamp, paymentAmount, feeAmount);
    }
}
