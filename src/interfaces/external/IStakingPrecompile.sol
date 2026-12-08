// SPDX-License-Identifier: GPL-3.0-or-later
pragma solidity ^0.8.0;

// Subset of opentensor/subtensor stakingV2 precompile used by this repo.
// Full interface: https://github.com/opentensor/subtensor/blob/main/precompiles/src/solidity/stakingV2.sol

address constant ISTAKING_ADDRESS = 0x0000000000000000000000000000000000000805;

/// @title IStakingPrecompile
/// @notice Bittensor staking precompile (stakingV2) on Subtensor EVM.
interface IStakingPrecompile {
    /**
     * @dev Adds a subtensor stake `amount` associated with the `hotkey`.
     *
     * This function allows external accounts and contracts to stake TAO into the subtensor pallet,
     * which effectively calls `add_stake` on the subtensor pallet with specified hotkey as a parameter
     * and coldkey being the hashed address mapping of H160 sender address to Substrate ss58 address as
     * implemented in Frontier HashedAddressMapping:
     * https://github.com/polkadot-evm/frontier/blob/2e219e17a526125da003e64ef22ec037917083fa/frame/evm/src/lib.rs#L739
     *
     * @param hotkey The hotkey public key (32 bytes).
     * @param amount The amount to stake in rao.
     * @param netuid The subnet to stake to (uint256).
     *
     * Requirements:
     * - `hotkey` must be a valid hotkey registered on the network, ensuring that the stake is
     *   correctly attributed.
     */
    function addStake(
        bytes32 hotkey,
        uint256 amount,
        uint256 netuid
    ) external payable;

    /**
     * @dev Removes a subtensor stake `amount` from the specified `hotkey`.
     *
     * This function allows external accounts and contracts to unstake TAO from the subtensor pallet,
     * which effectively calls `remove_stake` on the subtensor pallet with specified hotkey as a parameter
     * and coldkey being the hashed address mapping of H160 sender address to Substrate ss58 address as
     * implemented in Frontier HashedAddressMapping:
     * https://github.com/polkadot-evm/frontier/blob/2e219e17a526125da003e64ef22ec037917083fa/frame/evm/src/lib.rs#L739
     *
     * @param hotkey The hotkey public key (32 bytes).
     * @param amount The amount to unstake in alpha.
     * @param netuid The subnet to stake to (uint256).
     *
     * Requirements:
     * - `hotkey` must be a valid hotkey registered on the network, ensuring that the stake is
     *   correctly attributed.
     * - The existing stake amount must be not lower than specified amount
     */
    function removeStake(
        bytes32 hotkey,
        uint256 amount,
        uint256 netuid
    ) external payable;

    /**
     * @dev Transfer a subtensor stake `amount` associated with the transaction signer to a different coldkey
     * `destination_coldkey`.
     *
     * This function allows external accounts and contracts to transfer staked TAO to another coldkey,
     * which effectively calls `transfer_stake` on the subtensor pallet with specified destination
     * coldkey as a parameter being the hashed address mapping of H160 sender address to Substrate ss58
     * address as implemented in Frontier HashedAddressMapping:
     * https://github.com/polkadot-evm/frontier/blob/2e219e17a526125da003e64ef22ec037917083fa/frame/evm/src/lib.rs#L739
     *
     * @param destination_coldkey The destination coldkey public key (32 bytes).
     * @param hotkey The hotkey public key (32 bytes).
     * @param origin_netuid The subnet to move stake from (uint256).
     * @param destination_netuid The subnet to move stake to (uint256).
     * @param amount The amount to move in rao.
     *
     * Requirements:
     * - `origin_hotkey` and `destination_hotkey` must be valid hotkeys registered on the network, ensuring
     * that the stake is correctly attributed.
     */
    function transferStake(
        bytes32 destination_coldkey,
        bytes32 hotkey,
        uint256 origin_netuid,
        uint256 destination_netuid,
        uint256 amount
    ) external payable;

