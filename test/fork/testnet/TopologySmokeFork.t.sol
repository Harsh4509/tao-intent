// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {TestnetForkConfig} from "../env/TestnetForkConfig.sol";
import {TopologySmokeForkSuite} from "../suites/TopologySmokeForkSuite.sol";

contract TestnetTopologySmokeForkTest is TestnetForkConfig, TopologySmokeForkSuite {}
