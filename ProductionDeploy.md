# Deploy Runbook for Production

Settlement chain: **Base** (chain ID `8453`) — `RootSettler` only initially (no `SettlementChainFullSettler`). Origin chains: **Ethereum** (`1`), **Subtensor EVM mainnet** (`964`).

| Contract               | Chain         | Chain ID |
| ---------------------- | ------------- | -------- |
| `RootSettler`          | Base          | `8453`   |
| `LayerZeroFullSettler` | Ethereum      | `1`      |
| `TaoFullSettler`       | Subtensor EVM | `964`    |

Before deploying, add entries for `8453`, `1`, and `964` to `script/config/chains.json`. The Base entry is for `RootSettler` (USDC, LayerZero endpoint, `trustedComposeOApp`, etc.); origin-chain entries need `settlementChainId` = `8453`, Stargate adapter, and `dstEid` **30184** (Base mainnet). Subtensor EVM mainnet LayerZero EID is **30374**.

Set `SUBTENSOR_CHAIN_ID=964` in `.env` for settler deploy scripts.

## Deploy Order

Deploy in this order:

```bash
source .env

RPC_URL=$BASE_RPC_URL make deploy-root-settler
# Update the deployed root settler address in script/config/chains.json (Base and all other chains)

# Optional: deploy SettlementChainFullSettler on Base when same-chain fills to Base are needed.
# RPC_URL=$BASE_RPC_URL make deploy-settlementchain-settler
# Update BASE_SETTLER in chains.json, then grant FUNDS_RECEIVED_CALLER (see Required Root Configuration).

RPC_URL=$MAINNET_RPC_URL make deploy-layerzero-settler

# Update the deployed settler addresses in script/config/chains.json and in the Deployed Addresses section below.
```

`TaoFullSettler` on Subtensor mainnet uses `forge create` (same limitation as testnet — missing `prevrandao` in block headers)

## Tao Direct Deploy Prerequisites

`deploy-tao-settler-direct` does not read `chains.json`. Set these env vars first (fill addresses from your production config):

```bash
export RPC_URL=$SUBTENSOR_EVM_MAINNET_RPC_URL
export USDC_ADDRESS=0x9001dbe4D68d36ab87923A2a9Dfb0c745fd25001
export SETTLEMENT_CHAIN_ID=8453
export SETTLEMENT_CHAIN_USDC_ADDRESS=0x833589fCD6eDb6E08f4c7C32D4f71b54bdA02913
export WETH_ADDRESS=0x134f59E8B8637FD70ae12f263492B1dc73A25D1e
export DEFAULT_ADMIN=0x8db35401167ef9047d6bec1b6ba32c14a0d19d38
export ROOT_SETTLER_ADDRESS=$ROOT_SETTLER
export SUBTENSOR_CHAIN_ID=964
export STARGATE_ADAPTER=0x74c9f2b00581F1B11AA7ff05aa9F608B7389De67
export DST_EID=30184
```

Then run:

```bash
RPC_URL=$SUBTENSOR_EVM_MAINNET_RPC_URL make deploy-tao-settler-direct
```

## Deployed Addresses

Fill in after deployment. Update `chains.json` accordingly.

```bash
ROOT_SETTLER=0xD0B2AaA1aA814F24dcdE92931248B91853EC826F
#BASE_SETTLER=<fill-after-deploy-settlement-chain-full-settler-on-base>
ETH_SETTLER=0xD0B2AaA1aA814F24dcdE92931248B91853EC826F
TAO_SETTLER=0xD0B2AaA1aA814F24dcdE92931248B91853EC826F
```

## Environment Setup

