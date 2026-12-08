// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import "../Base.sol";
import {Properties} from "../Properties.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

/// @notice Handles the interaction with BatchExecutor
abstract contract BatchExecutorHandler is Properties {
    function batchExecutor_executeBatch_clamped(
        uint256 deadlineSeed
    ) public {
        BatchExecutor.Call[] memory calls = new BatchExecutor.Call[](0);
        _executeDelegatedBatch(calls, block.timestamp + 1 + (deadlineSeed % 1 days));
    }

    function batchExecutor_executeBatch(
        BatchExecutor.Call[] memory calls,
        uint256, /* expectedNonce */
        uint256 deadline,
        bytes memory /* signature */
    ) public payable {
        if (deadline < block.timestamp) deadline = block.timestamp;
        _executeDelegatedBatch(calls, deadline);
    }

    /// @dev Etch the template onto the actor, sign as that actor, then restore the actor's code.
    ///      Leaving BatchExecutor code on the actor drops its `receive` and breaks later native sweeps.
    function _executeDelegatedBatch(
        BatchExecutor.Call[] memory calls,
        uint256 deadline
    ) internal {
        address account = actor;
        bytes memory previous = account.code;
        _etch(account, address(batchExecutor).code);
        BatchExecutor delegated = BatchExecutor(payable(account));
        uint256 nonce = delegated.nonces(account);
        bytes32 digest = batchExecutor.computeDigest(account, calls, nonce, deadline);
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(_actorKey(account), MessageHashUtils.toEthSignedMessageHash(digest));
        delegated.executeBatch{value: msg.value}(calls, nonce, deadline, abi.encodePacked(r, s, v));
        _etch(account, previous);
    }
}
