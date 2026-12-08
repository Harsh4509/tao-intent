# Deploy Runbook for Testnet

## Deploy Order

Deploy in this order:

```bash
source .env

RPC_URL=$ARBITRUM_SEPOLIA_RPC_URL make deploy-root-settler
# Update the deployed root settler address in script/config/chains.json

RPC_URL=$ARBITRUM_SEPOLIA_RPC_URL make deploy-settlementchain-settler
# Update ARB_SETTLER in script/config/chains.json, then grant FUNDS_RECEIVED_CALLER on RootSettler (see Required Root Configuration).
RPC_URL=$SEPOLIA_RPC_URL make deploy-layerzero-settler

# Update the deployed settler addresses in script/config/chains.json and in the Deployed Addresses section below.
```

### V2 mesh

The V2 settlers have their own root. A root registers one settler per origin chain (`chainSettlers`), and `lzCompose`
only accepts funds from that settler, so V1 and V2 settlers on the same chain cannot share a root.
`rootSettlerV2Address` and `fullSettlerV2` in `script/config/chains.json` hold the V2 addresses.

```bash
RPC_URL=$ARBITRUM_SEPOLIA_RPC_URL make deploy-root-settler-v2
# Update rootSettlerV2Address in script/config/chains.json (421614, 11155111, 945)

SUBTENSOR_CHAIN_ID=945 RPC_URL=$ARBITRUM_SEPOLIA_RPC_URL make deploy-settlementchain-settler-v2
SUBTENSOR_CHAIN_ID=945 RPC_URL=$SEPOLIA_RPC_URL make deploy-oft-settler-v2

# Subtensor: TaoGammaMintHelper + TaoFullSettlerV2, then helper.setSettler(settler)
RPC_URL=$SUBTENSOR_EVM_TESTNET_RPC_URL make deploy-tao-settler-v2

# Update fullSettlerV2 per chain and gammaHelper on 945 in script/config/chains.json.
```

Wire the V2 mesh exactly like V1 below (root chains and settlers, `FUNDS_RECEIVED_CALLER`, destination settlers,
router, protocol fee, roles), using the V2 root and the V2 settlers. Each mesh's destination settlers point only at
settlers of the same version.

### Sepolia gas

Sepolia charges far more for contract creation than Foundry's local EVM: a settler needs about 34M gas there,
about 7x what `forge script` simulates, so its broadcast runs out of gas. Deploy with the node's estimate instead:
take the creation bytecode (from the failed tx, or `forge script` without `--broadcast`) and send it with
`cast send --create <initcode> --gas-limit <eth_estimateGas x 1.15>`. Calls (opens, wiring) are fine with
`--skip-simulation`, which lets the node estimate.

## TAO Direct Deploy Prerequisites

`deploy-tao-settler-direct` uses `forge create`, so it does not read the chain config JSON automatically. Set these env vars first:

```bash
export RPC_URL=$SUBTENSOR_EVM_TESTNET_RPC_URL
# From script/config/chains.json (945), so the runbook cannot drift from the config.
export USDC_ADDRESS=$(jq -r '."945".usdcAddress' script/config/chains.json)
export SETTLEMENT_CHAIN_ID=421614
export SETTLEMENT_CHAIN_USDC_ADDRESS=$(jq -r '."945".settlementChainUsdcAddress' script/config/chains.json)
export WETH_ADDRESS=0x46ca12c03f61336aa9c45BE7d4299E7456b07E79
export DEFAULT_ADMIN=0x7205cA5ee434775c801Dc23090acaacc968cEa23
export ROOT_SETTLER_ADDRESS=$ROOT_SETTLER
export SUBTENSOR_CHAIN_ID=945
export STARGATE_ADAPTER=$USDC_ADDRESS
export DST_EID=40231
```

Then run:

```bash
RPC_URL=$SUBTENSOR_EVM_TESTNET_RPC_URL make deploy-tao-settler-direct
```

## Deployed Addresses

Fill in the missing settler addresses after deployment. Update chains.json accordingly.

Current testnet book (tUSDCPermit, deployed 2026-12-02).

