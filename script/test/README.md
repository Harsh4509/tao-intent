# Intent creation flow test suite

Live scenarios under `script/test/` against **testnet** (default) or **mainnet**. Scenarios run **sequentially** (shared account / nonces).

**Full testing plan:** [docs/testing/README.md](../../docs/testing/README.md) · **Pre-flight:** `make preflight-testnet` or `make preflight-mainnet`

## Environment selection

Set `INTENT_ENV=testnet` (default) or `INTENT_ENV=mainnet`. This selects chain IDs, RPC URLs, quoter base URL, and private key.

| | Testnet | Mainnet |
|---|---------|---------|
| ETH origin | Sepolia (11155111) | Ethereum (1) |
| Settlement | Arbitrum Sepolia (421614) | Base (8453) |
| Subtensor | 945 | 964 |
| Mesh chains | `TESTNET_CHAINS` | `MAINNET_CHAINS` |

Contract addresses always come from [`script/config/chains.json`](../config/chains.json). On mainnet, Base (8453) is settlement-only — it has no `fullSettler` and is excluded from mesh origin/destination pairs; only Ethereum and Subtensor participate in cross-chain intents.

### Required env vars

**Testnet** (default):

- `INTENTS_PRIVATE_KEY_TESTNET`
- `SEPOLIA_RPC_URL`, `ARBITRUM_SEPOLIA_RPC_URL`, `SUBTENSOR_EVM_TESTNET_RPC_URL`
- `QUOTER_API_BASE_URL_TESTNET`

**Mainnet:**

- `INTENTS_PRIVATE_KEY_MAINNET`
- `ETH_RPC_URL`, `BASE_RPC_URL`, `SUBTENSOR_EVM_RPC_URL`
- `QUOTER_API_BASE_URL_MAINNET`

```bash
# Local mainnet example
INTENT_ENV=mainnet cd script/js && npm run test:intents:s1
```

Scenarios are organized around the Path Scenario Suite (`docs/testing/Cross-Chain Swaps Edge Cases - Paths.csv`),
where each `P##` id is a `From -> To` cell in the 7×7 asset matrix. `intent-*.ts` scenarios go through the
FullSettler open-intent flow (each opens exactly two intents); `aswap-*.ts` scenarios call `TaoAlphaSwap`
directly on Subtensor.

Two-leg intent scenarios that swap on the destination (ETH/USDC on Sepolia, TAO/wTAO/USDC on Subtensor via solver USDC, TAO substrate, or alpha stake)
wait for the first intent to fill before quoting and opening the second, so concurrent fills do not skew rates.

## Prerequisites

- `.env` at repo root with the RPC/quoter vars for your `INTENT_ENV` (see above)
- Solver infrastructure for fill scenarios
- Test wallet (`defaultAdmin` in `script/config/chains.json`) funded with USDC / native on each chain

### Stake scenarios (subnet in/out)

```bash
OPEN_INTENT_ALPHA_NETUID=1
OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY=0x0000000000000000000000000000000000000000000000000000000000001111
OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY=0x0000000000000000000000000000000000000000000000000000000000002222
```

The quoter API must have `enable_subnets = true` for Subtensor. Alpha amounts come from `subtensorData` in quote responses at runtime (not from `.env`).

`intent-p13-p14-subnet-out.ts` unstakes the wallet's current alpha stake (split in half across its two opens) on the configured netuid/hotkey/coldkey. The wallet must hold subnet stake before running it.

### aSwap scenarios (TaoAlphaSwap)

Address is read from `chains.json` `taoAlphaSwap` on the active Subtensor chain (945 testnet / 964 mainnet per `INTENT_ENV`). On **testnet**, scenarios skip (exit 0) when zero. On **mainnet**, they **fail** until set.

## Run

Quote in/out amounts are logged automatically for every HTTP and V3 quote. Set `INTENT_QUOTE_LOG=0` to disable.

```bash
cd script/js && pnpm install   # workspace installs script/js + script/test deps

# All scenarios
npm run test:intents
# or from repo root:
make test-intent-scenarios

# Single scenario
npm run test:intents:s2                 # unfillable opens (writes fixture)
npm run test:intents:s2-verify          # read-only refund check (run after s2 + refunder)
npm run test:intents:s3                 # no solver needed (expects revert)
npm run test:intents:intent-p13-p14
npm run test:intents:intent-p20-p21
npm run test:intents:intent-p27-p28
npm run test:intents:intent-p34-p35
npm run test:intents:intent-p36-p43
npm run test:intents:intent-p37-p44
npm run test:intents:intent-p38-p45
npm run test:intents:intent-p39-p46
npm run test:intents:intent-p40-p47
npm run test:intents:intent-wst-tao
npm run test:intents:intent-wst-alpha          # WST_ALPHA_NETUID=288 by default
npm run test:intents:aswap-rt-p30-p12
npm run test:intents:aswap-rt-p31-p19
npm run test:intents:aswap-rt-p32-p26
npm run test:intents:aswap-rt-p23-p11
npm run test:intents:aswap-rt-p16
npm run test:intents:aswap-p29
npm run test:intents:aswap-p22
```

