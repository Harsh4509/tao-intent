// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {IStakingPrecompile, ISTAKING_ADDRESS} from "../interfaces/external/IStakingPrecompile.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../interfaces/external/IAddressMappingPrecompile.sol";
import {
    ISubtensorBalanceTransfer,
    ISUBTENSOR_BALANCE_TRANSFER_ADDRESS
} from "../interfaces/external/ISubtensorBalanceTransfer.sol";

/// @title SubtensorStakingLib
/// @notice Shared Bittensor staking precompile helpers for TaoFullSettler and TaoAlphaSwap.
library SubtensorStakingLib {
    error SubtensorStakingLib__InvalidAmount();
    error SubtensorStakingLib__InvalidRecipient();
    error SubtensorStakingLib__LowerThanExpectedTaoAfterUnstake();

    function callPrecompile(
        address precompileAddress,
        bytes memory data,
        uint256 value
    ) internal returns (bytes memory returnData) {
        bool success;
        (success, returnData) = precompileAddress.call{value: value}(data);
        if (!success) {
            assembly {
                revert(add(returnData, 32), mload(returnData))
            }
        }
    }

    function mappedColdkey(
        address evmAddress
    ) internal returns (bytes32) {
        bytes memory ret = callPrecompile(
            IADDRESS_MAPPING_ADDRESS,
            abi.encodeWithSelector(IAddressMappingPrecompile.addressMapping.selector, evmAddress),
            0
        );
        return abi.decode(ret, (bytes32));
    }

    function getStake(
        bytes32 hotkey,
        bytes32 coldkey,
        uint256 netuid
    ) internal returns (uint256) {
        bytes memory ret = callPrecompile(
            ISTAKING_ADDRESS, abi.encodeWithSelector(IStakingPrecompile.getStake.selector, hotkey, coldkey, netuid), 0
        );
        return abi.decode(ret, (uint256));
    }

    function removeStakeFrom(
        address holder,
        address staker,
        bytes32 hotkey,
        uint256 netuid,
        uint256 alphaAmount
    ) internal {
        callPrecompile(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStakeFrom.selector, staker, holder, hotkey, netuid, netuid, alphaAmount
            ),
            0
        );

        callPrecompile(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.removeStake.selector, hotkey, alphaAmount, netuid),
            0
        );
    }

    /// @dev Unstakes alpha from `staker` into `holder`, returning native wei credited by this unstake only.
    function unstakeAndMeasureProceeds(
        address holder,
        address staker,
        bytes32 hotkey,
        uint256 netuid,
        uint256 alphaAmount,
        uint256 minNativeWei
    ) internal returns (uint256 produced) {
        uint256 nativeBefore = address(holder).balance;
        removeStakeFrom(holder, staker, hotkey, netuid, alphaAmount);
        produced = address(holder).balance - nativeBefore;
        require(produced >= minNativeWei, SubtensorStakingLib__LowerThanExpectedTaoAfterUnstake());
    }

    function addStakeOnBehalf(
        address holder,
        bytes32 delegatorHotkey,
        uint32 netuid,
        bytes32 recipientColdkey,
        uint256 receivedNativeWei,
        uint256 minAlphaOut
    ) internal returns (uint256 alphaReceived) {
        require(recipientColdkey != bytes32(0), SubtensorStakingLib__InvalidRecipient());
        bytes32 selfColdKey = mappedColdkey(holder);

        uint256 stakeRao = receivedNativeWei / 1e9;
        require(stakeRao > 0, SubtensorStakingLib__InvalidAmount());

        uint256 alphaBefore = getStake(delegatorHotkey, selfColdKey, netuid);

        callPrecompile(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(IStakingPrecompile.addStake.selector, delegatorHotkey, stakeRao, netuid),
            0
        );

        uint256 alphaAfter = getStake(delegatorHotkey, selfColdKey, netuid);
        require(alphaAfter >= alphaBefore + minAlphaOut, SubtensorStakingLib__InvalidAmount());
        alphaReceived = alphaAfter - alphaBefore;

        callPrecompile(
            ISTAKING_ADDRESS,
            abi.encodeWithSelector(
                IStakingPrecompile.transferStake.selector,
                recipientColdkey,
                delegatorHotkey,
                netuid,
                netuid,
                alphaReceived
            ),
            0
        );
    }

    /// @dev Sends native TAO from `holder` to a Substrate coldkey free balance via the balance-transfer precompile.
    function transferTaoToSubstrate(
        bytes32 recipientColdkey,
        uint256 amount
    ) internal {
        require(recipientColdkey != bytes32(0), SubtensorStakingLib__InvalidRecipient());
        callPrecompile(
            ISUBTENSOR_BALANCE_TRANSFER_ADDRESS,
            abi.encodeWithSelector(ISubtensorBalanceTransfer.transfer.selector, recipientColdkey),
            amount
        );
    }
}