```bash
# V1 mesh
ROOT_SETTLER=0x5a8f7F97bC2D9C58CfD9D001dBE9f080f0B2feE6
ARB_SETTLER=0xa4043F06f6468De64D7Bd97EbeAE63A997F1981B
SEPOLIA_SETTLER=0xeb77ee6DD55D3fC5Ac12582C498E4D45a1B2Ef41
TAO_SETTLER=0x037Acc3fE0B0c1dd51645088D9b125B72EF01020
TAO_ALPHA_SWAP=<taoAlphaSwap for 945 in script/config/chains.json>

# V2 mesh
ROOT_SETTLER_V2=0x3980a63177f264c82C5510b2f2478A53eeC8E7b7
ARB_SETTLER_V2=0x0266955F4d5a10705A5B1746F537E654fc930a62
SEPOLIA_SETTLER_V2=0x7731f38B20e50022D686ECa1Ef77a5C7541F8da7
TAO_SETTLER_V2=0x854db87f92BDefD139F7530b3305EB4612692a57
TAO_GAMMA_HELPER=0xf3af2fb2c658f7DbdCBc093fae73D2402A98867C
TAO_ALPHA_SWAP_V2=0x595301519336896a5D98332020F6b5074F1D9a52

# Manual bridge relayer (Subtensor -> settlement). Needs FUNDS_RECEIVED_CALLER on both roots.
BRIDGE_RELAYER_ADDRESS=0x7f9a8199751bdbc20e894b6e5c3ee6f810725fd3
```

The previous book (old tUSDC) stays deployed until its open orders are filled or refunded: root
`0x57692210e58D461b6200f7804E5648c489168d23`, settlers Arbitrum Sepolia `0xA961CE5C77043b2014fA5bBe9c763AAe909C01b2`,
Sepolia `0x78fc1Fa18C55C42BcA391BFEe8B57b623e7D99aA`, Subtensor `0xb3FcDc083cD039140e7f00045cDE42940884Fcae`.

## Environment Setup

```bash
source .env
source script/deploy-lib.sh

FUNDS_RECEIVED_CALLER_ROLE=$(cast keccak "FUNDS_RECEIVED_CALLER")
DEFAULT_ADMIN_ROLE=0x0000000000000000000000000000000000000000000000000000000000000000
PROPOSER_ROLE=$(cast keccak "PROPOSER_ROLE")
SOLVER_ROLE=$(cast keccak "SOLVER_ROLE")
BRIDGER_ROLE=$(cast keccak "BRIDGER_ROLE")
REFUNDER_ROLE=$(cast keccak "REFUNDER_ROLE")
PAUSER_ROLE=$(cast keccak "PAUSER_ROLE")
FEE_CLAIMER_ROLE=$(cast keccak "FEE_CLAIMER_ROLE")

REFUNDER_ADDRESS=0xB03E81C4407E311493247694b96fd0eBA9802D18
BRIDGER_ADDRESS=0xC44c4704195D3F1295bF42d5b6a94eCfe1eEF3AA
ROOT_PUSHER_ADDRESS=0xB6a006BF4e057014eF3dBB569926735faE9A7688
SOLVER_ADDRESS=0x5525757Ee5aA22ad0a8a7B647a1739757D7dd038
SOLVER_2_ADDRESS=0x125aaDcC9897e92eb00b82A17757f0A821081aC6
SOLVER_3_ADDRESS=0xE5679F827eC39BF957E4212aA6057CaD9630AbCa
ALT_ADMIN_ADDRESS=0x8f7b28C2A36E805F4024c1AE1e96a4B75E50A512
# Fast-reacting pause key (EOA or low-threshold multisig). Leave unset to skip the pauser grant.
PAUSER_ADDRESS=
# Fee claimer for RootSettler.withdrawFees. Not granted in the constructor; leave unset / 0x0 until configured.
FEE_CLAIMER_ADDRESS=0x7205cA5ee434775c801Dc23090acaacc968cEa23
```

## Required Root Configuration

Set the supported chains, register remote source settlers used by LayerZero compose, and authorize the settlement-chain full settler to call `fundsReceived()`.

All `cast send` calls below run on **Arbitrum Sepolia** (same chain as `RootSettler`).

