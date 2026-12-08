// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MainnetForkConfig} from "../env/MainnetForkConfig.sol";
import {OpenIntentForkSuite} from "../suites/OpenIntentForkSuite.sol";

contract MainnetOpenIntentForkTest is MainnetForkConfig, OpenIntentForkSuite {}
