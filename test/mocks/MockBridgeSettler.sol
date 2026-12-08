// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";

import {FullSettler} from "../../src/contracts/FullSettler.sol";

contract MockBridgeSettler is FullSettler {
    address private _bridge;

    constructor(
        address _usdcAddress,
        uint256 _settlementChainId,
        address _settlementChainUsdcAddress,
        address _wethAddress,
        address _defaultAdmin,
        address _rootSettlerAddress,
        uint256 _subtensorChainId
    )
        FullSettler(
            _usdcAddress,
            _settlementChainId,
            _settlementChainUsdcAddress,
            _wethAddress,
            _defaultAdmin,
            _rootSettlerAddress,
            _subtensorChainId
        )
    {}

    /**
     * @inheritdoc FullSettler
     */
    function _bridgeFundsToSettlementChain(
        uint256,
        uint256 paymentAmount,
        uint256 feeAmount
    ) internal override {
        // Mock implementation
        uint256 amount = paymentAmount + feeAmount;
        IERC20(i_usdcAddress).transfer(i_rootSettlerAddress, amount);
    }
}