### `FUNDS_RECEIVED_CALLER` for the settlement-chain full settler

`SettlementChainFullSettler` (`ARB_SETTLER`) bridges escrowed USDC to `RootSettler` on the same chain and then calls `RootSettler.fundsReceived(...)`. Grant `FUNDS_RECEIVED_CALLER` on `RootSettler` to `ARB_SETTLER` only — origin-chain settlers (`SEPOLIA_SETTLER`, `TAO_SETTLER`) arrive via LayerZero compose and do not need this role. The manual bridge relayer (`BRIDGE_RELAYER_ADDRESS`) also needs it: LayerZero no longer delivers Subtensor testnet packets, and the relayer replays them as `transfer` + `fundsReceived`.

```bash
cast send "$ROOT_SETTLER" "grantRole(bytes32,address)" "$FUNDS_RECEIVED_CALLER_ROLE" "$ARB_SETTLER" \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"
```

### Supported chains and remote settlers

```bash
cast send "$ROOT_SETTLER" "setSupportedChains(uint256[])" "[421614,11155111,945]" \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"

cast send "$ROOT_SETTLER" "setChainSettler(uint256,address)" 11155111 "$SEPOLIA_SETTLER" \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"

cast send "$ROOT_SETTLER" "setChainSettler(uint256,address)" 945 "$TAO_SETTLER" \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"
```

## Required Destination Settler Configuration

Each origin settler must know the destination settler address for every destination chain you want to support.

### Arbitrum Settler

```bash
cast send "$ARB_SETTLER" "setDestinationSettler(uint256,bytes32)" 11155111 "$(to_bytes32 "$SEPOLIA_SETTLER")" \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"

cast send "$ARB_SETTLER" "setDestinationSettler(uint256,bytes32)" 945 "$(to_bytes32 "$TAO_SETTLER")" \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"
```

### Sepolia Settler

```bash
cast send "$SEPOLIA_SETTLER" "setDestinationSettler(uint256,bytes32)" 421614 "$(to_bytes32 "$ARB_SETTLER")" \
  --rpc-url "$SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"

cast send "$SEPOLIA_SETTLER" "setDestinationSettler(uint256,bytes32)" 945 "$(to_bytes32 "$TAO_SETTLER")" \
  --rpc-url "$SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"
```

### TAO Settler

```bash
cast send "$TAO_SETTLER" "setDestinationSettler(uint256,bytes32)" 421614 "$(to_bytes32 "$ARB_SETTLER")" \
  --rpc-url "$SUBTENSOR_EVM_TESTNET_RPC_URL" \
  --private-key "$PRIVATE_KEY"

cast send "$TAO_SETTLER" "setDestinationSettler(uint256,bytes32)" 11155111 "$(to_bytes32 "$SEPOLIA_SETTLER")" \
  --rpc-url "$SUBTENSOR_EVM_TESTNET_RPC_URL" \
  --private-key "$PRIVATE_KEY"
```

## Router Configuration

Set `uniswapV3.swapRouter` from `script/config/chains.json` on every testnet full settler so swap-based opens and fills work.

```bash
set_settler_router 421614 "$ARB_SETTLER" "$ARBITRUM_SEPOLIA_RPC_URL"
set_settler_router 11155111 "$SEPOLIA_SETTLER" "$SEPOLIA_RPC_URL"
set_settler_router 945 "$TAO_SETTLER" "$SUBTENSOR_EVM_TESTNET_RPC_URL"
```

## Protocol Fee Configuration

Each `FullSettler` exposes `protocolFeeBps`: basis points of `inputAmount` deducted at `open()` and credited to `balanceInFees`. New deployments default to `0`. Set the product protocol fee (**30 bps / 0.3%**) before running production-like intent tests. Requires `DEFAULT_ADMIN_ROLE` on each settler.

```bash
PROTOCOL_FEE_BPS=30

cast send "$ARB_SETTLER" "setProtocolFeeBps(uint16)" "$PROTOCOL_FEE_BPS" \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"

cast send "$SEPOLIA_SETTLER" "setProtocolFeeBps(uint16)" "$PROTOCOL_FEE_BPS" \
  --rpc-url "$SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"

cast send "$TAO_SETTLER" "setProtocolFeeBps(uint16)" "$PROTOCOL_FEE_BPS" \
  --rpc-url "$SUBTENSOR_EVM_TESTNET_RPC_URL" \
  --private-key "$PRIVATE_KEY"
```