## Run scenarios from GitHub Actions

Manual workflows under `.github/workflows/` (no cron). Open **Actions**, pick a workflow, click **Run workflow**.

Workflow `name`s put the path/id first and end with `— Intent Scenario` so the GitHub Actions UI (≈30-char truncations) stays readable.

| Workflow name (prefix)       | Scenario                                         |
| ---------------------------- | ------------------------------------------------ |
| S1 USDC Chain Mesh           | 12 USDC→USDC cross-chain pairs                   |
| P13/P14 Subnets→ETH/USDC     | Alpha unstake (split) → Sepolia ETH / USDC-ERC20 |
| P20/P21 TAO(EVM)→ETH/USDC    | Native TAO swap-in → Sepolia ETH / USDC-ERC20    |
| P27/P28 wTAO→ETH/USDC        | wTAO swap-in → Sepolia ETH / USDC-ERC20          |
| P34/P35 USDC(945)→ETH/USDC   | USDC on TAO → Sepolia ETH / USDC-ERC20           |
| P36/P43 →TAO substrate       | Sepolia ETH/USDC → TAO substrate free balance    |
| P37/P44 →Subnets             | Sepolia ETH/USDC → alpha stake output            |
| P38/P45 →TAO(EVM)            | Sepolia ETH/USDC → native TAO (EVM)              |
| P39/P46 →wTAO                | Sepolia ETH/USDC → wTAO on TAO                   |
| P40/P47 →USDC(945)           | Sepolia ETH/USDC → USDC on TAO                   |
| →wstTao                      | Sepolia/Ethereum ETH/USDC → wstTao               |
| →wstAlpha                    | Sepolia/Ethereum ETH/USDC → wstAlpha (`vaultFor`) |
| aSwap P30/P12 USDC↔Subnets   | TaoAlphaSwap USDC ↔ alpha                        |
| aSwap P31/P19 USDC↔TAO(EVM)  | TaoAlphaSwap USDC ↔ native TAO                   |
| aSwap P32/P26 USDC↔wTAO      | TaoAlphaSwap USDC ↔ wTAO                         |
| aSwap P23/P11 wTAO↔Subnets   | TaoAlphaSwap wTAO ↔ alpha                        |
| aSwap P16 TAO(EVM)↔Subnets   | TaoAlphaSwap native TAO ↔ alpha                  |
| aSwap P29 USDC→TAO substrate | TaoAlphaSwap USDC → substrate TAO (one-way)      |
| aSwap P22 wTAO→TAO substrate | TaoAlphaSwap wTAO → substrate TAO (one-way)      |

Manual workflows under `.github/workflows/` prompt for **testnet** or **mainnet** when you click **Run workflow**. Scheduled open-intent jobs default to testnet.

**Prerequisites (environment secrets, never repository secrets):** `testnet` environment — `SEPOLIA_RPC_URL`, `ARBITRUM_SEPOLIA_RPC_URL`, `SUBTENSOR_EVM_TESTNET_RPC_URL`, `INTENTS_PRIVATE_KEY_TESTNET`. `mainnet` environment (`main` only, needs a reviewer) — `ETH_RPC_URL`, `BASE_RPC_URL`, `SUBTENSOR_EVM_RPC_URL`, `INTENTS_PRIVATE_KEY_MAINNET`. **Repository variables:** `QUOTER_API_BASE_URL_TESTNET`, `QUOTER_API_BASE_URL_MAINNET`. Solver must be running for intent fills; `defaultAdmin` must be funded on each chain.

**Stake params** for stake-related scenarios use testnet defaults in the reusable workflow, or `OPEN_INTENT_ALPHA_*_MAINNET` GitHub vars when mainnet is selected.

**wstAlpha netuid** defaults to `288`. Set `WST_ALPHA_NETUID` locally, or the workflow input on `→wstAlpha`, to call `vaultFor` for another subnet. A zero address from the registry fails the scenario.

## Scenarios

