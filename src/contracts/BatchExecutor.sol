// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {ECDSA} from "@openzeppelin/contracts/utils/cryptography/ECDSA.sol";
import {MessageHashUtils} from "@openzeppelin/contracts/utils/cryptography/MessageHashUtils.sol";

/// @title BatchExecutor
/// @notice EIP-7702 compatible batch executor for EOA smart account functionality.
///
/// @dev How it works:
///   1. This contract is deployed once at a fixed address.
///   2. An EOA signs a type-4 (0x04) authorization delegating to this contract.
///   3. When the EOA's address is called, the EVM runs BatchExecutor's bytecode
///      but with `address(this)` equal to the EOA — i.e. storage, ETH balance
///      and msg.sender checks all operate on the EOA.
///   4. This lets users do approve + open in one atomic transaction instead of two.
///
/// @dev Security note on domain separation:
///   At runtime in a 7702-delegated call, `address(this)` == the EOA, NOT this contract.
///   The `EXECUTOR_ADDRESS` immutable captures this contract's real deployed address in
///   the constructor (before any delegation), so it stays correct regardless of context.
contract BatchExecutor {
    using ECDSA for bytes32;
    using MessageHashUtils for bytes32;

    // ============================================================================
    //                         Constants & Immutables
    // ============================================================================

    /// @notice The deployed address of this BatchExecutor template.
    ///         Captured in the constructor so it is baked into the contract bytecode.
    ///         In 7702-delegated execution address(this) == EOA, making this immutable
    ///         the only reliable way to reference the actual template contract address.
    address private immutable EXECUTOR_ADDRESS;

    // ============================================================================
    //                               Structs
    // ============================================================================

    struct Call {
        address target;
        uint256 value;
        bytes data;
    }

    // ============================================================================
    //                            State Variables (ERC-7201)
    // ============================================================================

    /// @custom:storage-location erc7201:BatchExecutor.storage.v1
    struct BatchExecutorStorage {
        /// @notice Per-EOA nonce. In 7702 context storage lives at the EOA's address,
        ///         so each EOA has its own independent nonce counter.
        mapping(address => uint256) nonces;
    }

    // keccak256(abi.encode(uint256(keccak256("BatchExecutor.storage.v1")) - 1)) & ~bytes32(uint256(0xff))
    bytes32 private constant STORAGE_SLOT = 0xaaa83d7c43e8d687163774877527a0b10674bbec3d50b37c0062c75922f01300;

    function _getStorage() private pure returns (BatchExecutorStorage storage $) {
        bytes32 slot = STORAGE_SLOT;
        assembly {
            $.slot := slot
        }
    }

    /// @notice Returns the current nonce for the given account.
    function nonces(
        address account
    ) public view returns (uint256) {
        return _getStorage().nonces[account];
    }

    // ============================================================================
    //                               Errors
    // ============================================================================

    error BatchExecutor__Expired();
    error BatchExecutor__InvalidSignature();
    error BatchExecutor__CallFailed(uint256 index, bytes reason);

    // ============================================================================
    //                             Constructor
    // ============================================================================

    constructor() {
        EXECUTOR_ADDRESS = address(this);
    }

    // ============================================================================
    //                          External Functions
    // ============================================================================

    /// @notice Execute a batch of calls authorized by the delegated EOA.
    ///         In 7702 context address(this) is the EOA, so all calls originate from it.
    ///         Can be submitted by anyone — authorization is enforced by the signature.
    /// @param calls       Ordered list of calls to execute.
    /// @param expectedNonce Must equal the EOA's current nonce.
    /// @param deadline    Unix timestamp after which the signature is invalid.
    /// @param signature   ECDSA signature by the EOA over the batch digest.
    function executeBatch(
        Call[] calldata calls,
        uint256 expectedNonce,
        uint256 deadline,
        bytes calldata signature
    ) external payable {
        require(block.timestamp <= deadline, BatchExecutor__Expired());

        address account = address(this); // delegated EOA in 7702 context

        BatchExecutorStorage storage s = _getStorage();
        require(s.nonces[account] == expectedNonce, BatchExecutor__InvalidSignature());
        s.nonces[account] = expectedNonce + 1;

        bytes32 digest = _computeDigest(account, calls, expectedNonce, deadline);
        address signer = digest.toEthSignedMessageHash().recover(signature);

        require(signer == account, BatchExecutor__InvalidSignature());

        for (uint256 i = 0; i < calls.length; i++) {
            (bool ok, bytes memory ret) = calls[i].target.call{value: calls[i].value}(calls[i].data);
            require(ok, BatchExecutor__CallFailed(i, ret));
        }
    }

    /// @notice Computes the digest the EOA must sign for a given batch.
    ///         Can be called on either the template address or the delegated EOA address —
    ///         the result is identical because EXECUTOR_ADDRESS is immutable.
    /// @param account  The EOA that will authorize the batch.
    /// @param calls    The calls to authorize.
    /// @param nonce    The EOA's current nonce.
    /// @param deadline Expiry timestamp.
    /// @return digest EIP-191 hash the EOA must sign (`toEthSignedMessageHash` + `recover`).
    function computeDigest(
        address account,
        Call[] calldata calls,
        uint256 nonce,
        uint256 deadline
    ) external view returns (bytes32) {
        return _computeDigest(account, calls, nonce, deadline);
    }

    // ============================================================================
    //                          Internal Functions
    // ============================================================================

    function _computeDigest(
        address account,
        Call[] calldata calls,
        uint256 nonce,
        uint256 deadline
    ) internal view returns (bytes32 digest) {
        bytes32 callsHash = keccak256(_encodeCalls(calls));
        address executor = EXECUTOR_ADDRESS; // real template address (from immutable, not address(this))

        // Packed layout (182 bytes):
        //   [  0.. 13] "BatchExecutor:" (14 bytes)
        //   [ 14.. 45] chainid          (32 bytes)
        //   [ 46.. 65] executor         (20 bytes)
        //   [ 66.. 85] account          (20 bytes)
        //   [ 86..117] nonce            (32 bytes)
        //   [118..149] deadline         (32 bytes)
        //   [150..181] callsHash        (32 bytes)
        assembly {
            let ptr := mload(0x40)
            mstore(ptr, "BatchExecutor:")
            mstore(add(ptr, 14), chainid())
            mstore(add(ptr, 46), shl(96, executor))
            mstore(add(ptr, 66), shl(96, account))
            mstore(add(ptr, 86), nonce)
            mstore(add(ptr, 118), deadline)
            mstore(add(ptr, 150), callsHash)
            digest := keccak256(ptr, 182)
        }
    }

    /// @dev Encodes each call as (target, value, keccak256(data)) to avoid
    ///      variable-length ambiguity from raw bytes concatenation.
    /// @param calls Calls to concatenate into the digest input.
    /// @return out ABI-encoded concatenation of per-call (target, value, keccak256(data)) chunks.
    function _encodeCalls(
        Call[] calldata calls
    ) internal pure returns (bytes memory out) {
        for (uint256 i = 0; i < calls.length; i++) {
            out = bytes.concat(out, abi.encode(calls[i].target, calls[i].value, keccak256(calls[i].data)));
        }
    }
}
