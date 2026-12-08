// SPDX-License-Identifier: MIT
pragma solidity ^0.8.16;

import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";

import {OnchainCrossChainOrder} from "../../src/interfaces/external/ERC7683.sol";
import {TestableOriginSettler} from "./TestableOriginSettler.sol";

/// @notice Malicious ERC20 token that reenters open() during transfer to trigger reentrancy guard
contract ReentrantERC20 is ERC20Mock {
    TestableOriginSettler public targetContract;
    bytes public storedOrder;

    constructor(
        address _targetContract
    ) {
        targetContract = TestableOriginSettler(payable(_targetContract));
    }

    function setTargetContract(
        address _targetContract
    ) external {
        targetContract = TestableOriginSettler(payable(_targetContract));
    }

    function setOrder(
        OnchainCrossChainOrder calldata order
    ) external {
        storedOrder = abi.encode(order);
    }

    function transferFrom(
        address from,
        address to,
        uint256 amount
    ) public override returns (bool success) {
        success = super.transferFrom(from, to, amount);

        if (to == address(targetContract) && storedOrder.length != 0) {
            targetContract.openMemory(abi.decode(storedOrder, (OnchainCrossChainOrder)));
        }
    }
}
