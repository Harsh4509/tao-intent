// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {
    IAddressMappingPrecompile,
    IADDRESS_MAPPING_ADDRESS
} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";

/// @notice Test-only staking precompile mock used via vm.etch at 0x...0805.
/// @dev removeStake transfers a configurable native amount to msg.sender to emulate TAO release.
///      addStake credits alpha under the same Substrate coldkey `getStake` uses: `addressMapping(msg.sender)`.
contract MockStakingPrecompile {
    uint256 public removeStakeReleaseAmount;

    /// @dev Basis points of native `amount` credited as alpha on addStake (10000 = 1:1). Used to test
    ///      transferStake using measured alpha rather than raw TAO.
    uint256 public stakeCreditBps = 10_000;

    uint256 public addStakeCalls;
    uint256 public removeStakeCalls;

    mapping(bytes32 hotkey => mapping(bytes32 coldkey => mapping(uint256 netuid => uint256))) private _stakes;
    mapping(bytes32 hotkey => bytes32 coldkey) private _owners;

    receive() external payable {}

    /// @dev Mirrors Subtensor Owner for pool-hotkey association checks.
    function setHotkeyOwner(
        bytes32 hotkey,
        bytes32 coldkey
    ) external {
        _owners[hotkey] = coldkey;
    }

    function getHotkeyOwner(
        bytes32 hotkey
    ) external view returns (bool exists, bytes32 owner) {
        owner = _owners[hotkey];
        exists = owner != bytes32(0);
    }

    function setRemoveStakeReleaseAmount(
        uint256 amount
    ) external {
        removeStakeReleaseAmount = amount;
    }

    function setStakeCreditBps(
        uint256 bps
    ) external {
        stakeCreditBps = bps;
    }

    function getStake(
        bytes32 hotkey,
        bytes32 coldkey,
        uint256 netuid
    ) external view returns (uint256) {
        return _stakes[hotkey][coldkey][netuid];
    }

    function creditStake(
        bytes32 hotkey,
        bytes32 coldkey,
        uint256 netuid,
        uint256 amount
    ) external {
        _stakes[hotkey][coldkey][netuid] += amount;
    }

    /// @dev Used by MockGammaPrecompile to simulate burning stake on mintGammaWithStake.
    function burnStake(
        bytes32 hotkey,
        bytes32 coldkey,
        uint256 netuid,
        uint256 amount
    ) external {
        uint256 bal = _stakes[hotkey][coldkey][netuid];
        require(bal >= amount, "MockStaking: insufficient stake");
        _stakes[hotkey][coldkey][netuid] = bal - amount;
    }

    function addStake(
        bytes32 hotkey,
        uint256 amount,
        uint256 netuid
    ) external payable {
        addStakeCalls += 1;
        bytes32 coldkey = IAddressMappingPrecompile(IADDRESS_MAPPING_ADDRESS).addressMapping(msg.sender);
        uint256 alpha = (amount * stakeCreditBps) / 10_000;
        _stakes[hotkey][coldkey][netuid] += alpha;
    }

    function removeStake(
        bytes32,
        uint256,
        uint256
    ) external payable {
        removeStakeCalls += 1;
        // We need to do it this way because FullSettler reverts on receive when the sender is not the WETH contract.
        // This is not a problem in subtensot because the compile doesn't actually send any value to the contract, it changes the balance directly. So it's only needed for the test.
        if (removeStakeReleaseAmount != 0) {
            new ForceSend{value: removeStakeReleaseAmount}(payable(msg.sender));
        }
    }

    function approve(
        address,
        uint256,
        uint256
    ) external {}

    function transferStake(
        bytes32 destinationColdkey,
        bytes32 hotkey,
        uint256 netuid,
        uint256,
        uint256 amount
    ) external payable {
        bytes32 selfColdkey = IAddressMappingPrecompile(IADDRESS_MAPPING_ADDRESS).addressMapping(msg.sender);
        uint256 bal = _stakes[hotkey][selfColdkey][netuid];
        require(bal >= amount, "MockStaking: insufficient stake");
        _stakes[hotkey][selfColdkey][netuid] = bal - amount;
        _stakes[hotkey][destinationColdkey][netuid] += amount;
    }

    function transferStakeFrom(
        address,
        address to,
        bytes32 hotkey,
        uint256 netuid,
        uint256,
        uint256 amount
    ) external payable {
        bytes32 toColdkey = IAddressMappingPrecompile(IADDRESS_MAPPING_ADDRESS).addressMapping(to);
        _stakes[hotkey][toColdkey][netuid] += amount;
    }

    function moveStake(
        bytes32 originHotkey,
        bytes32 destinationHotkey,
        uint256 originNetuid,
        uint256 destinationNetuid,
        uint256 amount
    ) external payable {
        bytes32 coldkey = IAddressMappingPrecompile(IADDRESS_MAPPING_ADDRESS).addressMapping(msg.sender);
        uint256 bal = _stakes[originHotkey][coldkey][originNetuid];
        require(bal >= amount, "MockStaking: insufficient stake");
        _stakes[originHotkey][coldkey][originNetuid] = bal - amount;
        _stakes[destinationHotkey][coldkey][destinationNetuid] += amount;
    }
}

contract ForceSend {
    constructor(
        address payable recipient
    ) payable {
        selfdestruct(recipient);
    }
}
