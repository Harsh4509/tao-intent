// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Ownable} from "@openzeppelin/contracts/access/Ownable.sol";
import {Ownable2Step} from "@openzeppelin/contracts/access/Ownable2Step.sol";
import {ReentrancyGuard} from "@openzeppelin/contracts/utils/ReentrancyGuard.sol";

import {GammaMintLib} from "../libraries/GammaMintLib.sol";
import {GammaPoolHotkeyLib} from "../libraries/GammaPoolHotkeyLib.sol";

/// @dev Minimal surface so `setSettler` can verify the settler’s immutable points back here.
interface ITaoGammaHelperConsumer {
    function i_gammaHelper() external view returns (address);
}

/// @title TaoGammaMintHelper
/// @notice CALL helper for `TaoFullSettlerV2` TAO→gamma mint so the mint path is not inlined into the settler.
/// @dev Only the bound settler may mint. Value must equal `amountRao * 1e9`. No open `receive`.
///      Constructor derives `i_poolHotkey` and associates it via Neuron `0x804`, then verifies Owner
///      via staking `getHotkeyOwner` (deploy reverts if the key is not owned by this coldkey).
///
/// Deploy: helper(owner) → settler(..., helper) → owner `setSettler(settler)` → map helper on `0x80C`.
contract TaoGammaMintHelper is Ownable2Step, ReentrancyGuard {
    /// @notice Hotkey whose deposit holds transient minted gamma before `transferGamma`.
    /// @dev `keccak256(abi.encode(address(this), "gamma-pool"))`, associated at deploy.
    bytes32 public immutable i_poolHotkey; // solhint-disable-line immutable-vars-naming, -- matches existing i_* immutable style

    address public settler;

    error TaoGammaMintHelper__ZeroAddress();
    error TaoGammaMintHelper__OnlySettler();
    error TaoGammaMintHelper__SettlerAlreadySet();
    error TaoGammaMintHelper__InvalidSettler();
    error TaoGammaMintHelper__InvalidValue();
    error TaoGammaMintHelper__NativeTransferFailed();
    error TaoGammaMintHelper__InvalidCall();

    constructor(
        address owner_
    ) Ownable(owner_) {
        i_poolHotkey = GammaPoolHotkeyLib.deriveAndAssociate(address(this));
    }

    /// @notice Bind the settler once. Deploy helper → deploy settler(helper) → `setSettler(settler)`.
    /// @dev Requires `ITaoGammaHelperConsumer(settler_).i_gammaHelper() == address(this)`.
    function setSettler(
        address settler_
    ) external onlyOwner {
        require(settler_ != address(0), TaoGammaMintHelper__ZeroAddress());
        require(settler == address(0), TaoGammaMintHelper__SettlerAlreadySet());
        require(
            ITaoGammaHelperConsumer(settler_).i_gammaHelper() == address(this), TaoGammaMintHelper__InvalidSettler()
        );
        settler = settler_;
    }

    /// @notice Mint gamma with the attached TAO into `i_poolHotkey` and transfer into the user's deposit.
    /// @dev `msg.value` must equal `amountRao * 1e9`. Debit checks run in this contract via `GammaMintLib`.
    function mintTaoAndTransfer(
        uint16 netuid,
        uint64 amountRao,
        uint64 minOut,
        bytes32 depositHotkey,
        bytes32 recipientColdkey
    ) external payable nonReentrant returns (uint256 delta) {
        require(msg.sender == settler, TaoGammaMintHelper__OnlySettler());
        require(msg.value == uint256(amountRao) * 1e9, TaoGammaMintHelper__InvalidValue());
        delta =
            GammaMintLib.mintTaoAndTransfer(i_poolHotkey, netuid, amountRao, minOut, depositHotkey, recipientColdkey);
    }

    /// @notice Sweep stray native to `to`. Not used by reverted fills (atomic); for direct/forced ETH only.
    function recoverNative(
        address to
    ) external onlyOwner nonReentrant {
        require(to != address(0), TaoGammaMintHelper__ZeroAddress());
        uint256 balance = address(this).balance;
        (bool ok,) = to.call{value: balance}("");
        require(ok, TaoGammaMintHelper__NativeTransferFailed());
    }

    /// @notice Drain a gamma deposit this helper owns into `toColdkey`'s free balance (frees a deposit slot).
    /// @param hotkey Deposit hotkey to drain.
    /// @param netuid Subnet of the deposit.
    /// @param toColdkey Coldkey receiving the free balance.
    function sweepGammaDeposit(
        bytes32 hotkey,
        uint16 netuid,
        bytes32 toColdkey
    ) external onlyOwner nonReentrant {
        GammaMintLib.sweepDeposit(hotkey, netuid, toColdkey);
    }

    receive() external payable {
        revert TaoGammaMintHelper__InvalidCall();
    }

    fallback() external payable {
        revert TaoGammaMintHelper__InvalidCall();
    }
}
