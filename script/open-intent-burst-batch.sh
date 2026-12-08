#!/usr/bin/env bash
#
# Open multiple no-swap intents on one origin chain in a single EIP-7702 batch tx.
# Unlike open-intent-burst.sh, this does not run independent random opens across
# potentially different chains; it builds one batch so every open lands in the
# same origin-chain transaction/block. The repeated open() calls use identical
# order calldata; FullSettler assigns distinct intent IDs via its order nonce.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CHAINS_CONFIG_PATH="$REPO_ROOT/script/config/chains.json"
INTENT_COUNT=10
AMOUNT_MODE=smallest
UNFILLABLE=false
UNPROFITABLE=false
ORIGIN_ID=""
DEST_ID=""
AMOUNT=""

cd "$REPO_ROOT"

if [ -f .env ]; then
  set -a
  source .env
  set +a
fi

source "$SCRIPT_DIR/open-intent-chains.sh"
# Chain arrays are loaded by require_open_intent_env below, after arg parsing,
# so --help works without jq or a readable chains config.

usage() {
  cat <<'USAGE'
Usage: script/open-intent-burst-batch.sh [options]

Opens COUNT no-swap intents on one randomly selected origin chain in one EIP-7702
batch transaction. All open() calls therefore land in the same transaction/block.

Options:
  --intent-count COUNT       Number of intents to open. Default: 10.
  --origin-chain-id CHAIN_ID Force origin chain.
  --destination-chain-id ID  Force destination chain. Must differ from origin.
  --amount AMOUNT           USDC amount per intent, 6 decimals.
  --random-amount           Pick a random configured amount instead of the smallest.
  --unfillable              Use quoter, but request 2x the quoted output amount.
  --unprofitable            Use quoter, but request +10% of the quoted output amount
                            (fillable on paper, unprofitable for the solver).
  --batch-executor ADDRESS  Override the configured BatchExecutor address.
  --deploy-batch-executor   Deploy BatchExecutor if no override/config address is set.
  -h, --help                Show this help.

Requires jq, forge, PRIVATE_KEY, QUOTER_API_BASE_URL_TESTNET or QUOTER_API_BASE_URL_MAINNET (per INTENT_ENV), and the selected origin RPC URL.
BatchExecutor is read from BATCH_EXECUTOR_ADDRESS or script/config/chains.json.
Use --deploy-batch-executor only to bootstrap a missing chain config value.
USAGE
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --intent-count)
      if [ "$#" -lt 2 ]; then
        echo "Error: --intent-count requires a value" >&2
        exit 1
      fi
      INTENT_COUNT="$2"
      shift 2
      ;;
    --intent-count=*)
      INTENT_COUNT="${1#*=}"
      shift
      ;;
    --origin-chain-id)
      ORIGIN_ID="$2"
      shift 2
      ;;
    --origin-chain-id=*)
      ORIGIN_ID="${1#*=}"
      shift
      ;;
    --destination-chain-id)
      DEST_ID="$2"
      shift 2
      ;;
    --destination-chain-id=*)
      DEST_ID="${1#*=}"
      shift
      ;;
    --amount)
      AMOUNT="$2"
      shift 2
      ;;
    --amount=*)
      AMOUNT="${1#*=}"
      shift
      ;;
    --random-amount)
      AMOUNT_MODE=random
      shift
      ;;
    --unfillable)
      UNFILLABLE=true
      shift
      ;;
    --unprofitable)
      UNPROFITABLE=true
      shift
      ;;
    --batch-executor)
      export BATCH_EXECUTOR_ADDRESS="$2"
      shift 2
      ;;
    --batch-executor=*)
      export BATCH_EXECUTOR_ADDRESS="${1#*=}"
      shift
      ;;
    --deploy-batch-executor)
      export OPEN_INTENT_DEPLOY_BATCH_EXECUTOR=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "Error: unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ ! "$INTENT_COUNT" =~ ^[1-9][0-9]*$ ]]; then
  echo "Error: --intent-count must be a positive integer, got: $INTENT_COUNT" >&2
  exit 1
fi

if [ "$UNFILLABLE" = true ] && [ "$UNPROFITABLE" = true ]; then
  echo "Error: --unfillable and --unprofitable are mutually exclusive" >&2
  exit 1
fi

for cmd in jq forge node; do
  if ! command -v "$cmd" >/dev/null 2>&1; then
    echo "Error: $cmd is not installed" >&2
    exit 1
  fi
