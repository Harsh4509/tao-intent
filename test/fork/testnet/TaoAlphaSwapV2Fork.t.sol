// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TestnetForkConfig} from "../env/TestnetForkConfig.sol";
import {TaoAlphaSwapV2ForkSuite} from "../suites/TaoAlphaSwapV2ForkSuite.sol";

contract TestnetTaoAlphaSwapV2ForkTest is TestnetForkConfig, TaoAlphaSwapV2ForkSuite {}
