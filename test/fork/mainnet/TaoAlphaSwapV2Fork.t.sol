// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MainnetForkConfig} from "../env/MainnetForkConfig.sol";
import {TaoAlphaSwapV2ForkSuite} from "../suites/TaoAlphaSwapV2ForkSuite.sol";

contract MainnetTaoAlphaSwapV2ForkTest is MainnetForkConfig, TaoAlphaSwapV2ForkSuite {}
