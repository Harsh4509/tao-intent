// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MainnetForkConfig} from "../env/MainnetForkConfig.sol";
import {FillIntentForkSuite} from "../suites/FillIntentForkSuite.sol";

contract MainnetFillIntentForkTest is MainnetForkConfig, FillIntentForkSuite {}