```bash
source .env
source script/deploy-lib.sh

export CAST_SEND_ACCOUNT=mainnetIntentsDeployer

DEFAULT_ADMIN_ROLE=0x0000000000000000000000000000000000000000000000000000000000000000
PROPOSER_ROLE=$(cast keccak "PROPOSER_ROLE")
SOLVER_ROLE=$(cast keccak "SOLVER_ROLE")
BRIDGER_ROLE=$(cast keccak "BRIDGER_ROLE")
REFUNDER_ROLE=$(cast keccak "REFUNDER_ROLE")
PAUSER_ROLE=$(cast keccak "PAUSER_ROLE")
FEE_CLAIMER_ROLE=$(cast keccak "FEE_CLAIMER_ROLE")
FUNDS_RECEIVED_CALLER_ROLE=$(cast keccak "FUNDS_RECEIVED_CALLER")

BRIDGER_ADDRESS=0xe956B097cf8C0fB298DC5D049e912BBF7C7Bac86
REFUNDER_ADDRESS=0x93549Fe2CC8dE6FBFeE18a0E4fA000c22f9C6E06
ROOT_PUSHER_ADDRESS=0x990aE9d7b191091d70aE24e4220b1cA1fDbb3717
SOLVER_ADDRESS=0x3FE098d2F438673cADC347eA69dA4F90ba6fbe6b
ALT_ADMIN_ADDRESS=
# Fast-reacting pause key (EOA or low-threshold multisig). Leave unset to skip the pauser grant.
PAUSER_ADDRESS=
# Fee claimer for RootSettler.withdrawFees. Not granted in the constructor; leave unset / 0x0 until configured.
FEE_CLAIMER_ADDRESS=
```

## Required Root Configuration (Base)

`RootSettler` defaults `supportedChains` to `[1, 964]`. Re-apply explicitly if that was changed.

Register remote origin settlers for LayerZero compose. Escrowed USDC from origin chains bridges to `RootSettler` via Stargate (`sendParam.to` = root settler).

### `FUNDS_RECEIVED_CALLER` for the settlement-chain full settler

When a `SettlementChainFullSettler` is deployed on Base (same chain as `RootSettler`), it must be able to call `RootSettler.fundsReceived(...)` after `sendFundsToSettlementChain` transfers escrowed USDC locally. Grant `FUNDS_RECEIVED_CALLER` on `RootSettler` to that settler address — **not** to origin-chain settlers.

Skip this subsection until `BASE_SETTLER` is deployed (see deploy order below).

```bash
cast send "$ROOT_SETTLER" "grantRole(bytes32,address)" "$FUNDS_RECEIVED_CALLER_ROLE" "$BASE_SETTLER" \
  --rpc-url "$BASE_RPC_URL" \
  --account mainnetIntentsDeployer
```

### Remote origin settlers

```bash
cast send "$ROOT_SETTLER" "setSupportedChains(uint256[])" "[1,964]" \
  --rpc-url "$BASE_RPC_URL" \
  --account mainnetIntentsDeployer

cast send "$ROOT_SETTLER" "setChainSettler(uint256,address)" 1 "$ETH_SETTLER" \
  --rpc-url "$BASE_RPC_URL" \
  --account mainnetIntentsDeployer

cast send "$ROOT_SETTLER" "setChainSettler(uint256,address)" 964 "$TAO_SETTLER" \
  --rpc-url "$BASE_RPC_URL" \
  --account mainnetIntentsDeployer
```

## Required Destination Settler Configuration

Wire the two origin settlers to each other. Do not set destination chain `8453` until a fill-capable settler exists on Base.

### Ethereum settler

```bash
cast send "$ETH_SETTLER" "setDestinationSettler(uint256,bytes32)" 964 "$(to_bytes32 "$TAO_SETTLER")" \
  --rpc-url "$MAINNET_RPC_URL" \
  --account mainnetIntentsDeployer
```

### Tao settler

```bash
cast send "$TAO_SETTLER" "setDestinationSettler(uint256,bytes32)" 1 "$(to_bytes32 "$ETH_SETTLER")" \
  --rpc-url "$SUBTENSOR_EVM_MAINNET_RPC_URL" \
  --account mainnetIntentsDeployer
```