Verify:

```bash
cast call "$ARB_SETTLER" "protocolFeeBps()(uint16)" --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL"
cast call "$SEPOLIA_SETTLER" "protocolFeeBps()(uint16)" --rpc-url "$SEPOLIA_RPC_URL"
cast call "$TAO_SETTLER" "protocolFeeBps()(uint16)" --rpc-url "$SUBTENSOR_EVM_TESTNET_RPC_URL"
```

Users opening intents can cap the fee with `maxProtocolFeeBps` in order data; `type(uint16).max` accepts any admin fee.

## LayerZero Compose Gas Limit

These are optional if you are happy with the default of `200000`, but they can still be set explicitly.

```bash
cast send "$SEPOLIA_SETTLER" "setLzComposeGasLimit(uint128)" 200000 \
  --rpc-url "$SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"

cast send "$TAO_SETTLER" "setLzComposeGasLimit(uint128)" 200000 \
  --rpc-url "$SUBTENSOR_EVM_TESTNET_RPC_URL" \
  --private-key "$PRIVATE_KEY"
```

## Operational Role Grants

Grant dedicated operational keys on every deployed contract. The deployer (`defaultAdmin`) already receives admin, bridger, refunder, and pauser roles at deploy; use this section to wire the testnet keys from **Environment Setup** above. `grant_settler_roles` grants `SOLVER_ROLE`, `BRIDGER_ROLE`, `REFUNDER_ROLE`, and `PAUSER_ROLE` — including the dedicated refunder key (`REFUNDER_ADDRESS`); the pauser grant is skipped when `PAUSER_ADDRESS` is unset. CI (`script/verify-roles.sh`) checks those operational grants, including `pauser`, when `operationalRoles` is set in `chains.json`.

| Variable              | Role                    | Contracts                                            |
| --------------------- | ----------------------- | ---------------------------------------------------- |
| `ALT_ADMIN_ADDRESS`   | `DEFAULT_ADMIN_ROLE`    | `ROOT_SETTLER` and every full settler                |
| `ROOT_PUSHER_ADDRESS` | `PROPOSER_ROLE`         | `ROOT_SETTLER` only                                  |
| `SOLVER_ADDRESS`      | `SOLVER_ROLE`           | every full settler                                   |
| `solverExecutor` (chains.json) | `SOLVER_ROLE`  | `TAO_SETTLER` (required for wst fills); also `ARB_SETTLER` when listed |
| `BRIDGER_ADDRESS`     | `BRIDGER_ROLE`          | every full settler                                   |
| `ARB_SETTLER`         | `FUNDS_RECEIVED_CALLER` | `ROOT_SETTLER` only (same chain)                     |
| `REFUNDER_ADDRESS`    | `REFUNDER_ROLE`         | every full settler                                   |
| `PAUSER_ADDRESS`      | `PAUSER_ROLE`           | every full settler (see **Pauser key** for the rest) |
| `FEE_CLAIMER_ADDRESS` | `FEE_CLAIMER_ROLE`      | `ROOT_SETTLER` only (see **Fee claimer**)            |

```bash
# Root settler (Arbitrum Sepolia)
cast send "$ROOT_SETTLER" "grantRole(bytes32,address)" "$DEFAULT_ADMIN_ROLE" "$ALT_ADMIN_ADDRESS" \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"

cast send "$ROOT_SETTLER" "grantRole(bytes32,address)" "$PROPOSER_ROLE" "$ROOT_PUSHER_ADDRESS" \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"

# Full settlers on every origin / settlement chain
grant_settler_roles "$ARB_SETTLER" "$ARBITRUM_SEPOLIA_RPC_URL"
grant_settler_roles "$SEPOLIA_SETTLER" "$SEPOLIA_RPC_URL"
grant_settler_roles "$TAO_SETTLER" "$SUBTENSOR_EVM_TESTNET_RPC_URL"
```

### Solver executors (`SOLVER_ROLE`)

