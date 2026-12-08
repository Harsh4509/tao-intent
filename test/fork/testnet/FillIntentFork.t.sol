// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TestnetForkConfig} from "../env/TestnetForkConfig.sol";
import {FillIntentForkSuite} from "../suites/FillIntentForkSuite.sol";

contract TestnetFillIntentForkTest is TestnetForkConfig, FillIntentForkSuite {}
