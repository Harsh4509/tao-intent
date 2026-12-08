# `OpenIntent.s.sol` reference

Forge script that opens a single cross-chain intent on the **origin** chain’s `FullSettler`. Chain metadata and contract addresses come from `script/config/chains.json` via `DeploymentUtils`.

The **broadcaster** is always `defaultAdmin` from the origin chain’s config (the script uses `vm.startBroadcast(user)` with that address). On configured testnets, `PRIVATE_KEY` must correspond to that admin (see repo `README.md`).

---

## Entrypoints

| Signature        | Purpose |
|------------------|---------|
| `runNoSwap()`    | User funds the intent with **USDC** on the origin chain (no Uniswap path). |
| `runWithSwap()`  | User pays an **input token**; settler swaps to USDC before the intent logic (requires `uniswapV3.swapRouter` in origin config). |

Select the entrypoint with Foundry’s `--sig`:

```bash
forge script script/OpenIntent.s.sol:OpenIntent --sig "runNoSwap()"   ...
forge script script/OpenIntent.s.sol:OpenIntent --sig "runWithSwap()" ...
```

---

## Environment variables

### Shared (both modes)

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `OPEN_INTENT_DESTINATION_CHAIN_ID` | No | `421614` (Arbitrum Sepolia) | Settlement / destination chain ID. Must differ from the RPC chain (`block.chainid`). |
| `OPEN_INTENT_AMOUNT` | No | `10_000_000` (10 USDC, 6 decimals) | USDC amount for the intent’s **input** side (`inputAmount` in `InputOrderData`). |
| `OPEN_INTENT_OUTPUT_TOKEN` | No | Destination chain’s USDC from `chains.json` | ERC-20 the user expects on the destination (`outputToken`). For wst, set this to the vault ERC-20 (testnet examples in `script/INTENT_FLOWS.md`). |
| `OPEN_INTENT_OUTPUT_AMOUNT` | No | `OPEN_INTENT_AMOUNT * 9700 / 10000` (~97% of the **input** integer) | Destination output amount. The default is the USDC input scaled by 97% — correct only when the output is also USDC-scale. **Required** for wst: 18-decimal token wei (`vault units × 1e9`). Omitting it opens an order whose output is a few million wei, not a quoted wst amount. |
| `OPEN_INTENT_FILL_DEADLINE_OFFSET_SECONDS` | No | `86400` (1 day) | Seconds added to `block.timestamp` for the intent `fillDeadline`. |
| `OPEN_INTENT_SWAP_DEADLINE_OFFSET_SECONDS` | No | `300` (5 minutes) | Seconds added to `block.timestamp` for `swapDeadline` in order data (origin swap paths). |
| `OPEN_INTENT_REFUND_TO` | No | opener (`user` / `defaultAdmin`) | USDC refund recipient committed in `InputOrderData.refundTo`. Must be non-zero; `open` also rejects the settler. s2 refund scenarios and the burst unfillable step default to stage SOLVER_2 (`0x125a…1aC6`). |

### `runWithSwap()` only

| Variable | Required | Default | Description |
|----------|----------|---------|-------------|
| `OPEN_INTENT_INPUT_TOKEN` | **Yes** | — | Token to swap from (e.g. WETH on Sepolia). |
| `OPEN_INTENT_SWAP_INPUT_AMOUNT` | **Yes** | — | Amount of `OPEN_INTENT_INPUT_TOKEN` (token-native decimals). Must be non-zero or the script reverts with a hint to run `script/js/quote-v3.js`. |
| `OPEN_INTENT_POOL_FEE` | No | `10000` | Uniswap v3 fee tier (uint24); logged and passed as `poolFee` in order data. |

### Wallet / RPC (Foundry)

| Variable | When | Description |
|----------|------|-------------|
| `PRIVATE_KEY` | Testnets listed in `DeploymentUtils._isTestnet` | Used so `_broadcaster()` matches on-chain expectations; the script still broadcasts **as** `defaultAdmin`. |
| *(none)* | Non-testnet chains | Broadcaster resolution falls back to `msg.sender` in utilities; this script always uses `config.defaultAdmin` for `startBroadcast`. |

