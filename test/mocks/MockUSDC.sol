// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";
import {ERC20Permit} from "@openzeppelin/contracts/token/ERC20/extensions/ERC20Permit.sol";

/// @notice Mock USDC
contract MockUSDC is ERC20Mock, ERC20Permit {
    error MockUSDC__Blacklisted();

    mapping(address => bool) private _blacklisted;
    // 0 = ABI bool, 1 = empty success, 2 = 32-byte word of 2, 3 = revert.
    uint8 private _probeKind;

    constructor() ERC20Permit("ERC20Mock") {}

    function decimals() public pure override returns (uint8) {
        return 6;
    }

    // --- Test-only blacklist helpers mimicking Circle USDC API ---

    function isBlacklisted(
        address account
    ) external view returns (bool) {
        if (_probeKind == 1) {
            assembly {
                return(0, 0)
            }
        }
        if (_probeKind == 2) {
            assembly {
                mstore(0, 2)
                return(0, 32)
            }
        }
        if (_probeKind == 3) revert();
        return _blacklisted[account];
    }

    function setBlacklisted(
        address account,
        bool value
    ) external {
        _blacklisted[account] = value;
    }

    function setBlacklistProbeKind(
        uint8 kind
    ) external {
        _probeKind = kind;
    }

    function _update(
        address from,
        address to,
        uint256 value
    ) internal override {
        if ((from != address(0) && _blacklisted[from]) || (to != address(0) && _blacklisted[to])) {
            revert MockUSDC__Blacklisted();
        }
        super._update(from, to, value);
    }
}
