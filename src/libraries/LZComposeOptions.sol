// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

/**
 * @notice Builds LayerZero V2 executor options for lzCompose (gas for composed message on destination).
 * @dev Encodes options type 3 with one executor option: LZ_COMPOSE (index, gas, value).
 *      Mirrors LayerZero's OptionsBuilder.addExecutorLzComposeOption(0, gas, 0); kept in-repo to avoid
 *      pulling the lz-evm-oapp-v2 OptionsBuilder and its dependencies (BytesLib, ExecutorOptions, etc.).
 */
library LZComposeOptions {
    uint16 internal constant OPTIONS_TYPE_3 = 3;
    uint8 internal constant WORKER_ID = 1;
    uint8 internal constant OPTION_TYPE_LZCOMPOSE = 3;

    /// @notice Builds extraOptions bytes for Stargate SendParam: one LZ compose option (index 0, gas, value 0).
    /// @param _gas Gas limit for the lzCompose() call on the destination chain (e.g. 200_000).
    /// @return options Packed LayerZero type-3 executor options including one LZ_COMPOSE entry.
    function buildComposeOptions(
        uint128 _gas
    ) internal pure returns (bytes memory) {
        bytes memory option = abi.encodePacked(uint16(0), _gas); // index 0, gas; value omitted (0)
        uint16 optionSize = uint16(1 + option.length); // +1 for optionType
        return abi.encodePacked(OPTIONS_TYPE_3, WORKER_ID, optionSize, OPTION_TYPE_LZCOMPOSE, option);
    }
}
