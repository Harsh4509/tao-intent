// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";

import {ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {IWstAlpha} from "../../src/interfaces/external/IWstAlpha.sol";
import {IWstAlphaRegistry} from "../../src/interfaces/external/IWstAlphaRegistry.sol";
import {IWstTao} from "../../src/interfaces/external/IWstTao.sol";
import {MockStakingPrecompile} from "./MockStakingPrecompile.sol";

/// @notice 1 unit per RAO of value sent. Refunds sub-RAO dust to the caller.
contract MockWstTao is ERC20Mock, IWstTao {
    uint256 public depositCalls;
    uint256 public redeemCalls;
    /// @dev Added to the returned unit count after the real mint, so tests can lie about `units`.
    uint256 public extraUnitsReported;
    /// @dev Extra token wei minted on top of `units * 1e9` (sub-unit dust for fee-reporting tests).
    uint256 public extraWeiMinted;

    function setExtraUnitsReported(
        uint256 next
    ) external {
        extraUnitsReported = next;
    }

    function setExtraWeiMinted(
        uint256 next
    ) external {
        extraWeiMinted = next;
    }

    function deposit(
        address receiver,
        uint256 minUnitsOut
    ) external payable returns (uint256 units, uint256 stakeAdded) {
        depositCalls += 1;
        units = msg.value / 1e9;
        require(units >= minUnitsOut, "min units");
        _refundDust();
        stakeAdded = units;
        _mint(receiver, units * 1e9 + extraWeiMinted);
        units += extraUnitsReported;
    }

    function redeem(
        uint256 units,
        address receiver,
        uint256 minStakeToUnstake,
        uint256 minTaoOut
    ) external returns (uint256 taoOut, uint256 stakeUnstaked) {
        redeemCalls += 1;
        stakeUnstaked = units;
        require(stakeUnstaked >= minStakeToUnstake, "min stake");
        taoOut = units * 1e9;
        require(taoOut >= minTaoOut, "min tao");
        _burn(msg.sender, taoOut);
        (bool ok,) = receiver.call{value: taoOut}("");
        require(ok, "tao");
    }

    function _refundDust() private {
        uint256 dust = msg.value % 1e9;
        if (dust != 0) {
            (bool ok,) = msg.sender.call{value: dust}("");
            require(ok, "dust");
        }
    }
}

/// @notice In-kind alpha is 1:1 with units. TAO routes use 1 unit per RAO and refund sub-RAO dust.
contract MockWstAlpha is ERC20Mock, IWstAlpha {
    bool public taoRecoveryMode;
    bytes32 public hotkey;
    uint256 public i_netuid;

    uint256 public depositCalls;
    uint256 public depositFromTaoCalls;
    uint256 public redeemCalls;
    uint256 public redeemToTaoCalls;
    /// @dev Stake credited on redeem. Zero credits `units`.
    uint256 public redeemAlphaCredit;

    function setRedeemAlphaCredit(
        uint256 next
    ) external {
        redeemAlphaCredit = next;
    }

    function setTaoRecoveryMode(
        bool next
    ) external {
        taoRecoveryMode = next;
    }

    function setHotkey(
        bytes32 next
    ) external {
        hotkey = next;
    }

    function setNetuid(
        uint256 next
    ) external {
        i_netuid = next;
    }

    function deposit(
        uint256 alphaAmount,
        address receiver,
        uint256 minUnitsOut
    ) external returns (uint256 units, uint256 alphaAdded) {
        depositCalls += 1;
        require(alphaAmount >= minUnitsOut, "min units");
        units = alphaAmount;
        alphaAdded = alphaAmount;
        _mint(receiver, units * 1e9);
    }

    function depositFromTao(
        address receiver,
        uint256 minAlphaOut,
        uint256 minUnitsOut
    ) external payable returns (uint256 units, uint256 alphaAdded) {
        depositFromTaoCalls += 1;
        units = msg.value / 1e9;
        require(units >= minAlphaOut && units >= minUnitsOut, "min");
        uint256 dust = msg.value % 1e9;
        if (dust != 0) {
            (bool ok,) = msg.sender.call{value: dust}("");
            require(ok, "dust");
        }
        alphaAdded = units;
        _mint(receiver, units * 1e9);
    }

    function redeem(
        uint256 units,
        bytes32 receiverColdkey,
        uint256 minAlphaOut
    ) external returns (uint256 alphaOut) {
        redeemCalls += 1;
        _burn(msg.sender, units * 1e9);
        alphaOut = units;
        require(alphaOut >= minAlphaOut, "min alpha");
        uint256 credited = redeemAlphaCredit == 0 ? alphaOut : redeemAlphaCredit;
        MockStakingPrecompile(payable(ISTAKING_ADDRESS)).creditStake(hotkey, receiverColdkey, i_netuid, credited);
    }

    function redeemToTao(
        uint256 units,
        address receiver,
        uint256 minTaoOut
    ) external returns (uint256 taoOut, uint256 alphaUnstaked) {
        redeemToTaoCalls += 1;
        _burn(msg.sender, units * 1e9);
        taoOut = units * 1e9;
        alphaUnstaked = units;
        require(taoOut >= minTaoOut, "min tao");
        (bool ok,) = receiver.call{value: taoOut}("");
        require(ok, "tao");
    }
}

contract MockWstAlphaRegistry is IWstAlphaRegistry {
    mapping(uint256 netuid => address vault) public vaults;

    function setVault(
        uint256 netuid,
        address vault
    ) external {
        vaults[netuid] = vault;
    }

    function vaultFor(
        uint256 netuid
    ) external view returns (address) {
        return vaults[netuid];
    }

    function netuidFor(
        address
    ) external pure returns (uint256) {
        return 0;
    }
}