RPC URL and broadcast flags are normal Foundry CLI options (`--rpc-url`, `--broadcast`, `--private-key`, etc.).

---

## Foundry CLI options (typical)

These are standard `forge script` flags, not defined inside the Solidity file:

- **`--rpc-url <URL>`** — Origin chain RPC (must match the chain you intend to open on).
- **`--broadcast`** — Send transactions; omit for dry run / simulation.
- **`--private-key <KEY>`** or **`--ledger`** / **`--aws`** — Signer for broadcast (must control `defaultAdmin` on that chain).
- **`--sig "<function>()"`** — Chooses `runNoSwap` vs `runWithSwap`.

Example (no swap):

```bash
forge script script/OpenIntent.s.sol:OpenIntent --sig "runNoSwap()" \
  --rpc-url "$SEPOLIA_RPC_URL" --broadcast --private-key "$PRIVATE_KEY"
```

More examples: `script/INTENT_FLOWS.md`.

### wst output (USDC in → wstTao / wstAlpha on Subtensor)

`runNoSwap()` already accepts any destination ERC-20 via `OPEN_INTENT_OUTPUT_TOKEN`. Settlers do not mint or burn vault shares; fill is a normal `transferFrom` of `outputToken`. Leave `OPEN_INTENT_SUBTENSOR_OPERATION` unset so `subtensorData` stays empty — there is no wst operation type.

`OPEN_INTENT_AMOUNT` stays origin USDC (6 decimals). `OPEN_INTENT_OUTPUT_AMOUNT` must be set explicitly to 18-decimal token wei. Do not rely on the ~97% default. Vault `minUnitsOut` (RAO-scale) is not an order field.

Selling wst is not an intent origin: redeem the vault first, then open a normal USDC, TAO, or alpha intent. These commands only open the order; they do not route the fill through TaoAlphaSwap. Round-robin and random-once keep defaulting to destination USDC.

Copy-paste testnet commands (wstTao proxy and wstAlpha netuid 288): `script/INTENT_FLOWS.md`. Mainnet chain `964` uses the same variables; do not guess a vault address.

---

## On-chain behavior notes

### `runNoSwap()`

- Loads origin + destination configs; reverts if destination USDC or origin USDC / `fullSettler` is missing.
- Optionally tries `mint(address,uint256)` on the origin USDC **for testing** (succeeds only on tokens that expose that interface, e.g. test USDC). If balance is still insufficient, reverts.
- Calls `_ensureDestinationSettler`: if the mapping is empty, sends `setDestinationSettler(destinationChainId, bytes32(uint256(uint160(destination fullSettler))))`.
- `approve(settler, amount)` then `settler.open(order)`.
- `fillDeadline` = `block.timestamp + OPEN_INTENT_FILL_DEADLINE_OFFSET_SECONDS` (default 1 day).

### `runWithSwap()`

- Requires `uniswapV3.swapRouter` in origin `chains.json`.
- Sets settler router via `setRouter` if `settler.router()` is zero.
- If `OPEN_INTENT_INPUT_TOKEN` equals the chain’s configured WETH and `wETH` is set, wraps ETH via `deposit` when WETH balance is low.
- `swapDeadline` in encoded order data = `block.timestamp + OPEN_INTENT_SWAP_DEADLINE_OFFSET_SECONDS` (default 5 minutes).

### Order construction

- `orderDataType` = `settler.ONCHAIN_ORDER_DATA_TYPEHASH()`.
- `recipient` is `bytes32(uint256(uint160(user)))` with `user == defaultAdmin`.
- `maxProtocolFeeBps` = `type(uint16).max`.

---

## Config prerequisites

- Origin and destination entries in `script/config/chains.json` with consistent `usdcAddress`, `fullSettler`, and (for swap) `uniswapV3.swapRouter` / `wETH` as needed.
- For no-swap on live USDC without a test `mint`, fund `defaultAdmin` with enough USDC before running.

---

## Related files

- `script/utils/DeploymentUtils.s.sol` — JSON path, `ChainConfig`, WETH wrap helper.
- `script/INTENT_FLOWS.md` — Open / send / fill flow with copy-paste commands.
- `script/js/quote-v3.js` — Used to derive `OPEN_INTENT_SWAP_INPUT_AMOUNT` for swap mode.
