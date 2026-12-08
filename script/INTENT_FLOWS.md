# Intent flows: Open, send, fill

**Testing with swap:** Do open (with swap) and fill (with swap) on **Sepolia** — it's the only chain with the swapper. WETH/USDC pool fee is **10_000** (1%). Addresses in `script/config/chains.json`.

---

## 1. Open intent

Run on the **origin** chain (script uses `OPEN_INTENT_AMOUNT` in USDC 6 decimals; default 100 USDC).

### No swap (user pays USDC)

```bash
# e.g. origin = Sepolia
forge script script/OpenIntent.s.sol:OpenIntent --sig "runNoSwap()" \
  --rpc-url $SEPOLIA_RPC_URL --broadcast --private-key $PRIVATE_KEY
```

Optional: `OPEN_INTENT_AMOUNT=10000000` (10 USDC).

For **Subtensor (chain 945)** origin, use the direct path instead of `forge script`:

```bash
# Required env vars:
# SUBTENSOR_EVM_TESTNET_RPC_URL, PRIVATE_KEY, OPEN_INTENT_DESTINATION_CHAIN_ID, OPEN_INTENT_AMOUNT
# Optional: OPEN_INTENT_OUTPUT_AMOUNT (defaults to input * 97%), OPEN_INTENT_OUTPUT_TOKEN
make open-intent-direct-subtensor
```

Direct path behavior: (1) mints deficit USDC to user when needed, (2) approves USDC to FullSettler when needed, then (3) calls `FullSettler.open(...)` (no swap).

### With swap (user pays input token → USDC)

Set the input token (e.g. wETH) and amount from quoter (e.g. `script/js/quote-v3.js`). Sepolia has WETH/USDC pool, fee 10_000.

```bash
export OPEN_INTENT_AMOUNT=10000000
export OPEN_INTENT_SWAP_INPUT_AMOUNT=228575600566
export OPEN_INTENT_INPUT_TOKEN=0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14   # Sepolia WETH
export OPEN_INTENT_POOL_FEE=10000

forge script script/OpenIntent.s.sol:OpenIntent --sig "runWithSwap()" \
  --rpc-url $SEPOLIA_RPC_URL --broadcast --private-key $PRIVATE_KEY
```

### Round-robin (no swap, multiple chains)

Run open intents in round-robin across Sepolia, Arbitrum Sepolia, and Subtensor with a 15-minute delay between each call and round-robin USDC amounts. Each run fetches `OPEN_INTENT_OUTPUT_AMOUNT` from `script/js/quoter-api.js`. When origin is Subtensor, the script uses direct Node execution (`make open-intent-direct-subtensor`) instead of `forge script`. The script runs indefinitely until stopped (e.g. Ctrl+C):

```bash
make open-intent-round-robin
```

Prerequisites: set `SEPOLIA_RPC_URL`, `ARBITRUM_SEPOLIA_RPC_URL`, `SUBTENSOR_EVM_TESTNET_RPC_URL`, `PRIVATE_KEY`, and `QUOTER_API_BASE_URL_TESTNET` (e.g. in `.env`).

### Random once (no swap, one run)

Run a single open-intent call with random origin, random destination (different from origin), and random USDC amount. When origin is Subtensor, the script uses direct Node execution (`make open-intent-direct-subtensor`) instead of `forge script`:

```bash
make open-intent-random-once
```

Prerequisites: set `SEPOLIA_RPC_URL`, `ARBITRUM_SEPOLIA_RPC_URL`, `SUBTENSOR_EVM_TESTNET_RPC_URL`, `PRIVATE_KEY`, and `QUOTER_API_BASE_URL_TESTNET` (e.g. in `.env`).

### wst destination (USDC on Ethereum → wst on Subtensor)

These examples **open** an intent only. They do not fill it.

Settlers do not mint or burn vault shares. `outputToken` is the vault ERC-20 on Subtensor; fill is a normal `transferFrom` of that token. Do not set `OPEN_INTENT_SUBTENSOR_OPERATION` (leave `subtensorData` empty). There is no wst `SubtensorOperation`.

Selling wst is not an intent origin. Redeem the vault first, then open a normal USDC, TAO, or alpha intent. Solvers do not fill wst orders through TaoAlphaSwap.

Wst fills on the reference path in this repo go through **`SolverExecutor`** and **`WstFillCallBuilder`**. Solver-facing usage (approve → build → execute → sweep): **[`docs/solver-executor-usage.md`](../docs/solver-executor-usage.md)**. Deploy and batch semantics: **`script/SOLVER_EXECUTOR.md`**. The recorded filler is the **executor** address, not the solver EOA.

**Units.** `OPEN_INTENT_AMOUNT` is origin USDC (6 decimals). `OPEN_INTENT_OUTPUT_AMOUNT` for wst is **18-decimal token wei** (`token wei = vault units × 1e9`). Vault `minUnitsOut` is RAO-scale and is not an order field.

**Do not omit `OPEN_INTENT_OUTPUT_AMOUNT`.** The scripts default it to ~97% of the USDC input. That number is USDC-scale and is wrong for an 18-decimal wst output. The real amount must come from a quote. `1000000000000000000` below is **1 token**, a placeholder only.

Round-robin and random-once stay USDC-only. Pass the vault with `OPEN_INTENT_OUTPUT_TOKEN` on `runNoSwap()`.

Testnet (chain **945**). `wstAlphaRegistry` is from `script/config/chains.json`. The netuid 288 vault below is registered on this registry.

| | Address |
|--|---------|
| `wstAlphaRegistry` | `0xCCd556d05E536976B234bAD879bf919586fA842E` |
| wstTao proxy | `0xdE232C237b1b921b5fD11DffdA76a197CA37a6Fd` |
| wstAlpha, netuid 288 | `0xA0D86F7fAFbA6E9108aC0CDefc16d89a10D17d91` |

