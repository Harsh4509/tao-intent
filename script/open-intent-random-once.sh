#!/usr/bin/env bash
#
# Open one intent by randomly selecting:
# - origin chain (Sepolia / Arbitrum Sepolia / Subtensor)
# - destination chain (must differ from origin)
# - USDC amount from a predefined list (6 decimals)
#
# Chains whose fullSettler is the zero address in script/config/chains.json (settlement-only
# chains such as mainnet Base) are excluded from both pools by load_open_intent_chains.
#
# Unprofitable mode (--unprofitable): open intent requests quoted output +10% to simulate a user
# expectation the solver cannot profitably meet. This is intentionally NOT triggered at random so
# regular runs only produce fair intents; the dedicated CI job passes the flag explicitly.
#
# Origin WETH swap (~10% when origin is Sepolia or Subtensor testnet):
# - May use runWithSwap() / direct swap with wrapped native -> USDC (OPEN_INTENT_SWAP_INPUT_AMOUNT from script/js/quote-v3.js).
#
# Destination mode:
# - Subtensor destination (chain 945): exclusive 25% roll among usdc, weth, stake, transfer_tao.
# - Non-Subtensor destination: USDC by default; ~10% WETH when that chain is WETH-eligible.
#
# Required env when stake is rolled (OPEN_INTENT_SUBTENSOR_* preferred; OPEN_INTENT_ALPHA_* legacy fallbacks):
#   OPEN_INTENT_SUBTENSOR_NETUID or OPEN_INTENT_ALPHA_NETUID
#   OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY or OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY
#   OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY or OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY
#
# Required env when transfer_tao is rolled: TRANSFER_TAO_TO_ADDRESS
#
# Requires: jq, SEPOLIA_RPC_URL, ARBITRUM_SEPOLIA_RPC_URL,
# SUBTENSOR_EVM_TESTNET_RPC_URL, PRIVATE_KEY, QUOTER_API_BASE_URL_TESTNET (resolved to QUOTER_API_BASE_URL)
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CHAINS_CONFIG_PATH="$REPO_ROOT/script/config/chains.json"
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
Usage: script/open-intent-random-once.sh [--unfillable] [--unprofitable] [--smallest-amount]

Options:
  --unfillable       Use quoter, but request 2x the quoted output amount.
  --unprofitable     Use quoter, but request +10% of the quoted output amount
                     (fillable on paper, unprofitable for the solver).
  --smallest-amount  Use the smallest configured amount instead of a random one.
  -h, --help         Show this help.

Destination modes (random):
  Subtensor destination: exclusive 25% roll among usdc, weth, stake, transfer_tao.
  Non-Subtensor destination: USDC default; ~10% WETH when eligible.

  stake requires: OPEN_INTENT_SUBTENSOR_NETUID or OPEN_INTENT_ALPHA_NETUID,
    OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY or OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY,
    OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY or OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY
  transfer_tao requires: TRANSFER_TAO_TO_ADDRESS
USAGE
}

UNFILLABLE=false
UNPROFITABLE=false
AMOUNT_MODE=random

while [ "$#" -gt 0 ]; do
  case "$1" in
    --unfillable)
      UNFILLABLE=true
      shift
      ;;
    --unprofitable)
      UNPROFITABLE=true
      shift
      ;;
    --smallest-amount)
      AMOUNT_MODE=smallest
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

if [ "$UNFILLABLE" = true ] && [ "$UNPROFITABLE" = true ]; then
  echo "Error: --unfillable and --unprofitable are mutually exclusive" >&2
  exit 1
fi

# USDC amounts (6 decimals)
AMOUNTS=(10000000 8000000 5000000)

smallest_amount_index() {
  local min_idx=0
  local i
  for i in "${!AMOUNTS[@]}"; do
    if [ "${AMOUNTS[$i]}" -lt "${AMOUNTS[$min_idx]}" ]; then
      min_idx="$i"
    fi
  done
  echo "$min_idx"
}

mul_u256_by_2() {
  local value="$1"
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    echo "Error: expected unsigned integer, got: $value" >&2
    return 1
  fi

  node -e 'console.log((BigInt(process.argv[1]) * 2n).toString())' "$value"
}

# Integer ceil is not needed: floor(quoted * 110 / 100) still exceeds fair output for testing solver unprofitability.
mul_u256_by_110_percent() {
  local value="$1"
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    echo "Error: expected unsigned integer, got: $value" >&2
    return 1
  fi

  node -e 'console.log((BigInt(process.argv[1]) * 110n / 100n).toString())' "$value"
}

