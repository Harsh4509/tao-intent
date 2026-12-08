// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {ERC20Mock} from "@openzeppelin/contracts/mocks/token/ERC20Mock.sol";

/// @notice Mock wrapped native token that implements the IWETH9 deposit/withdraw interface.
///         Inherits ERC20Mock for full ERC20 compatibility (approve, transferFrom, etc.).
///         Pre-fund with ETH via vm.deal so withdraw() can transfer ETH back to callers.
contract MockWETH is ERC20Mock {
    function deposit() external payable {
        _mint(msg.sender, msg.value);
    }

    function withdraw(
        uint256 wad
    ) external {
        _burn(msg.sender, wad);
        payable(msg.sender).transfer(wad);
    }
}