## Router Configuration

Set `uniswapV3.swapRouter` from `script/config/chains.json` on both origin settlers so swap-based opens and fills work.

```bash
set_settler_router 1 "$ETH_SETTLER" "$MAINNET_RPC_URL"
set_settler_router 964 "$TAO_SETTLER" "$SUBTENSOR_EVM_MAINNET_RPC_URL"
```

## Protocol Fee Configuration

Each `FullSettler` exposes `protocolFeeBps`: basis points of `inputAmount` deducted at `open()` and credited to `balanceInFees`. New deployments default to `0`. Set the product protocol fee (**30 bps / 0.3%**) before opening live intents. Requires `DEFAULT_ADMIN_ROLE` on each settler.

```bash
PROTOCOL_FEE_BPS=30

cast send "$ETH_SETTLER" "setProtocolFeeBps(uint16)" "$PROTOCOL_FEE_BPS" \
  --rpc-url "$MAINNET_RPC_URL" \
  --account mainnetIntentsDeployer

cast send "$TAO_SETTLER" "setProtocolFeeBps(uint16)" "$PROTOCOL_FEE_BPS" \
  --rpc-url "$SUBTENSOR_EVM_MAINNET_RPC_URL" \
  --account mainnetIntentsDeployer

# Settlement-chain full settler on Base (skip until BASE_SETTLER is deployed)
# cast send "$BASE_SETTLER" "setProtocolFeeBps(uint16)" "$PROTOCOL_FEE_BPS" \
#   --rpc-url "$BASE_RPC_URL" \
#   --account mainnetIntentsDeployer
```

Verify:

```bash
cast call "$ETH_SETTLER" "protocolFeeBps()(uint16)" --rpc-url "$MAINNET_RPC_URL"
cast call "$TAO_SETTLER" "protocolFeeBps()(uint16)" --rpc-url "$SUBTENSOR_EVM_MAINNET_RPC_URL"
```

Users opening intents can cap the fee with `maxProtocolFeeBps` in order data; `type(uint16).max` accepts any admin fee.

## LayerZero Compose Gas Limit

Optional if the default `200000` is sufficient.

```bash
cast send "$ETH_SETTLER" "setLzComposeGasLimit(uint128)" 200000 \
  --rpc-url "$MAINNET_RPC_URL" \
  --account mainnetIntentsDeployer

cast send "$TAO_SETTLER" "setLzComposeGasLimit(uint128)" 200000 \
  --rpc-url "$SUBTENSOR_EVM_MAINNET_RPC_URL" \
  --account mainnetIntentsDeployer
```

## Operational Role Grants

Grant dedicated operational keys on every deployed contract. The deployer (`defaultAdmin`) already receives admin, bridger, refunder, and pauser roles at deploy; use this section to wire production keys from **Environment Setup** above. `grant_settler_roles` grants `SOLVER_ROLE`, `BRIDGER_ROLE`, `REFUNDER_ROLE`, and `PAUSER_ROLE` — set `REFUNDER_ADDRESS` before running it; the pauser grant is skipped when `PAUSER_ADDRESS` is unset.

| Variable              | Role                    | Contracts                                            |
| --------------------- | ----------------------- | ---------------------------------------------------- |
| `ALT_ADMIN_ADDRESS`   | `DEFAULT_ADMIN_ROLE`    | `ROOT_SETTLER` and every full settler                |
| `ROOT_PUSHER_ADDRESS` | `PROPOSER_ROLE`         | `ROOT_SETTLER` only                                  |
| `SOLVER_ADDRESS`      | `SOLVER_ROLE`           | every full settler                                   |
| `solverExecutor` (chains.json) | `SOLVER_ROLE`  | `TAO_SETTLER` (required for wst fills); also `BASE_SETTLER` when listed |
| `BRIDGER_ADDRESS`     | `BRIDGER_ROLE`          | every full settler                                   |
| `REFUNDER_ADDRESS`    | `REFUNDER_ROLE`         | every full settler                                   |
| `PAUSER_ADDRESS`      | `PAUSER_ROLE`           | every full settler (see **Pauser key** for the rest) |
| `FEE_CLAIMER_ADDRESS` | `FEE_CLAIMER_ROLE`      | `ROOT_SETTLER` only (see **Fee claimer**)            |
| `BASE_SETTLER`        | `FUNDS_RECEIVED_CALLER` | `ROOT_SETTLER` only (same chain as root)             |

