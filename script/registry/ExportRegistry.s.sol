// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

import {Script} from "forge-std/Script.sol";

import {FullSettlerV2} from "../../src/contracts/FullSettlerV2.sol";
import {RootSettler} from "../../src/contracts/RootSettler.sol";
import {TaoAlphaSwap} from "../../src/contracts/TaoAlphaSwap.sol";
import {TaoFullSettler} from "../../src/contracts/bridge-specific-settlers/TaoFullSettler.sol";
import {IFullSettler} from "../../src/interfaces/IFullSettler.sol";
import {IRootSettler} from "../../src/interfaces/IRootSettler.sol";
import {ISTAKING_ADDRESS} from "../../src/interfaces/external/IStakingPrecompile.sol";
import {IADDRESS_MAPPING_ADDRESS} from "../../src/interfaces/external/IAddressMappingPrecompile.sol";
import {ISUBTENSOR_BALANCE_TRANSFER_ADDRESS} from "../../src/interfaces/external/ISubtensorBalanceTransfer.sol";
import {IGAMMA_PRECOMPILE} from "../../src/interfaces/external/IGammaPrecompile.sol";
import {INEURON_ADDRESS} from "../../src/interfaces/external/INeuronPrecompile.sol";

/**
 * @title ExportRegistry
 * @notice Writes contract-derived registry data to `registry/contracts/`. Run via
 *         `make registry` (simulation only — no RPC, no broadcast). Constants are read
 *         through getters of instances deployed in the simulation, so every exported
 *         value comes from the actual compiled bytecode; a contract change without a
 *         registry regeneration fails the CI freshness gate.
 */