wstTao (testnet):

```bash
export OPEN_INTENT_DESTINATION_CHAIN_ID=945
export OPEN_INTENT_AMOUNT=10000000                                          # 10 USDC in
export OPEN_INTENT_OUTPUT_TOKEN=0xdE232C237b1b921b5fD11DffdA76a197CA37a6Fd  # wstTao proxy
export OPEN_INTENT_OUTPUT_AMOUNT=1000000000000000000                        # placeholder: 1 token wei
# do not set OPEN_INTENT_SUBTENSOR_OPERATION

forge script script/OpenIntent.s.sol:OpenIntent --sig "runNoSwap()" \
  --rpc-url $SEPOLIA_RPC_URL --broadcast --private-key $PRIVATE_KEY
```

wstAlpha, netuid 288 (testnet):

```bash
export OPEN_INTENT_DESTINATION_CHAIN_ID=945
export OPEN_INTENT_AMOUNT=10000000                                          # 10 USDC in
export OPEN_INTENT_OUTPUT_TOKEN=0xA0D86F7fAFbA6E9108aC0CDefc16d89a10D17d91  # wstAlpha netuid 288
export OPEN_INTENT_OUTPUT_AMOUNT=1000000000000000000                        # placeholder: 1 token wei
# do not set OPEN_INTENT_SUBTENSOR_OPERATION

forge script script/OpenIntent.s.sol:OpenIntent --sig "runNoSwap()" \
  --rpc-url $SEPOLIA_RPC_URL --broadcast --private-key $PRIVATE_KEY
```

Mainnet (chain **964**) uses the same variables. No wstTao proxy is published in that token list — set `OPEN_INTENT_OUTPUT_TOKEN` to the deployed proxy (or `vaultFor(netuid)` for wstAlpha). Do not guess the address.

---

## 2. Send funds to settlement chain

Call on the **origin** settler (FullSettler address for the chain you opened on). LayerZero settlers need native token for the bridge fee.

```bash
export BUNDLE_ID=1
export PAYMENT_AMOUNT=10000000
export FEE_AMOUNT=0

# Sepolia (LayerZero) — include gas for bridge
cast send 0xA70762a196102da8379f384EE6e21fC52D736e33 "sendFundsToSettlementChain(uint256,uint256,uint256)" $BUNDLE_ID $PAYMENT_AMOUNT $FEE_AMOUNT \
  --value 0.1ether --rpc-url $SEPOLIA_RPC_URL --private-key $PRIVATE_KEY

# Arbitrum Sepolia (SettlementChain — no value)
cast send 0xe64BbFb20Ae71bbEE6c5952379D0d2EF5ffcFb6e "sendFundsToSettlementChain(uint256,uint256,uint256)" $BUNDLE_ID $PAYMENT_AMOUNT $FEE_AMOUNT \
  --rpc-url $ARBITRUM_SEPOLIA_RPC_URL --private-key $PRIVATE_KEY
```

---

## 3. Fill intent

Run on the **destination** chain. First prepare `orderId` and `originData` (and for with-swap, `fillerData`), then call the script.

### Prepare orderId + originData

Recipient as bytes32: `0x0000...00` + recipient address (lowercase, 20 bytes). Example: defaultAdmin `0x7205cA5ee434775c801Dc23090acaacc968cEa23` → `0x0000000000000000000000007205ca5ee434775c801dc23090acaacc968cea23`.

```bash
RECIPIENT_B32=0x0000000000000000000000007205ca5ee434775c801dc23090acaacc968cea23

forge script script/FillIntent.s.sol:FillIntent \
  --sig "runPrepareOrderData(address,uint32,address,uint256,address,uint256,uint256,uint256,bytes32,address)" \
  0x7205cA5ee434775c801Dc23090acaacc968cEa23 \
  $(($(date +%s) + 86400)) \
  0x3253a335E7bFfB4790Aa4C25C4250d206E9b9773 \
  10000000 \
  0x2f6f07cdcf3588944bf4c42ac74ff24bf56e7590 \
  10000000 \
  421614 \
  11155111 \
  $RECIPIENT_B32 \
  0xA70762a196102da8379f384EE6e21fC52D736e33 \
  -vvv
```

Copy **orderId** and **originData** from the output. (Addresses above: user, Arbitrum Sepolia USDC, Sepolia USDC, Sepolia FullSettler — for origin 421614 → destination 11155111.)

### Prepare fillerData (fill with swap only)

Only needed for fill-with-swap (Sepolia; WETH/USDC pool fee 10_000).

```bash
forge script script/FillIntent.s.sol:FillIntent \
  --sig "runPrepareFillerData(uint24,address,uint256,address)" \
  10000 \
  0xfFf9976782d46CC05630D1f6eBAb18b2324d6B14 \
  228550491765 \
  0x7205cA5ee434775c801Dc23090acaacc968cEa23 \
  -vvv
```

Copy **fillerData**.

### No swap

```bash
forge script script/FillIntent.s.sol:FillIntent \
  --sig "runNoSwap(bytes32,bytes)" \
  <orderId> <originData> \
  --rpc-url $DESTINATION_RPC_URL --broadcast --private-key $PRIVATE_KEY
```

### With swap

```bash
forge script script/FillIntent.s.sol:FillIntent \
  --sig "runWithSwap(bytes32,bytes,bytes)" \
  <orderId> <originData> <fillerData> \
  --rpc-url $DESTINATION_RPC_URL --broadcast --private-key $PRIVATE_KEY
```

Use the destination chain RPC (e.g. Sepolia for fill-with-swap; solver must have WETH and approve the settler).
