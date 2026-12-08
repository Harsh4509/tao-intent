// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TestnetForkConfig} from "../env/TestnetForkConfig.sol";
import {RootSettlerDisputeForkSuite} from "../suites/RootSettlerDisputeForkSuite.sol";

contract TestnetRootSettlerDisputeForkTest is TestnetForkConfig, RootSettlerDisputeForkSuite {}
