// SPDX-License-Identifier: MIT
pragma solidity 0.8.30;

// Confirmed gamma precompile address. Tests etch the mock here.
// TAO amounts are rao, alpha amounts alpha rao, gamma amounts gamma units (1e9 per US dollar).
// Mint debits the caller's free TAO in rao (or burns stake) and is not payable. Quote / sim
// selectors stay available for solvers.
address constant IGAMMA_PRECOMPILE = 0x0000000000000000000000000000000000000814;

/// @dev Mirrors `IGamma` in `precompiles/src/solidity/gamma.sol` on subtensor `release-498`.
///      Every call is dispatched as the caller's mapped account. An optional argument is a
///      `has…` flag and its value; the value is ignored when the flag is false. A deposit opens
///      only at a hotkey no other coldkey owns. A call the runtime refuses reverts with no return
///      data. State-changing calls return nothing: measure balances instead.
///      Callers mint into their pool-hotkey deposit, then `transferGamma`.
interface IGammaPrecompile {
    /// @notice Buys alpha on `netuid` with `amount` rao of the caller's TAO, burns it, and credits
    ///         its gamma to the caller's deposit at `hotkey`, which must have `dailySpendCap` when
    ///         it is given, or opens with it, or with no cap when it is not. Fails below
    ///         `minAmountOut` gamma or 0.1 gamma. A cap is 0, which pauses the deposit, or at
    ///         least 0.1 gamma. Returns nothing: read the deposit balance to learn the credit.
    function mintGamma(
        bytes32 hotkey,
        uint16 netuid,
        uint64 amount,
        uint64 minAmountOut,
        bool hasDailySpendCap,
        uint64 dailySpendCap
    ) external;

    /// @notice Burns up to `alphaAmount` of the caller's stake on `originHotkey` and credits its
    ///         gamma as `mintGamma` does, to the deposit at `destinationHotkey`.
    function mintGammaWithStake(
        bytes32 originHotkey,
        bytes32 destinationHotkey,
        uint16 netuid,
        uint64 alphaAmount,
        uint64 minAmountOut,
        bool hasDailySpendCap,
        uint64 dailySpendCap
    ) external;

    /// @notice Moves up to `amount` gamma from the caller's deposit at `originHotkey` to
    ///         `destinationHotkey`: the whole balance, which closes the deposit, or at least
    ///         0.1 gamma leaving at least as much. A destination with no deposit opens with the
    ///         origin's daily spend cap, and one with a deposit must have a cap no looser than
    ///         the origin's.
    function moveGamma(
        bytes32 originHotkey,
        bytes32 destinationHotkey,
        uint16 netuid,
        uint64 amount
    ) external;

    /// @notice Closes the caller's empty deposit at `hotkey`.
    function closeGammaDeposit(
        bytes32 hotkey,
        uint16 netuid
    ) external;

    /// @notice Sets the daily spend cap of the caller's deposit at `hotkey`: 0, which pauses it,
    ///         or at least 0.1 gamma; no cap removes it.
    function setGammaDepositDailySpendCap(
        bytes32 hotkey,
        uint16 netuid,
        bool hasDailySpendCap,
        uint64 dailySpendCap
    ) external;

    /// @notice Spends `amount` of the deposit whose hotkey is the caller at `service`, a hotkey
    ///         with a service on `netuid`: at least 0.1 gamma unless it empties the deposit, which
    ///         stays open, and within what the daily spend cap allows now.
    function spendGamma(
        bytes32 service,
        uint16 netuid,
        uint64 amount
    ) external;

    /// @notice Moves up to `amount` gamma from the caller's balance to its deposit at `hotkey`,
    ///         which must have `dailySpendCap` when it is given, or opens with it, or with no cap
    ///         when it is not. The amount is the whole balance, or at least 0.1 gamma leaving at
    ///         least as much.
    function depositGamma(
        bytes32 hotkey,
        uint16 netuid,
        uint64 amount,
        bool hasDailySpendCap,
        uint64 dailySpendCap
    ) external;

    /// @notice Moves up to `amount` gamma from the caller's deposit at `hotkey` to its balance:
    ///         the whole deposit, which closes it, or at least 0.1 gamma leaving at least as much.
    function withdrawGamma(
        bytes32 hotkey,
        uint16 netuid,
        uint64 amount
    ) external;

    /// @notice Sends exactly `amount` gamma from the caller's balance, or its deposit at
    ///         `originHotkey`, to `destinationColdkey`'s balance, or its deposit at
    ///         `destinationHotkey`: at least 0.1 gamma, leaving none, which closes the origin
    ///         deposit, or at least as much. A missing destination deposit opens with no daily
    ///         spend cap, only while the receiver holds fewer than 32 across subnets, has no
    ///         coldkey swap announced or disputed, and is not the reserved destination of one.
    function transferGamma(
        bytes32 destinationColdkey,
        bool hasOriginHotkey,
        bytes32 originHotkey,
        bool hasDestinationHotkey,
        bytes32 destinationHotkey,
        uint16 netuid,
        uint64 amount
    ) external;

    /// @notice Sets the service of the caller's hotkey on `netuid`: the url, at most 256 bytes.
    ///         A nonempty url needs a validator permit there, or the subnet owner's hotkey with
    ///         the caller the subnet owner. An empty url removes it.
    function setService(
        uint16 netuid,
        bytes32 hotkey,
        string calldata url
    ) external;

    /// @notice The deposit at `hotkey` and what its hotkey can spend from it now; `exists` is
    ///         false when there is none.
    function getGammaDeposit(
        uint16 netuid,
        bytes32 hotkey
    )
        external
        view
        returns (
            bool exists,
            bytes32 coldkey,
            uint64 balance,
            bool hasDailySpendCap,
            uint64 dailySpendCap,
            uint64 spendable
        );

    /// @notice The hotkeys holding `coldkey`'s deposits, at most 64.
    function getGammaDepositHotkeys(
        uint16 netuid,
        bytes32 coldkey
    ) external view returns (bytes32[] memory hotkeys);

    /// @notice `coldkey`'s gamma held at no hotkey.
    function getGammaBalance(
        uint16 netuid,
        bytes32 coldkey
    ) external view returns (uint64);

    /// @notice The url of `hotkey`'s service on `netuid`; `exists` is false when it has none.
    function getService(
        uint16 netuid,
        bytes32 hotkey
    ) external view returns (bool exists, bytes memory url);

    /// @notice The gamma `hotkey` has spent at `service`.
    function getGammaSpent(
        uint16 netuid,
        bytes32 service,
        bytes32 hotkey
    ) external view returns (uint64);

    /// @notice Whether gamma is on network-wide; per subnet see `ISubnet.getSubnetGammaEnabled`.
    function getGammaEnabled() external view returns (bool);

    /// @notice The alpha burned, TAO value in rao and gamma `mintGamma` would mint for `amount` now.
    function simMintGamma(
        uint16 netuid,
        uint64 amount
    ) external view returns (uint64 alpha, uint64 value, uint64 gamma);

    /// @notice `alphaAmount` and the TAO value in rao and gamma of burning it now.
    function simMintGammaWithStake(
        uint16 netuid,
        uint64 alphaAmount
    ) external view returns (uint64 alpha, uint64 value, uint64 gamma);
}