if ! command -v jq >/dev/null 2>&1; then
  echo "Error: jq is not installed (e.g. apt install jq / brew install jq)" >&2
  exit 1
fi

require_open_intent_env

chain_index_for_id() {
  local target="$1"
  local i
  for i in "${!CHAIN_IDS[@]}"; do
    if [ "${CHAIN_IDS[$i]}" = "$target" ]; then
      echo "$i"
      return 0
    fi
  done
  echo "Error: chain id $target is not configured for INTENT_ENV=$INTENT_ENV" >&2
  return 1
}

origin_pinned=false
dest_pinned=false

if [ -n "${OPEN_INTENT_FIXED_ORIGIN_CHAIN_ID:-}" ]; then
  origin_id="$OPEN_INTENT_FIXED_ORIGIN_CHAIN_ID"
  origin_idx="$(chain_index_for_id "$origin_id")"
  origin_pinned=true
else
  origin_idx=$((RANDOM % ${#CHAIN_IDS[@]}))
  origin_id="${CHAIN_IDS[$origin_idx]}"
fi

if [ -n "${OPEN_INTENT_FIXED_DESTINATION_CHAIN_ID:-}" ]; then
  dest_id="$OPEN_INTENT_FIXED_DESTINATION_CHAIN_ID"
  dest_idx="$(chain_index_for_id "$dest_id")"
  dest_pinned=true
else
  dest_idx=$((RANDOM % ${#CHAIN_IDS[@]}))
  while [ "$dest_idx" -eq "$origin_idx" ]; do
    dest_idx=$((RANDOM % ${#CHAIN_IDS[@]}))
  done
  dest_id="${CHAIN_IDS[$dest_idx]}"
fi

if [ "$origin_id" = "$dest_id" ]; then
  if [ "$origin_pinned" = true ] && [ "$dest_pinned" = true ]; then
    echo "Error: fixed origin and destination chain ids must differ" >&2
    exit 1
  fi
  if [ "$origin_pinned" = true ]; then
    dest_idx=$((RANDOM % ${#CHAIN_IDS[@]}))
    while [ "$dest_idx" -eq "$origin_idx" ]; do
      dest_idx=$((RANDOM % ${#CHAIN_IDS[@]}))
    done
    dest_id="${CHAIN_IDS[$dest_idx]}"
  else
    origin_idx=$((RANDOM % ${#CHAIN_IDS[@]}))
    while [ "$origin_idx" -eq "$dest_idx" ]; do
      origin_idx=$((RANDOM % ${#CHAIN_IDS[@]}))
    done
    origin_id="${CHAIN_IDS[$origin_idx]}"
  fi
fi

if [ -n "${OPEN_INTENT_FIXED_AMOUNT:-}" ]; then
  amount="$OPEN_INTENT_FIXED_AMOUNT"
elif [ "$AMOUNT_MODE" = smallest ]; then
  amount="${AMOUNTS[$(smallest_amount_index)]}"
else
  amount_idx=$((RANDOM % ${#AMOUNTS[@]}))
  amount="${AMOUNTS[$amount_idx]}"
fi
rpc_var="${RPC_VARS[$origin_idx]}"
rpc_url="${!rpc_var}"

read_chain_address() {
  local chain_id="$1"
  local json_key="$2"
  jq -e -r --arg cid "$chain_id" --arg k "$json_key" \
    '.[$cid] // error("Missing chain " + $cid) | .[$k] // error("Missing " + $k + " for chain " + $cid)' \
    "$CHAINS_CONFIG_PATH"
}

# Uniswap V3 fee tier for wETH/USDC (must match an existing pool on that chain's factory).
read_chain_uniswap_default_fee() {
  local chain_id="$1"
  jq -e -r --arg cid "$chain_id" \
    '.[$cid] // error("Missing chain " + $cid) | .uniswapV3.defaultFee // 3000' \
    "$CHAINS_CONFIG_PATH"
}

NATIVE_TOKEN="0xEeeeeEeeeEeEeeEeEeEeeEEEeeeeEeeeeeeeEEeE"

env_or_legacy() {
  local primary="$1"
  local legacy="$2"
  if [ -n "${!primary:-}" ]; then
    echo "${!primary}"
  else
    echo "${!legacy:-}"
  fi
}

require_stake_env() {
  local missing=()
  local netuid hotkey coldkey
  netuid="$(env_or_legacy OPEN_INTENT_SUBTENSOR_NETUID OPEN_INTENT_ALPHA_NETUID)"
  hotkey="$(env_or_legacy OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY)"
  coldkey="$(env_or_legacy OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY)"
  [ -n "$netuid" ] || missing+=("OPEN_INTENT_SUBTENSOR_NETUID|OPEN_INTENT_ALPHA_NETUID")
  [ -n "$hotkey" ] || missing+=("OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY|OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY")
  [ -n "$coldkey" ] || missing+=("OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY|OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY")
  if [ "${#missing[@]}" -gt 0 ]; then
    echo "Error: stake destination mode requires: ${missing[*]}" >&2
    exit 1
  fi
}

require_transfer_tao_env() {
  if [ -z "${TRANSFER_TAO_TO_ADDRESS:-}" ]; then
    echo "Error: transfer_tao destination mode requires TRANSFER_TAO_TO_ADDRESS" >&2
    exit 1
  fi
}

origin_asset_address="$(read_chain_address "$origin_id" usdcAddress)"
dest_usdc_address="$(read_chain_address "$dest_id" usdcAddress)"

origin_use_weth_swap=false
if [ "$origin_pinned" != true ] && is_weth_swap_eligible_chain "$origin_id" && [ $((RANDOM % 10)) -eq 0 ]; then
  origin_use_weth_swap=true
fi

# Clear opener overrides that can leak across modes.
# Do NOT unset stake/TransferTao credentials from .env (netuid/hotkey/coldkey, TRANSFER_TAO_TO_ADDRESS).
unset OPEN_INTENT_OUTPUT_TOKEN OPEN_INTENT_SUBTENSOR_OPERATION OPEN_INTENT_SUBTENSOR_AMOUNT \
  OPEN_INTENT_ALPHA_AMOUNT OPEN_INTENT_ALPHA_IS_STAKE \
  OPEN_INTENT_SWAP_INPUT_AMOUNT OPEN_INTENT_INPUT_TOKEN OPEN_INTENT_POOL_FEE OPEN_INTENT_OUTPUT_AMOUNT \
  2>/dev/null || true

dest_mode=usdc
if [ -n "${OPEN_INTENT_FIXED_DEST_MODE:-}" ]; then
  dest_mode="$OPEN_INTENT_FIXED_DEST_MODE"
elif is_subtensor_chain "$dest_id"; then
  case $((RANDOM % 4)) in
    0) dest_mode=usdc ;;
    1) dest_mode=weth ;;
    2) dest_mode=stake ;;
    3) dest_mode=transfer_tao ;;
  esac
elif is_weth_swap_eligible_chain "$dest_id" && [ $((RANDOM % 10)) -eq 0 ]; then
  dest_mode=weth
fi

dest_is_subtensor=0
if is_subtensor_chain "$dest_id"; then
  dest_is_subtensor=1
fi
node "$REPO_ROOT/script/js/utils/random-once-pins.js" validate-dest-mode "$dest_mode" "$dest_is_subtensor"

if [ "$dest_mode" = stake ]; then
  require_stake_env
elif [ "$dest_mode" = transfer_tao ]; then
  require_transfer_tao_env
fi

case "$dest_mode" in
  weth)
    dest_asset_address="$(read_chain_address "$dest_id" wETH)"
    ;;
  stake|transfer_tao)
    dest_asset_address="$NATIVE_TOKEN"
    ;;
  usdc)
    dest_asset_address="$dest_usdc_address"
    ;;
  *)
    echo "Error: unsupported destination mode: $dest_mode" >&2
    exit 1
    ;;
esac

origin_weth_address=""
origin_pool_fee=""
if [ "$origin_use_weth_swap" = true ]; then
  origin_weth_address="$(read_chain_address "$origin_id" wETH)"
  origin_pool_fee="$(read_chain_uniswap_default_fee "$origin_id")"
fi

echo "Selected:"
echo "  Origin: ${CHAIN_NAMES[$origin_idx]} ($origin_id)"
echo "  Destination: ${CHAIN_NAMES[$dest_idx]} ($dest_id)"
echo "  Amount: $amount (USDC 6 decimals, min USDC after swap when using WETH origin)"
echo "  Quoter input asset (origin USDC): $origin_asset_address"
echo "  Quoter output asset: $dest_asset_address"
if [ "$origin_use_weth_swap" = true ]; then
  echo "  Origin mode: swap (wrapped native -> USDC, fee ${origin_pool_fee})"
else
  echo "  Origin mode: runNoSwap (USDC)"
fi
echo "  Destination mode: $dest_mode"
case "$dest_mode" in
  weth)
    echo "  Destination output token: WETH (${CHAIN_NAMES[$dest_idx]})"
    ;;
  stake|transfer_tao)
    echo "  Destination output token: native TAO ($NATIVE_TOKEN)"
    ;;
  *)
    echo "  Destination output token: USDC"
    ;;
esac
echo "  RPC var: $rpc_var"
echo

# Avoid stale swap/output overrides from the caller environment
unset OPEN_INTENT_SWAP_INPUT_AMOUNT OPEN_INTENT_INPUT_TOKEN OPEN_INTENT_OUTPUT_TOKEN OPEN_INTENT_POOL_FEE OPEN_INTENT_OUTPUT_AMOUNT 2>/dev/null || true

export OPEN_INTENT_DESTINATION_CHAIN_ID="$dest_id"
export OPEN_INTENT_ORIGIN_CHAIN_ID="$origin_id"
export OPEN_INTENT_AMOUNT="$amount"

if [ "$origin_use_weth_swap" = true ]; then
  if ! swap_weth_wei="$(
    CHAIN_ID="$origin_id" RPC_URL="$rpc_url" \
      TOKEN_IN="$origin_weth_address" \
      TOKEN_OUT="$origin_asset_address" \
      AMOUNT_OUT="$amount" \
      FEE="$origin_pool_fee" \
      node "$REPO_ROOT/script/js/quote-v3.js" --amount-in-only
  )"; then
    echo "Error: quote-v3.js failed (wrapped native in for exact USDC out $amount on origin chain $origin_id)" >&2
    exit 1
  fi
  if [ -z "$swap_weth_wei" ]; then
    echo "Error: quote-v3.js returned empty wrapped-native input amount" >&2
    exit 1
  fi
  swap_weth_wei="$(
    node --input-type=module -e "
      import { bumpSwapInputForOpen } from './script/js/utils/swap-input.js';
      console.log(bumpSwapInputForOpen(process.argv[1]));
    " "$swap_weth_wei"
  )"
  export OPEN_INTENT_SWAP_INPUT_AMOUNT="$swap_weth_wei"
  export OPEN_INTENT_INPUT_TOKEN="$origin_weth_address"
  export OPEN_INTENT_POOL_FEE="$origin_pool_fee"
fi

if [ "$dest_mode" = weth ]; then
  export OPEN_INTENT_OUTPUT_TOKEN="$dest_asset_address"
fi

# Explicit none so forge dotenv cannot re-inject stake/TransferTao ops from .env on USDC/WETH opens.
if [ "$dest_mode" = usdc ] || [ "$dest_mode" = weth ]; then
  export OPEN_INTENT_SUBTENSOR_OPERATION=none
  export OPEN_INTENT_ALPHA_IS_STAKE=false
fi

if [ "$dest_mode" = transfer_tao ]; then
  export OPEN_INTENT_OUTPUT_TOKEN="$NATIVE_TOKEN"
  export OPEN_INTENT_SUBTENSOR_OPERATION=transfer_tao
  export OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY="$TRANSFER_TAO_TO_ADDRESS"
  export OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY="$TRANSFER_TAO_TO_ADDRESS"
fi

if [ "$dest_mode" = stake ]; then
  stake_netuid="$(env_or_legacy OPEN_INTENT_SUBTENSOR_NETUID OPEN_INTENT_ALPHA_NETUID)"
  stake_hotkey="$(env_or_legacy OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY)"
  stake_coldkey="$(env_or_legacy OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY)"

  echo "  Quoter base URL: $QUOTER_API_BASE_URL"
  if ! stake_json="$(
    node "$REPO_ROOT/script/js/quoter-api.js" stake-output-amount \
      --origin-chain-id "$origin_id" \
      --destination-chain-id "$dest_id" \
      --amount "$amount" \
      --input-asset-address "$origin_asset_address" \
      --netuid "$stake_netuid" \
      --delegator-hotkey "$stake_hotkey" \
      --recipient-coldkey "$stake_coldkey" \
      --base-url "$QUOTER_API_BASE_URL"
  )"; then
    echo "Error: stake-output-amount failed for origin $origin_id -> destination $dest_id with amount $amount" >&2
    exit 1
  fi

  quoted_output_amount="$(echo "$stake_json" | jq -r .outputAmount)"
  export OPEN_INTENT_OUTPUT_TOKEN="$NATIVE_TOKEN"
  export OPEN_INTENT_SUBTENSOR_OPERATION=alpha_stake
  export OPEN_INTENT_SUBTENSOR_NETUID="$(echo "$stake_json" | jq -r .netuid)"
  export OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY="$(echo "$stake_json" | jq -r .delegatorHotkey)"
  export OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY="$(echo "$stake_json" | jq -r .recipientColdkey)"
  export OPEN_INTENT_SUBTENSOR_AMOUNT="$(echo "$stake_json" | jq -r .amount)"
  export OPEN_INTENT_ALPHA_NETUID="$OPEN_INTENT_SUBTENSOR_NETUID"
  export OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY="$OPEN_INTENT_SUBTENSOR_DELEGATOR_HOTKEY"
  export OPEN_INTENT_ALPHA_RECIPIENT_COLDKEY="$OPEN_INTENT_SUBTENSOR_RECIPIENT_COLDKEY"
  export OPEN_INTENT_ALPHA_AMOUNT="$OPEN_INTENT_SUBTENSOR_AMOUNT"
else
  # Quote the fill for the same receiver the open() will use. The quoter simulates the fill
  # against the receiver, and a transfer to an EVM address with no token balance (or a
  # substrate coldkey instead of an EVM address) costs more gas than the chains.json default.
  if [ "$dest_mode" = transfer_tao ]; then
    receiver_args=(--recipient-coldkey "$TRANSFER_TAO_TO_ADDRESS")
  else
    receiver_args=(--destination-receiver-address "$(cast wallet address --private-key "$PRIVATE_KEY")")
  fi
  quoter_cmd=(
    node "$REPO_ROOT/script/js/quoter-api.js" output-amount
    --origin-chain-id "$origin_id"
    --destination-chain-id "$dest_id"
    --amount "$amount"
    --input-asset-address "$origin_asset_address"
    --output-asset-address "$dest_asset_address"
    "${receiver_args[@]}"
    --base-url "$QUOTER_API_BASE_URL"
  )
  echo "  Quoter base URL: $QUOTER_API_BASE_URL"
  if ! quoted_output_amount="$("${quoter_cmd[@]}")"; then
    echo "Error: quoter failed for origin $origin_id -> destination $dest_id with amount $amount" >&2
    exit 1
  fi
fi

if [ -z "$quoted_output_amount" ]; then
  echo "Error: quoter returned an empty output amount" >&2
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
  echo "UNPROFITABLE MODE: requested output is 10% above quoter — unprofitable for solver"
  echo "  Quoted output amount (fair):      $quoted_output_amount"
  echo "  Open intent output amount (+10%): $OPEN_INTENT_OUTPUT_AMOUNT"
  echo "================================================================================"
  echo
else
  OPEN_INTENT_OUTPUT_AMOUNT="$quoted_output_amount"
fi
export OPEN_INTENT_OUTPUT_AMOUNT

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
echo

source "$SCRIPT_DIR/open-intent-lib.sh"

run_forge_open_intent() {
  local sig="$1"
  local sig_name="${sig%()}"
  local forge_output
  forge_output="$(mktemp)"
  trap 'rm -f "$forge_output"' RETURN

  local evm_args=()
  # Sepolia runs Glamsterdam: prague (foundry.toml) misprices storage, and revm's amsterdam still
  # sizes a swap open at ~230k vs the node's ~497k, hence the 3x margin.
  [ "$origin_id" = 11155111 ] && evm_args=(--evm-version amsterdam --gas-estimate-multiplier 300)

  if ! forge script script/OpenIntent.s.sol:OpenIntent --sig "$sig" \
    --rpc-url "$rpc_url" --broadcast --private-key "$PRIVATE_KEY" ${evm_args[@]+"${evm_args[@]}"} \
    2>&1 | tee "$forge_output"; then
    return 1
  fi

  print_open_results_from_forge_run \
    "OpenIntent.s.sol" "$origin_id" "$sig_name" "$(cat "$forge_output")"
}

if is_subtensor_chain "$origin_id"; then
  # open-intent-direct.js prints the order ID from the tx receipt itself.
  node script/js/open-intent-direct.js
elif [ "$origin_use_weth_swap" = true ]; then
  run_forge_open_intent "runWithSwap()"
else
  run_forge_open_intent "runNoSwap()"
fi