    /// @dev Moves the caller's stake between hotkeys. The alpha amount is unchanged when both netuids match.
    function moveStake(
        bytes32 origin_hotkey,
        bytes32 destination_hotkey,
        uint256 origin_netuid,
        uint256 destination_netuid,
        uint256 amount
    ) external payable;

    /**
     * @dev Returns the stake amount associated with the specified `hotkey` and `coldkey`.
     *
     * This function retrieves the current stake amount linked to a specific hotkey and coldkey pair.
     * It is a view function, meaning it does not modify the state of the contract and is free to call.
     *
     * @param hotkey The hotkey public key (32 bytes).
     * @param coldkey The coldkey public key (32 bytes).
     * @param netuid The subnet the stake is on (uint256).
     * @return The current stake amount in uint256 format.
     */
    function getStake(
        bytes32 hotkey,
        bytes32 coldkey,
        uint256 netuid
    ) external view returns (uint256);

    /**
     * @notice Returns whether `hotkey` has an Owner coldkey and that coldkey when it does.
     * @param hotkey The hotkey public key (32 bytes).
     * @return exists True when the hotkey is registered with an Owner.
     * @return owner Owner coldkey when `exists` is true.
     */
    function getHotkeyOwner(
        bytes32 hotkey
    ) external view returns (bool exists, bytes32 owner);

    /**
     * @dev Set how much the caller approves the spender to use the provided amount of subnet tokens
     * on its behalf in a later call.
     *
     * This is similar to ERC20 approve, and then allows smart contract to transfer with permission from
     * other accounts during their execution. They can then act as escrows while knowing from whom
     * the funds comes from, which is not possible if the spender called `transfer` towards the contract
     * (no callback).
     *
     * @param spenderAddress Address allowed to spend funds from the caller.
     * @param netuid The approved subnet token.
     * @param absoluteAmount New approval amount, will overwrite previous value.
     */
    function approve(
        address spenderAddress,
        uint256 netuid,
        uint256 absoluteAmount
    ) external;

    /**
     * @dev Get how much the source allows the spender to use their subnet tokens
     *
     * @param sourceAddress Address of the source making the allowance.
     * @param spenderAddress Address allowed to spend funds from the source.
     * @param netuid The approved subnet token.
     */
    function allowance(
        address sourceAddress,
        address spenderAddress,
        uint256 netuid
    ) external view returns (uint256);

    /**
     * @dev Transfer a subtensor stake `amount` associated with the `sourceAddress` to a different
     * destination address. The `sourceAddress` must have approved beforehand the transaction signer
     * (spender) to spend at least the `amount` (allowance). The allowance towards that spender will be
     * decreased by this amount.
     *
     * This function allows external accounts and contracts to transfer staked TAO to another EVM
     * address, which effectively calls `transfer_stake` on the subtensor pallet. Both the source and
     * destination EVM addresses are converted to their Substrate ss58 representation using Frontier
     * HashedAddressMapping:
     * https://github.com/polkadot-evm/frontier/blob/2e219e17a526125da003e64ef22ec037917083fa/frame/evm/src/lib.rs#L739
     *
     * @param sourceAddress The source address (20 bytes).
     * @param destinationAddress The destination EVM address (20 bytes).
     * @param hotkey The hotkey public key (32 bytes).
     * @param originNetuid The subnet to move stake from (uint256).
     * @param destinationNetuid The subnet to move stake to (uint256).
     * @param amount The amount to move in rao.
     *
     * Requirements:
     * - `origin_hotkey` and `destination_hotkey` must be valid hotkeys registered on the network, ensuring
     * that the stake is correctly attributed.
     */
    function transferStakeFrom(
        address sourceAddress,
        address destinationAddress,
        bytes32 hotkey,
        uint256 originNetuid,
        uint256 destinationNetuid,
        uint256 amount
    ) external;
}
