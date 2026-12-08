// SPDX-License-Identifier: MIT
pragma solidity ^0.8.26;

import {MainnetForkConfig} from "../env/MainnetForkConfig.sol";
import {RootSettlerDisputeForkSuite} from "../suites/RootSettlerDisputeForkSuite.sol";

contract MainnetRootSettlerDisputeForkTest is MainnetForkConfig, RootSettlerDisputeForkSuite {}
