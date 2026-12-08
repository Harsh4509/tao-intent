// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Vm} from "forge-std/Vm.sol";

import {IGammaPrecompile} from "../../src/interfaces/external/IGammaPrecompile.sol";
import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {MockStakingPrecompile} from "../utils/MockStakingPrecompile.sol";

/// @notice Test double for `IGammaPrecompile`. Etch it at `IGAMMA_PRECOMPILE`.
/// @dev `credit == type(uint64).max` credits the requested mint amount. Any other value is the
///      credit (including a shortfall the caller then rejects). `forcedOwner` attributes the
///      destination deposit to someone else on transfer (and makes transfer revert if the deposit
///      already exists under another owner). TAO mint debits with a 500-rao existential floor
///      (Preservation::Preserve). Stake mint burns via MockStaking; `stakeBurnDelta` adjusts ±1.
contract MockGammaPrecompile is IGammaPrecompile {
    error GammaDisabled();
    error TaoUsdPriceUnavailable();
    error InsufficientGamma();
    error InvalidAmount();
    error DepositOwnerMismatch();

    /// @dev 500 rao existential deposit in wei (1 rao = 1e9 wei).
    uint256 public constant EXISTENTIAL_DEPOSIT_WEI = 500 * 1e9;

    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    bool public disabled;
    bool public stale;
    /// @dev When true, mintGamma does not debit msg.sender wei (for under-debit success tests).
    bool public skipNativeDebit;
    /// @dev When true, mintGamma debits one wei more than requested (DebitMismatch / over-debit).
    bool public forceOverDebit;
    /// @dev When true, mintGammaWithStake does not burn stake (for DebitMismatch tests).
    bool public skipStakeBurn;
    /// @dev Added to the burned stake amount (e.g. -1 or +1 for share-pool rounding tests).
    int256 public stakeBurnDelta;
    /// @dev If non-zero, transferGamma moves this amount instead of `amount` (TransferMismatch).
    uint64 public transferAmountOverride;
    uint64 public credit = type(uint64).max;
    bytes32 public forcedOwner;
    uint256 public mintCalls;
    /// @dev Gamma credited by the last mint (the precompile itself returns nothing).
    uint64 public lastCredited;
    uint256 public transferCalls;
    bytes32 public lastMintHotkey;
    bytes32 public lastTransferOriginHotkey;

    mapping(uint16 netuid => mapping(bytes32 coldkey => uint64)) public freeBalance;
    mapping(uint16 netuid => mapping(bytes32 hotkey => uint64)) public bal;
    mapping(uint16 netuid => mapping(bytes32 hotkey => bytes32)) public ownerOf;
    mapping(uint16 netuid => mapping(bytes32 hotkey => bool)) public depositExists;
    mapping(uint16 netuid => mapping(bytes32 hotkey => bool)) public depositHasCap;
    mapping(uint16 netuid => mapping(bytes32 hotkey => uint64)) public depositCap;
    mapping(uint16 netuid => mapping(bytes32 coldkey => bytes32[])) internal _hotkeysOf;
    mapping(uint16 netuid => mapping(bytes32 service => mapping(bytes32 hotkey => uint64))) public spent;
    mapping(uint16 netuid => mapping(bytes32 hotkey => string)) public serviceUrl;
    mapping(uint16 netuid => mapping(bytes32 hotkey => bool)) public serviceExists;

    function setDisabled(
        bool value
    ) external {
        disabled = value;
    }

    function setStale(
        bool value
    ) external {
        stale = value;
    }

    function setCredit(
        uint64 value
    ) external {
        credit = value;
    }

    function setForcedOwner(
        bytes32 value
    ) external {
        forcedOwner = value;
    }

    function setSkipNativeDebit(
        bool value
    ) external {
        skipNativeDebit = value;
    }

    function setForceOverDebit(
        bool value
    ) external {
        forceOverDebit = value;
    }

    function setSkipStakeBurn(
        bool value
    ) external {
        skipStakeBurn = value;
    }

    function setStakeBurnDelta(
        int256 value
    ) external {
        stakeBurnDelta = value;
    }

    function setTransferAmountOverride(
        uint64 value
    ) external {
        transferAmountOverride = value;
    }

    /// @dev Test helper: seed a deposit without going through mint/transfer.
    function seedDeposit(
        uint16 netuid,
        bytes32 hotkey,
        bytes32 coldkey,
        uint64 amount
    ) external {
        _openOrCreditDeposit(netuid, hotkey, coldkey, amount, false, 0);
    }

    function mintGamma(
        bytes32 hotkey,
        uint16 netuid,
        uint64 amount,
        uint64 minAmountOut,
        bool hasDailySpendCap,
        uint64 dailySpendCap
    ) external {
        _gate();
        mintCalls += 1;
        lastMintHotkey = hotkey;
        uint64 credited = credit == type(uint64).max ? amount : credit;
        lastCredited = credited;
        if (credited < minAmountOut) revert InvalidAmount();
        if (!skipNativeDebit) {
            uint256 requested = uint256(amount) * 1e9;
            uint256 senderWei = msg.sender.balance;
            uint256 maxDebit = senderWei > EXISTENTIAL_DEPOSIT_WEI ? senderWei - EXISTENTIAL_DEPOSIT_WEI : 0;
            uint256 debitWei = requested < maxDebit ? requested : maxDebit;
            if (forceOverDebit) {
                debitWei = requested + 1;
            }
            if (debitWei > senderWei) revert InvalidAmount();
            VM.deal(msg.sender, senderWei - debitWei);
        }
        bytes32 selfColdkey = _selfColdkey();
        _openOrCreditDeposit(netuid, hotkey, selfColdkey, credited, hasDailySpendCap, dailySpendCap);
    }

    function mintGammaWithStake(
        bytes32 originHotkey,
        bytes32 destinationHotkey,
        uint16 netuid,
        uint64 alphaAmount,
        uint64 minAmountOut,
        bool hasDailySpendCap,
        uint64 dailySpendCap
    ) external {
        _gate();
        mintCalls += 1;
        lastMintHotkey = destinationHotkey;
        uint64 credited = credit == type(uint64).max ? alphaAmount : credit;
        lastCredited = credited;
        if (credited < minAmountOut) revert InvalidAmount();
        bytes32 selfColdkey = _selfColdkey();
        if (!skipStakeBurn) {
            uint256 burn = uint256(int256(uint256(alphaAmount)) + stakeBurnDelta);
            MockStakingPrecompile(payable(ISTAKING_ADDRESS)).burnStake(originHotkey, selfColdkey, uint256(netuid), burn);
        }
        _openOrCreditDeposit(netuid, destinationHotkey, selfColdkey, credited, hasDailySpendCap, dailySpendCap);
    }

    function moveGamma(
        bytes32 originHotkey,
        bytes32 destinationHotkey,
        uint16 netuid,
        uint64 amount
    ) external {
        bytes32 selfColdkey = _selfColdkey();
        require(depositExists[netuid][originHotkey], InsufficientGamma());
        require(ownerOf[netuid][originHotkey] == selfColdkey, InsufficientGamma());
        uint64 available = bal[netuid][originHotkey];
        uint64 moved = amount > available ? available : amount;
        bal[netuid][originHotkey] = available - moved;
        if (bal[netuid][originHotkey] == 0) _closeDeposit(netuid, originHotkey, selfColdkey);
        _openOrCreditDeposit(netuid, destinationHotkey, selfColdkey, moved, false, 0);
    }

    function closeGammaDeposit(
        bytes32 hotkey,
        uint16 netuid
    ) external {
        bytes32 selfColdkey = _selfColdkey();
        require(depositExists[netuid][hotkey], InsufficientGamma());
        require(ownerOf[netuid][hotkey] == selfColdkey, InsufficientGamma());
        require(bal[netuid][hotkey] == 0, InvalidAmount());
        _closeDeposit(netuid, hotkey, selfColdkey);
    }

    function setGammaDepositDailySpendCap(
        bytes32 hotkey,
        uint16 netuid,
        bool hasDailySpendCap,
        uint64 dailySpendCap
    ) external {
        bytes32 selfColdkey = _selfColdkey();
        require(depositExists[netuid][hotkey], InsufficientGamma());
        require(ownerOf[netuid][hotkey] == selfColdkey, InsufficientGamma());
        depositHasCap[netuid][hotkey] = hasDailySpendCap;
        depositCap[netuid][hotkey] = hasDailySpendCap ? dailySpendCap : 0;
    }

    function spendGamma(
        bytes32 service,
        uint16 netuid,
        uint64 amount
    ) external {
        bytes32 hotkey = bytes32(uint256(uint160(msg.sender)));
        require(depositExists[netuid][hotkey], InsufficientGamma());
        require(bal[netuid][hotkey] >= amount, InsufficientGamma());
        bal[netuid][hotkey] -= amount;
        spent[netuid][service][hotkey] += amount;
    }

    function depositGamma(
        bytes32 hotkey,
        uint16 netuid,
        uint64 amount,
        bool hasDailySpendCap,
        uint64 dailySpendCap
    ) external {
        bytes32 selfColdkey = _selfColdkey();
        uint64 available = freeBalance[netuid][selfColdkey];
        uint64 moved = amount > available ? available : amount;
        freeBalance[netuid][selfColdkey] = available - moved;
        _openOrCreditDeposit(netuid, hotkey, selfColdkey, moved, hasDailySpendCap, dailySpendCap);
    }

    function withdrawGamma(
        bytes32 hotkey,
        uint16 netuid,
        uint64 amount
    ) external {
        bytes32 selfColdkey = _selfColdkey();
        require(depositExists[netuid][hotkey], InsufficientGamma());
        require(ownerOf[netuid][hotkey] == selfColdkey, InsufficientGamma());
        uint64 available = bal[netuid][hotkey];
        uint64 moved = amount > available ? available : amount;
        bal[netuid][hotkey] = available - moved;
        freeBalance[netuid][selfColdkey] += moved;
        if (bal[netuid][hotkey] == 0) _closeDeposit(netuid, hotkey, selfColdkey);
    }

    function transferGamma(
        bytes32 destinationColdkey,
        bool hasOriginHotkey,
        bytes32 originHotkey,
        bool hasDestinationHotkey,
        bytes32 destinationHotkey,
        uint16 netuid,
        uint64 amount
    ) external {
        transferCalls += 1;
        lastTransferOriginHotkey = hasOriginHotkey ? originHotkey : bytes32(0);
        bytes32 selfColdkey = _selfColdkey();
        uint64 moved = transferAmountOverride == 0 ? amount : transferAmountOverride;
        if (hasOriginHotkey) {
            require(depositExists[netuid][originHotkey], InsufficientGamma());
            require(ownerOf[netuid][originHotkey] == selfColdkey, InsufficientGamma());
            require(bal[netuid][originHotkey] >= amount, InsufficientGamma());
            bal[netuid][originHotkey] -= amount;
            if (bal[netuid][originHotkey] == 0) _closeDeposit(netuid, originHotkey, selfColdkey);
        } else {
            require(freeBalance[netuid][selfColdkey] >= amount, InsufficientGamma());
            freeBalance[netuid][selfColdkey] -= amount;
        }

        bytes32 who = forcedOwner == bytes32(0) ? destinationColdkey : forcedOwner;
        if (hasDestinationHotkey) {
            if (depositExists[netuid][destinationHotkey] && ownerOf[netuid][destinationHotkey] != who) {
                revert DepositOwnerMismatch();
            }
            _openOrCreditDeposit(netuid, destinationHotkey, who, moved, false, 0);
        } else {
            freeBalance[netuid][who] += moved;
        }
    }

    function setService(
        uint16 netuid,
        bytes32 hotkey,
        string calldata url
    ) external {
        if (bytes(url).length == 0) {
            serviceExists[netuid][hotkey] = false;
            delete serviceUrl[netuid][hotkey];
            return;
        }
        serviceExists[netuid][hotkey] = true;
        serviceUrl[netuid][hotkey] = url;
    }

    function getGammaDeposit(
        uint16 netuid,
        bytes32 hotkey
    )
        external
        view
        returns (
            bool exists,
            bytes32 coldkey,
            uint64 balance,
            bool hasDailySpendCap,
            uint64 dailySpendCap,
            uint64 spendable
        )
    {
        exists = depositExists[netuid][hotkey];
        coldkey = ownerOf[netuid][hotkey];
        balance = bal[netuid][hotkey];
        hasDailySpendCap = depositHasCap[netuid][hotkey];
        dailySpendCap = depositCap[netuid][hotkey];
        spendable = hasDailySpendCap ? (balance < dailySpendCap ? balance : dailySpendCap) : balance;
    }

    function getGammaDepositHotkeys(
        uint16 netuid,
        bytes32 coldkey
    ) external view returns (bytes32[] memory) {
        return _hotkeysOf[netuid][coldkey];
    }

    function getGammaBalance(
        uint16 netuid,
        bytes32 coldkey
    ) external view returns (uint64) {
        return freeBalance[netuid][coldkey];
    }

    function getService(
        uint16 netuid,
        bytes32 hotkey
    ) external view returns (bool exists, bytes memory url) {
        exists = serviceExists[netuid][hotkey];
        url = bytes(serviceUrl[netuid][hotkey]);
    }

    function getGammaSpent(
        uint16 netuid,
        bytes32 service,
        bytes32 hotkey
    ) external view returns (uint64) {
        return spent[netuid][service][hotkey];
    }

    function getGammaEnabled() external view returns (bool) {
        return !disabled;
    }

    function simMintGamma(
        uint16,
        uint64 amount
    ) external view returns (uint64 alpha, uint64 value, uint64 gamma) {
        _gate();
        alpha = amount;
        value = amount;
        gamma = credit == type(uint64).max ? amount : credit;
    }

    function simMintGammaWithStake(
        uint16,
        uint64 alphaAmount
    ) external view returns (uint64 alpha, uint64 value, uint64 gamma) {
        _gate();
        alpha = alphaAmount;
        value = alphaAmount;
        gamma = credit == type(uint64).max ? alphaAmount : credit;
    }

    function _gate() private view {
        if (disabled) revert GammaDisabled();
        if (stale) revert TaoUsdPriceUnavailable();
    }

    function _selfColdkey() private view returns (bytes32) {
        return IAddressMappingPrecompile(IADDRESS_MAPPING_ADDRESS).addressMapping(msg.sender);
    }

    function _closeDeposit(
        uint16 netuid,
        bytes32 hotkey,
        bytes32 coldkey
    ) private {
        depositExists[netuid][hotkey] = false;
        delete ownerOf[netuid][hotkey];
        delete depositHasCap[netuid][hotkey];
        delete depositCap[netuid][hotkey];
        bytes32[] storage keys = _hotkeysOf[netuid][coldkey];
        for (uint256 i = 0; i < keys.length; ++i) {
            if (keys[i] == hotkey) {
                keys[i] = keys[keys.length - 1];
                keys.pop();
                break;
            }
        }
    }

    function _openOrCreditDeposit(
        uint16 netuid,
        bytes32 hotkey,
        bytes32 coldkey,
        uint64 amount,
        bool hasCap,
        uint64 cap
    ) private {
        if (!depositExists[netuid][hotkey]) {
            depositExists[netuid][hotkey] = true;
            ownerOf[netuid][hotkey] = coldkey;
            depositHasCap[netuid][hotkey] = hasCap;
            depositCap[netuid][hotkey] = hasCap ? cap : 0;
            _hotkeysOf[netuid][coldkey].push(hotkey);
        } else if (ownerOf[netuid][hotkey] != coldkey) {
            // Keep the existing owner; forced-owner tests rely on this for mismatch detection.
        }
        bal[netuid][hotkey] += amount;
    }
}
