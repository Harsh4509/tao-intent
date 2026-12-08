// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MainnetForkConfig} from "../env/MainnetForkConfig.sol";
import {TaoAlphaSwapForkSuite} from "../suites/TaoAlphaSwapForkSuite.sol";

contract MainnetTaoAlphaSwapForkTest is MainnetForkConfig, TaoAlphaSwapForkSuite {}
