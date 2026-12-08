// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TestnetForkConfig} from "../env/TestnetForkConfig.sol";
import {PauseIntentForkSuite} from "../suites/PauseIntentForkSuite.sol";

contract TestnetPauseIntentForkTest is TestnetForkConfig, PauseIntentForkSuite {}
