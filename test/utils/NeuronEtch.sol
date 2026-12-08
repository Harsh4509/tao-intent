// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Vm} from "forge-std/Vm.sol";

import {IADDRESS_MAPPING_ADDRESS} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {INEURON_ADDRESS} from "../../src/interfaces/external/INeuronPrecompile.sol";
import {ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {MockNeuronPrecompile} from "../mocks/MockNeuronPrecompile.sol";
import {IdentityAddressMapping} from "./IdentityAddressMapping.sol";
import {MockStakingPrecompile} from "./MockStakingPrecompile.sol";

/// @dev Etch Neuron + identity address mapping (and staking if empty) before pool-hotkey constructors.
library NeuronEtch {
    Vm private constant VM = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    function etch() internal {
        if (ISTAKING_ADDRESS.code.length == 0) {
            MockStakingPrecompile staking = new MockStakingPrecompile();
            VM.etch(ISTAKING_ADDRESS, address(staking).code);
            VM.deal(ISTAKING_ADDRESS, 100 ether);
        }
        if (IADDRESS_MAPPING_ADDRESS.code.length == 0) {
            IdentityAddressMapping mapping_ = new IdentityAddressMapping();
            VM.etch(IADDRESS_MAPPING_ADDRESS, address(mapping_).code);
        }
        MockNeuronPrecompile neuron = new MockNeuronPrecompile();
        VM.etch(INEURON_ADDRESS, address(neuron).code);
    }
}