done

require_open_intent_env

AMOUNTS=(1000000 2000000 5000000)

chain_index() {
  local chain_id="$1"
  local i
  for i in "${!CHAIN_IDS[@]}"; do
    if [ "${CHAIN_IDS[$i]}" = "$chain_id" ]; then
      echo "$i"
      return 0
    fi
  done
  return 1
}

origin_chain_index() {
  local chain_id="$1"
  local allowed_chain_id
  for allowed_chain_id in "${ORIGIN_CHAIN_IDS[@]}"; do
    if [ "$allowed_chain_id" = "$chain_id" ]; then
      chain_index "$chain_id"
      return 0
    fi
  done
  return 1
}

read_chain_address() {
  local chain_id="$1"
  local json_key="$2"
  jq -e -r --arg cid "$chain_id" --arg k "$json_key" \
    '.[$cid] // error("Missing chain " + $cid) | .[$k] // error("Missing " + $k + " for chain " + $cid)' \
    "$CHAINS_CONFIG_PATH"
}

mul_u256_by_2() {
  local value="$1"
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    echo "Error: expected unsigned integer, got: $value" >&2
    return 1
  fi

  node -e 'console.log((BigInt(process.argv[1]) * 2n).toString())' "$value"
}

mul_u256_by_110_percent() {
  local value="$1"
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    echo "Error: expected unsigned integer, got: $value" >&2
    return 1
  fi

  node -e 'console.log((BigInt(process.argv[1]) * 110n / 100n).toString())' "$value"
}

smallest_amount() {
  local min="${AMOUNTS[0]}"
  local amount
  for amount in "${AMOUNTS[@]}"; do
    if [ "$amount" -lt "$min" ]; then
      min="$amount"
    fi
  done
  echo "$min"
}

if [ -z "$ORIGIN_ID" ]; then
  ORIGIN_ID="${ORIGIN_CHAIN_IDS[$((RANDOM % ${#ORIGIN_CHAIN_IDS[@]}))]}"
  origin_idx="$(chain_index "$ORIGIN_ID")"
else
  if ! origin_idx="$(origin_chain_index "$ORIGIN_ID")"; then
    echo "Error: unsupported origin chain id: $ORIGIN_ID" >&2
    exit 1
  fi
fi