`grant_settler_roles` covers the solver **EOAs** (`SOLVER_ADDRESS` / `_2` / `_3`). It does **not** grant the CREATE2 `SolverExecutor` contracts listed under `operationalRoles.solverExecutor` in `script/config/chains.json`.

For **wst** destination fills, `msg.sender` on `TaoFullSettler.fill` is the **executor**, not the solver EOA — so each executor must hold `SOLVER_ROLE` on **`TAO_SETTLER`** before the first wst fill (see `script/SOLVER_EXECUTOR.md`). Grant the same addresses on the settlement-chain full settler (`ARB_SETTLER`) when those executors are also recorded in `chains.json` for `421614` (claim does not need the role; keep grants aligned with config).

```bash
# From chains.json operationalRoles.solverExecutor on 945 / 421614
SOLVER_EXECUTOR_1=0x269019a3334DBBE5E6c01999d988656BF7B1bF0B
SOLVER_EXECUTOR_2=0x15218041ea54fe1Fb53ae9b980e4A0Bc72503791

for EXECUTOR in "$SOLVER_EXECUTOR_1" "$SOLVER_EXECUTOR_2"; do
  cast send "$TAO_SETTLER" "grantRole(bytes32,address)" "$SOLVER_ROLE" "$EXECUTOR" \
    --rpc-url "$SUBTENSOR_EVM_TESTNET_RPC_URL" \
    --private-key "$PRIVATE_KEY"
  cast send "$ARB_SETTLER" "grantRole(bytes32,address)" "$SOLVER_ROLE" "$EXECUTOR" \
    --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
    --private-key "$PRIVATE_KEY"
done
```

### Pauser key (`PAUSER_ROLE`)

`pause()` is gated on `PAUSER_ROLE`; `unpause()` stays on `DEFAULT_ADMIN_ROLE`, so a compromised pauser can only cause downtime and never resume a broken system. `DEFAULT_ADMIN_ROLE` is the role admin, so revoking is a single `revokeRole(PAUSER_ROLE, badKey)`.

The `pauser` entry in `script/config/chains.json` currently points at the same address as `defaultAdmin` (a functional placeholder). Repoint it to a dedicated low-threshold multisig (e.g. 2-of-3) and grant that address `PAUSER_ROLE` on **`ROOT_SETTLER`, every full settler, and `TAO_ALPHA_SWAP`** — `grant_settler_roles` only reaches the full settlers, so the other two need an explicit `grantRole`. Optionally revoke the admin's own pauser grant afterwards. `PAUSER_ROLE` changes contract bytecode, so existing deployments do not have the role until redeployed.

### Fee claimer (`FEE_CLAIMER_ROLE`)

`RootSettler.withdrawFees` is gated on `FEE_CLAIMER_ROLE` — admin alone cannot call it. The constructor does **not** grant this role. The `feeClaimer` entry in `script/config/chains.json` starts at `0x0`; `verify-roles` skips until a real address is set.

When `FEE_CLAIMER_ADDRESS` / `feeClaimer` is configured:

```bash
cast send "$ROOT_SETTLER" "grantRole(bytes32,address)" "$FEE_CLAIMER_ROLE" "$FEE_CLAIMER_ADDRESS" \
  --rpc-url "$ARBITRUM_SEPOLIA_RPC_URL" \
  --private-key "$PRIVATE_KEY"
```

## Registry

Recreate the registry/ directory with the latest addresses, ABIs and typehashes:

```bash
make registry
```

## Notes

- Shared bash helpers (`to_bytes32`, `grant_settler_roles`, `chain_swap_router`, `set_settler_router`) live in `script/deploy-lib.sh`.
- `OpenIntent.s.sol` can auto-call `setDestinationSettler(...)` for the specific origin/destination pair you use in that run, but it does not replace full post-deploy network wiring.
- `FUNDS_RECEIVED_CALLER` on `RootSettler` must be granted to the settlement-chain full settler (`ARB_SETTLER` on testnet) so it can call `fundsReceived(...)` after a same-chain bridge. See **Required Root Configuration**.
- `setChainSettler(...)` is required for remote chains whose funds arrive through LayerZero compose.
