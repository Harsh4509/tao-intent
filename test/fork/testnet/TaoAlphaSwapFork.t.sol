// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TestnetForkConfig} from "../env/TestnetForkConfig.sol";
import {TaoAlphaSwapForkSuite} from "../suites/TaoAlphaSwapForkSuite.sol";

contract TestnetTaoAlphaSwapForkTest is TestnetForkConfig, TaoAlphaSwapForkSuite {}