if [ -z "$DEST_ID" ]; then
  dest_idx=$((RANDOM % ${#CHAIN_IDS[@]}))
  while [ "${CHAIN_IDS[$dest_idx]}" = "$ORIGIN_ID" ]; do
    dest_idx=$((RANDOM % ${#CHAIN_IDS[@]}))
  done
  DEST_ID="${CHAIN_IDS[$dest_idx]}"
else
  if ! dest_idx="$(chain_index "$DEST_ID")"; then
    echo "Error: unsupported destination chain id: $DEST_ID" >&2
    exit 1
  fi
fi

if [ "$DEST_ID" = "$ORIGIN_ID" ]; then
  echo "Error: destination chain must differ from origin chain" >&2
  exit 1
fi

if [ -z "$AMOUNT" ]; then
  if [ "$AMOUNT_MODE" = "random" ]; then
    AMOUNT="${AMOUNTS[$((RANDOM % ${#AMOUNTS[@]}))]}"
  else
    AMOUNT="$(smallest_amount)"
  fi
fi

if [[ ! "$AMOUNT" =~ ^[1-9][0-9]*$ ]]; then
  echo "Error: --amount must be a positive integer, got: $AMOUNT" >&2
  exit 1
fi

rpc_var="${RPC_VARS[$origin_idx]}"
rpc_url="${!rpc_var}"
origin_asset_address="$(read_chain_address "$ORIGIN_ID" usdcAddress)"
dest_usdc_address="$(read_chain_address "$DEST_ID" usdcAddress)"
dest_asset_address="$dest_usdc_address"
dest_output_weth=false

if is_weth_swap_eligible_chain "$DEST_ID" && [ $((RANDOM % 2)) -eq 0 ]; then
  dest_output_weth=true
  dest_asset_address="$(read_chain_address "$DEST_ID" wETH)"
fi

quoter_cmd=(
  node "$REPO_ROOT/script/js/quoter-api.js" output-amount
  --origin-chain-id "$ORIGIN_ID"
  --destination-chain-id "$DEST_ID"
  --amount "$AMOUNT"
  --input-asset-address "$origin_asset_address"
  --output-asset-address "$dest_asset_address"
  --base-url "$QUOTER_API_BASE_URL"
)

echo "Selected:"
echo "  Origin: ${CHAIN_NAMES[$origin_idx]} ($ORIGIN_ID)"
echo "  Destination: ${CHAIN_NAMES[$dest_idx]} ($DEST_ID)"
echo "  Intent count: $INTENT_COUNT"
echo "  Amount per intent: $AMOUNT (USDC 6 decimals)"
echo "  Origin input asset: $origin_asset_address"
echo "  Destination output asset: $dest_asset_address"
echo "  Destination output mode: $([ "$dest_output_weth" = true ] && echo WETH || echo USDC)"
echo "  RPC var: $rpc_var"
echo "  Quoter base URL: $QUOTER_API_BASE_URL"
echo

if ! quoted_output_amount="$("${quoter_cmd[@]}")"; then
  echo "Error: quoter failed for origin $ORIGIN_ID -> destination $DEST_ID with amount $AMOUNT" >&2
  exit 1
fi

if [[ ! "$quoted_output_amount" =~ ^[0-9]+$ ]]; then
  echo "Error: quoter returned a non-integer output amount: $quoted_output_amount" >&2
  exit 1
fi

if [ "$UNFILLABLE" = true ]; then
  OPEN_INTENT_OUTPUT_AMOUNT="$(mul_u256_by_2 "$quoted_output_amount")"
elif [ "$UNPROFITABLE" = true ]; then
  OPEN_INTENT_OUTPUT_AMOUNT="$(mul_u256_by_110_percent "$quoted_output_amount")"
  echo
  echo "================================================================================"
  echo "UNPROFITABLE MODE: requested output is 10% above quoter - unprofitable for solver"
  echo "  Quoted output amount (fair):      $quoted_output_amount"
  echo "  Open intent output amount (+10%): $OPEN_INTENT_OUTPUT_AMOUNT"
  echo "================================================================================"
  echo
else
  OPEN_INTENT_OUTPUT_AMOUNT="$quoted_output_amount"
fi

export OPEN_INTENT_BATCH_COUNT="$INTENT_COUNT"
export OPEN_INTENT_DESTINATION_CHAIN_ID="$DEST_ID"
export OPEN_INTENT_AMOUNT="$AMOUNT"
export OPEN_INTENT_OUTPUT_AMOUNT
if [ "$dest_output_weth" = true ]; then
  export OPEN_INTENT_OUTPUT_TOKEN="$dest_asset_address"
else
  unset OPEN_INTENT_OUTPUT_TOKEN 2>/dev/null || true
fi

echo "Quoted:"
echo "  Quoted output amount: $quoted_output_amount"
echo "  Open intent output amount: $OPEN_INTENT_OUTPUT_AMOUNT"
if [ "$UNFILLABLE" = true ]; then
  echo "  Mode: unfillable"
elif [ "$UNPROFITABLE" = true ]; then
  echo "  Mode: fillable quote, +10% output (solver unprofitability test)"
else
  echo "  Mode: fillable"
fi
echo "  BatchExecutor override: ${BATCH_EXECUTOR_ADDRESS:-none}"
echo "  Deploy BatchExecutor if missing: ${OPEN_INTENT_DEPLOY_BATCH_EXECUTOR:-false}"
echo

forge_args=(
  script/OpenIntentBurstBatch.s.sol:OpenIntentBurstBatch
  --sig "runNoSwapBatch()"
  --rpc-url "$rpc_url"
  --broadcast
  --non-interactive
  --private-key "$PRIVATE_KEY"
)

if is_subtensor_chain "$ORIGIN_ID"; then
  forge_args+=(--evm-version london)
elif [ "$ORIGIN_ID" = 11155111 ]; then
  # Sepolia runs Glamsterdam: prague (foundry.toml) misprices storage, and revm's amsterdam still
  # sizes a swap open at ~230k vs the node's ~497k, hence the 3x margin.
  forge_args+=(--evm-version amsterdam --gas-estimate-multiplier 300)
fi

source "$SCRIPT_DIR/open-intent-lib.sh"

forge_output="$(mktemp)"
trap 'rm -f "$forge_output"' EXIT

if ! forge script "${forge_args[@]}" 2>&1 | tee "$forge_output"; then
  exit 1
fi

print_open_results_from_forge_run \
  "OpenIntentBurstBatch.s.sol" "$ORIGIN_ID" "runNoSwapBatch" "$(cat "$forge_output")"