```bash
# Root settler (Base)
cast send "$ROOT_SETTLER" "grantRole(bytes32,address)" "$DEFAULT_ADMIN_ROLE" "$ALT_ADMIN_ADDRESS" \
  --rpc-url "$BASE_RPC_URL" \
  --account mainnetIntentsDeployer

cast send "$ROOT_SETTLER" "grantRole(bytes32,address)" "$PROPOSER_ROLE" "$ROOT_PUSHER_ADDRESS" \
  --rpc-url "$BASE_RPC_URL" \
  --account mainnetIntentsDeployer

# Origin settlers (Ethereum and Subtensor EVM)
grant_settler_roles "$ETH_SETTLER" "$MAINNET_RPC_URL"
grant_settler_roles "$TAO_SETTLER" "$SUBTENSOR_EVM_MAINNET_RPC_URL"

# Settlement-chain full settler on Base (skip until BASE_SETTLER is deployed)
# grant_settler_roles "$BASE_SETTLER" "$BASE_RPC_URL"
```

Revoke overlapping roles from `defaultAdmin` when dedicated keys are verified, if you are separating duties from the deployer admin.

### Solver executors (`SOLVER_ROLE`)

`grant_settler_roles` covers the solver **EOA** (`SOLVER_ADDRESS`). It does **not** grant the CREATE2 `SolverExecutor` contracts listed under `operationalRoles.solverExecutor` in `script/config/chains.json`.

For **wst** destination fills, `msg.sender` on `TaoFullSettler.fill` is the **executor**, not the solver EOA — so each executor must hold `SOLVER_ROLE` on **`TAO_SETTLER`** before the first wst fill (see `script/SOLVER_EXECUTOR.md`). Grant the same addresses on the settlement-chain full settler (`BASE_SETTLER`) when those executors are also recorded in `chains.json` for `8453` (claim does not need the role; keep grants aligned with config).

Skip until executors are deployed and `operationalRoles.solverExecutor` is populated for `964` / `8453`.

```bash
# From chains.json operationalRoles.solverExecutor on 964 / 8453 (fill after deploy)
SOLVER_EXECUTOR_1=<fill-from-chains.json>
# SOLVER_EXECUTOR_2=<fill-from-chains.json>  # when a second executor exists

for EXECUTOR in "$SOLVER_EXECUTOR_1"; do  # add "$SOLVER_EXECUTOR_2" when set
  cast send "$TAO_SETTLER" "grantRole(bytes32,address)" "$SOLVER_ROLE" "$EXECUTOR" \
    --rpc-url "$SUBTENSOR_EVM_MAINNET_RPC_URL" \
    --account mainnetIntentsDeployer
  # Uncomment once BASE_SETTLER is deployed and listed with the same executors:
  # cast send "$BASE_SETTLER" "grantRole(bytes32,address)" "$SOLVER_ROLE" "$EXECUTOR" \
  #   --rpc-url "$BASE_RPC_URL" \
  #   --account mainnetIntentsDeployer
done
```

### Pauser key (`PAUSER_ROLE`)

`pause()` is gated on `PAUSER_ROLE`; `unpause()` stays on `DEFAULT_ADMIN_ROLE`. The point is speed: the admin multisig is too slow to assemble during a live incident, while a compromised pauser can only cause downtime — it cannot unpause a broken system, and `DEFAULT_ADMIN_ROLE` remains the role admin, so it is cut off with a single `revokeRole(PAUSER_ROLE, badKey)`.

