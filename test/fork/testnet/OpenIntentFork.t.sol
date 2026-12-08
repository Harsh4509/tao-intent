// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TestnetForkConfig} from "../env/TestnetForkConfig.sol";
import {OpenIntentForkSuite} from "../suites/OpenIntentForkSuite.sol";

contract TestnetOpenIntentForkTest is TestnetForkConfig, OpenIntentForkSuite {}