| File                                  | Description                                                                                               |
| ------------------------------------- | --------------------------------------------------------------------------------------------------------- |
| `s1-usdc-chain-mesh.ts`               | 12 USDC→USDC pairs; poll all opens in parallel until filled or 5 min after the last open (`FILL_WAIT_MS`) |
| `intent-p13-p14-subnet-out.ts`        | Alpha unstake (wallet stake split in half) → Sepolia ETH (P13) / USDC-ERC20 (P14)                         |
| `intent-p20-p21-tao-evm-out.ts`       | Native TAO (EVM, native swap in) → Sepolia ETH (P20) / USDC-ERC20 (P21)                                   |
| `intent-p27-p28-wtao-out.ts`          | wTAO (wrapped swap in) → Sepolia ETH (P27) / USDC-ERC20 (P28)                                             |
| `intent-p34-p35-usdc-out.ts`          | USDC (Subtensor EVM) → Sepolia ETH (P34) / USDC-ERC20 (P35)                                               |
| `intent-p36-p43-tao-substrate-in.ts`  | Sepolia ETH (P36, native swap in) / USDC-ERC20 (P43) → TAO substrate free balance (transfer_tao)          |
| `intent-p37-p44-subnet-in.ts`         | Sepolia ETH (P37, native swap in) / USDC-ERC20 (P44) → alpha stake output                                 |
| `intent-p38-p45-tao-evm-in.ts`        | Sepolia ETH (P38, native swap in) / USDC-ERC20 (P45) → native TAO (EVM, no transfer_tao)                  |
| `intent-p39-p46-wtao-in.ts`           | Sepolia ETH (P39, native swap in) / USDC-ERC20 (P46) → wTAO on TAO                                        |
| `intent-p40-p47-usdc-subtensor-in.ts` | Sepolia ETH (P40, native swap in) / USDC-ERC20 (P47) → USDC on TAO                                        |
| `intent-wst-tao-in.ts`                | ETH (native swap in) / USDC-ERC20 → wstTao on Subtensor. Address is `wstTao` in `chains.json` for the env. |
| `intent-wst-alpha-in.ts`              | ETH (native swap in) / USDC-ERC20 → wstAlpha on Subtensor. Vault is `wstAlphaRegistry.vaultFor(netuid)` (`WST_ALPHA_NETUID`, default 288). A zero vault throws. |
| `aswap-rt-p30-p12-usdc-subnets.ts`    | TaoAlphaSwap USDC ↔ alpha roundtrip (needs TaoAlphaSwap configured)                                      |
| `aswap-rt-p31-p19-usdc-tao-evm.ts`    | TaoAlphaSwap USDC ↔ native TAO (EVM) roundtrip via `swapErc20ForErc20`                                    |
| `aswap-rt-p32-p26-usdc-wtao.ts`       | TaoAlphaSwap USDC ↔ wTAO roundtrip via `swapErc20ForErc20`                                                |
| `aswap-rt-p23-p11-wtao-subnets.ts`    | TaoAlphaSwap wTAO ↔ alpha roundtrip                                                                       |
| `aswap-rt-p16-tao-evm-subnets.ts`     | TaoAlphaSwap native TAO (EVM) ↔ alpha roundtrip                                                           |
| `aswap-p29-usdc-to-tao-substrate.ts`  | TaoAlphaSwap USDC → TAO substrate free balance (one-way)                                                  |
| `aswap-p22-wtao-to-tao-substrate.ts`  | TaoAlphaSwap wTAO → TAO substrate free balance (one-way)                                                  |
| `s2-refund.ts`                        | Unfillable opens (120s fill deadline) with `OPEN_INTENT_REFUND_TO` (default stage SOLVER_2); writes `fixtures/s2-refund-intents.json` (gitignored) |
| `s2-refund-verify.ts`                 | After deadline: asserts origin `Refunded` and USDC delta at fixture `refundTo` is `>= expectedRefund` (gross open amount) vs `usdcBefore` |
| `s3-fee-cap.ts`                       | `maxProtocolFeeBps` below on-chain fee → revert                                                           |

## Scripts used

- `forge script script/OpenIntent.s.sol:OpenIntent` — `runNoSwap()`, `runWithSwap()`, `runWithNativeSwap()`
- `make open-intent-direct-subtensor` — Subtensor origin via `script/js/open-intent-direct.js` (chain from `INTENT_ENV`)

Subtensor uses Node directly (Foundry limitations). Order IDs are parsed from the `Open` event in the transaction receipt (`INTENT_OPEN_RESULT` line on direct path).