Operational requirements:

- The `pauser` entry in `script/config/chains.json` currently points at the same address as `defaultAdmin` — a functional placeholder, not the intended holder. Repoint it to a dedicated low-threshold multisig (e.g. 2-of-3) and grant that address on every contract (`ROOT_SETTLER`, each full settler, `TaoAlphaSwap`):

  ```bash
  cast send "$ROOT_SETTLER" "grantRole(bytes32,address)" "$PAUSER_ROLE" "$FAST_MULTISIG" \
    --rpc-url "$BASE_RPC_URL" \
    --account mainnetIntentsDeployer
  ```

- Optionally revoke the deploy-time admin's own pauser grant afterwards, if the admin multisig should stop being a pauser. The constructor grants `PAUSER_ROLE` to `defaultAdmin` only, so this is the address to revoke:

  ```bash
  cast send "$ROOT_SETTLER" "revokeRole(bytes32,address)" "$PAUSER_ROLE" "$DEFAULT_ADMIN" \
    --rpc-url "$BASE_RPC_URL" \
    --account mainnetIntentsDeployer
  ```

- `PAUSER_ROLE` changes contract bytecode, so **existing deployments do not have the role until they are redeployed**. Confirm `pause()` reverts for a non-pauser and succeeds for the pauser key on each fresh deployment.

### Fee claimer (`FEE_CLAIMER_ROLE`)

`RootSettler.withdrawFees` is gated on `FEE_CLAIMER_ROLE` — admin alone cannot call it. Unlike `PAUSER_ROLE`, the constructor does **not** grant this role; ops must grant it post-deploy. The `feeClaimer` entry in `script/config/chains.json` starts at `0x0`; `verify-roles` skips the check until a real address is set.

When `FEE_CLAIMER_ADDRESS` / `feeClaimer` is configured:

```bash
cast send "$ROOT_SETTLER" "grantRole(bytes32,address)" "$FEE_CLAIMER_ROLE" "$FEE_CLAIMER_ADDRESS" \
  --rpc-url "$BASE_RPC_URL" \
  --account mainnetIntentsDeployer
```

(`TaoAlphaSwap.claimFee` uses the same role name; grant it separately on that contract when needed.)

## Registry

Recreate the registry/ directory with the latest addresses, ABIs and typehashes:

```bash
make registry
```

## Notes

- Shared bash helpers (`to_bytes32`, `grant_settler_roles`, `chain_swap_router`, `set_settler_router`) live in `script/deploy-lib.sh`.
- `OpenIntent.s.sol` can auto-call `setDestinationSettler(...)` for the origin/destination pair used in a given run; it does not replace full post-deploy wiring.
- `LayerZeroFullSettler` / `TaoFullSettler` bridge escrowed USDC directly to `RootSettler` on Base (`sendParam.to`); `FUNDS_RECEIVED_CALLER` is required on `RootSettler` for the same-chain `SettlementChainFullSettler` (`BASE_SETTLER`) when it calls `fundsReceived(...)`.
- `setChainSettler(...)` is required for remote chains whose funds arrive through LayerZero compose (`1` and `964`).
- Intents with `destinationChainId` = `8453` require a fill-capable `FullSettler` on Base; defer `setDestinationSettler(8453, ...)` until that contract is deployed.
- Mainnet forge scripts use `msg.sender` as broadcaster unless the chain ID is listed in `_isTestnet()` in `script/utils/DeploymentUtils.s.sol`. Confirm the broadcast account matches your deployer, or extend `_isTestnet` for `8453`, `1`, and `964` if you rely on `PRIVATE_KEY` in CI.
- Set `layerZero.layerZeroEndpoint` and `layerZero.trustedComposeOApp` on the Base `chains.json` entry **before** deploying `RootSettler` so `lzCompose` accepts only the expected LayerZero endpoint and compose sender.
