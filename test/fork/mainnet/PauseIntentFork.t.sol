// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MainnetForkConfig} from "../env/MainnetForkConfig.sol";
import {PauseIntentForkSuite} from "../suites/PauseIntentForkSuite.sol";

contract MainnetPauseIntentForkTest is MainnetForkConfig, PauseIntentForkSuite {}