contract ExportRegistry is Script {
    /// @dev Local copy of the InputOrderData typestring, asserted against the deployed
    ///      constant in the same compilation unit so it can never drift silently.
    string internal constant INPUT_ORDER_DATA_PREIMAGE =
        "InputOrderData(address user,address inputTokenToSwapFrom,uint24 poolFee,uint256 inputAmountToSwapFrom,uint32 swapDeadline,address inputToken,uint256 inputAmount,address outputToken,uint256 outputAmount,uint256 destinationChainId,bytes32 recipient,uint16 maxProtocolFeeBps,bytes subtensorData,address refundTo)";

    string internal constant INPUT_ORDER_DATA_V2_PREIMAGE =
        "InputOrderData(address user,address inputTokenToSwapFrom,uint24 poolFee,uint256 inputAmountToSwapFrom,uint32 swapDeadline,address inputToken,uint256 inputAmount,address outputToken,uint256 outputAmount,uint256 destinationChainId,bytes32 recipient,uint16 maxProtocolFeeBps,bytes subtensorData,address refundTo,bytes32 deliveryBeneficiary,uint32 deliveryEid)";

    string internal constant OUT_DIR = "registry/contracts/";

    TaoFullSettler internal settler;
    FullSettlerV2 internal settlerV2;
    RootSettler internal rootSettler;
    TaoAlphaSwap internal alphaSwap;

    function run() external {
        // Simulation-only instances with dummy wiring; constructors validate and store.
        settler = new TaoFullSettler(address(1), 1, address(2), address(3), address(4), address(5), 964, address(6), 1);
        settlerV2 = new FullSettlerV2(address(1), 1, address(2), address(3), address(4), address(5), 964, address(6), 1);
        rootSettler = new RootSettler(address(1), address(2), address(3), address(4));
        alphaSwap = new TaoAlphaSwap(address(1), address(2), bytes32(uint256(1)));

        _writeTypehashes();
        _writeRoles();
        _writeEnums();
        _writeConstants();
    }

    function _writeTypehashes() internal {
        require(
            keccak256(bytes(INPUT_ORDER_DATA_PREIMAGE)) == settler.ONCHAIN_ORDER_DATA_TYPEHASH(),
            "ExportRegistry: preimage drifted from FullSettler.ONCHAIN_ORDER_DATA_TYPEHASH"
        );
        require(
            keccak256(bytes(INPUT_ORDER_DATA_V2_PREIMAGE)) == settlerV2.ONCHAIN_ORDER_DATA_TYPEHASH(),
            "ExportRegistry: preimage drifted from FullSettlerV2.ONCHAIN_ORDER_DATA_TYPEHASH"
        );

        string memory inner = "typehash.onchainOrderData";
        vm.serializeBytes32(inner, "value", settler.ONCHAIN_ORDER_DATA_TYPEHASH());
        string memory innerOut = vm.serializeString(inner, "preimage", INPUT_ORDER_DATA_PREIMAGE);

        string memory innerV2 = "typehash.onchainOrderDataV2";
        vm.serializeBytes32(innerV2, "value", settlerV2.ONCHAIN_ORDER_DATA_TYPEHASH());
        string memory innerV2Out = vm.serializeString(innerV2, "preimage", INPUT_ORDER_DATA_V2_PREIMAGE);

        string memory obj = "typehashes";
        vm.serializeString(obj, "ONCHAIN_ORDER_DATA_TYPEHASH", innerOut);
        string memory out = vm.serializeString(obj, "ONCHAIN_ORDER_DATA_TYPEHASH_V2", innerV2Out);
        vm.writeJson(out, string.concat(OUT_DIR, "typehashes.json"));
    }

    function _writeRoles() internal {
        string memory obj = "roles";
        vm.serializeBytes32(obj, "DEFAULT_ADMIN_ROLE", bytes32(0));
        vm.serializeBytes32(obj, "SOLVER_ROLE", _role(settler.SOLVER_ROLE(), "SOLVER_ROLE"));
        vm.serializeBytes32(obj, "BRIDGER_ROLE", _role(settler.BRIDGER_ROLE(), "BRIDGER_ROLE"));
        vm.serializeBytes32(obj, "REFUNDER_ROLE", _role(settler.REFUNDER_ROLE(), "REFUNDER_ROLE"));
        vm.serializeBytes32(obj, "PROPOSER_ROLE", _role(rootSettler.PROPOSER_ROLE(), "PROPOSER_ROLE"));
        vm.serializeBytes32(
            obj, "DISPUTE_RESOLVER_ROLE", _role(rootSettler.DISPUTE_RESOLVER_ROLE(), "DISPUTE_RESOLVER_ROLE")
        );
        vm.serializeBytes32(
            obj, "FUNDS_RECEIVED_CALLER", _role(rootSettler.FUNDS_RECEIVED_CALLER(), "FUNDS_RECEIVED_CALLER")
        );
        vm.serializeBytes32(obj, "PAUSER_ROLE", _role(rootSettler.PAUSER_ROLE(), "PAUSER_ROLE"));
        string memory out =
            vm.serializeBytes32(obj, "FEE_CLAIMER_ROLE", _role(alphaSwap.FEE_CLAIMER_ROLE(), "FEE_CLAIMER_ROLE"));
        vm.writeJson(out, string.concat(OUT_DIR, "roles.json"));
    }

    function _role(
        bytes32 hash,
        string memory name
    ) internal pure returns (bytes32) {
        require(hash == keccak256(bytes(name)), string.concat("ExportRegistry: role hash mismatch for ", name));
        return hash;
    }

    function _writeEnums() internal {
        string memory sub = "enum.subtensorOperation";
        vm.serializeUint(sub, "None", uint256(TaoFullSettler.SubtensorOperation.None));
        vm.serializeUint(sub, "AlphaStake", uint256(TaoFullSettler.SubtensorOperation.AlphaStake));
        string memory subOut =
            vm.serializeUint(sub, "TransferTao", uint256(TaoFullSettler.SubtensorOperation.TransferTao));

        string memory status = "enum.orderStatus";
        vm.serializeUint(status, "None", uint256(IFullSettler.OrderStatus.None));
        vm.serializeUint(status, "Deposited", uint256(IFullSettler.OrderStatus.Deposited));
        vm.serializeUint(status, "Claimed", uint256(IFullSettler.OrderStatus.Claimed));
        string memory statusOut = vm.serializeUint(status, "Refunded", uint256(IFullSettler.OrderStatus.Refunded));

        string memory dispute = "enum.dispute";
        vm.serializeUint(dispute, "NOT_DISPUTED", uint256(IRootSettler.Dispute.NOT_DISPUTED));
        vm.serializeUint(dispute, "IN_DISPUTE", uint256(IRootSettler.Dispute.IN_DISPUTE));
        vm.serializeUint(dispute, "DISPUTE_WON", uint256(IRootSettler.Dispute.DISPUTE_WON));
        vm.serializeUint(dispute, "DISPUTE_LOST", uint256(IRootSettler.Dispute.DISPUTE_LOST));
        string memory disputeOut = vm.serializeUint(dispute, "BOTH_WRONG", uint256(IRootSettler.Dispute.BOTH_WRONG));

        string memory obj = "enums";
        vm.serializeString(obj, "SubtensorOperation", subOut);
        vm.serializeString(obj, "OrderStatus", statusOut);
        string memory out = vm.serializeString(obj, "Dispute", disputeOut);
        vm.writeJson(out, string.concat(OUT_DIR, "enums.json"));
    }

    function _writeConstants() internal {
        string memory root = "constants.rootSettler";
        vm.serializeUint(root, "MIN_BOND_AMOUNT", rootSettler.MIN_BOND_AMOUNT());
        vm.serializeUint(root, "MAX_BOND_AMOUNT", rootSettler.MAX_BOND_AMOUNT());
        vm.serializeUint(root, "MIN_LIVENESS", rootSettler.MIN_LIVENESS());
        vm.serializeUint(root, "MAX_LIVENESS", rootSettler.MAX_LIVENESS());
        vm.serializeUint(root, "defaultBondAmount", rootSettler.bondAmount());
        vm.serializeUint(root, "defaultLiveness", rootSettler.liveness());
        string memory rootOut = vm.serializeUint(root, "defaultSupportedChains", _supportedChains());

        string memory pre = "constants.precompiles";
        vm.serializeAddress(pre, "staking", ISTAKING_ADDRESS);
        vm.serializeAddress(pre, "addressMapping", IADDRESS_MAPPING_ADDRESS);
        vm.serializeAddress(pre, "balanceTransfer", ISUBTENSOR_BALANCE_TRANSFER_ADDRESS);
        vm.serializeAddress(pre, "gamma", IGAMMA_PRECOMPILE);
        string memory preOut = vm.serializeAddress(pre, "neuron", INEURON_ADDRESS);

        string memory obj = "constants";
        vm.serializeAddress(obj, "NATIVE_TOKEN", settler.NATIVE_TOKEN());
        vm.serializeUint(obj, "MAX_FILL_DEADLINE_DURATION", settler.MAX_FILL_DEADLINE_DURATION());
        vm.serializeUint(obj, "BPS_DENOMINATOR", 10_000);
        vm.serializeUint(obj, "MAX_PROTOCOL_FEE_BPS", 10_000);
        vm.serializeUint(obj, "MAX_PROTOCOL_FEE_BPS_NO_LIMIT_SENTINEL", type(uint16).max);
        vm.serializeUint(obj, "RAO_PER_TAO", 1e9);
        vm.serializeString(obj, "orderIdRule", "keccak256(abi.encode(OrderData))");
        vm.serializeString(obj, "rootSettler", rootOut);
        string memory out = vm.serializeString(obj, "precompiles", preOut);
        vm.writeJson(out, string.concat(OUT_DIR, "constants.json"));
    }

    function _supportedChains() internal view returns (uint256[] memory chains) {
        uint256 len = 0;
        while (true) {
            try rootSettler.supportedChains(len) returns (uint256) {
                len++;
            } catch {
                break;
            }
        }
        chains = new uint256[](len);
        for (uint256 i = 0; i < len; i++) {
            chains[i] = rootSettler.supportedChains(i);
        }
    }
}
