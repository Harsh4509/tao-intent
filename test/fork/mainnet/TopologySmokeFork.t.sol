// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MainnetForkConfig} from "../env/MainnetForkConfig.sol";
import {TopologySmokeForkSuite} from "../suites/TopologySmokeForkSuite.sol";

contract MainnetTopologySmokeForkTest is MainnetForkConfig, TopologySmokeForkSuite {}
