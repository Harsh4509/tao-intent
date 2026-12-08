#!/usr/bin/env bash
# Shared chain/RPC selection for open-intent shell scripts.
# Source after loading .env. Honors INTENT_ENV=testnet|mainnet (default testnet).

INTENT_ENV="${INTENT_ENV:-testnet}"
CHAINS_CONFIG_PATH="${CHAINS_CONFIG_PATH:-$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/config/chains.json}"

quoter_source_var() {
  if [ "$INTENT_ENV" = "mainnet" ]; then
    echo QUOTER_API_BASE_URL_MAINNET
  elif [ "$INTENT_ENV" = "testnet" ]; then
    echo QUOTER_API_BASE_URL_TESTNET
  fi
}

resolve_quoter_url() {
  local specific=""
  if [ "$INTENT_ENV" = "mainnet" ]; then
    specific="${QUOTER_API_BASE_URL_MAINNET:-}"
  elif [ "$INTENT_ENV" = "testnet" ]; then
    specific="${QUOTER_API_BASE_URL_TESTNET:-}"
  fi
  if [ -n "$specific" ]; then
    export QUOTER_API_BASE_URL="$specific"
  fi
}

private_key_source_var() {
  if [ "$INTENT_ENV" = "mainnet" ]; then
    echo INTENTS_PRIVATE_KEY_MAINNET
  else
    echo INTENTS_PRIVATE_KEY_TESTNET
  fi
}

resolve_private_key() {
  local source_var value
  source_var="$(private_key_source_var)"
  value="${!source_var:-}"
  if [ -z "$value" ]; then
    echo "Error: $source_var is not set (INTENT_ENV=$INTENT_ENV)" >&2
    exit 1
  fi
  export PRIVATE_KEY="$value"
}

require_open_intent_env() {
  local quoter_var var
  quoter_var="$(quoter_source_var)"
  if [ -z "${!quoter_var:-}" ]; then
    echo "Error: $quoter_var is not set (INTENT_ENV=$INTENT_ENV)" >&2
    exit 1
  fi
  resolve_quoter_url
  resolve_private_key
  # Only the chains intents can actually use (see load_open_intent_chains) need an RPC URL.
  load_open_intent_chains
  for var in "${RPC_VARS[@]}"; do
    if [ -z "${!var:-}" ]; then
      echo "Error: $var is not set (INTENT_ENV=$INTENT_ENV)" >&2
      exit 1
    fi
  done
}

# Settlement-only chains (mainnet Base) have a zeroed fullSettler in script/config/chains.json:
# intents can neither be opened from nor filled on them, so they must be dropped from the
# origin/destination pools instead of failing mid-run.
chain_has_full_settler() {
  local settler
  # A missing chain entry or unreadable config is a config error, not a settler-less chain:
  # treating it as one would silently drop every chain and report "fewer than 2 chains".
  if ! settler="$(jq -r --arg cid "$1" '.[$cid] // error("missing chain " + $cid) | .fullSettler // ""' "$CHAINS_CONFIG_PATH")"; then
    echo "Error: failed to read fullSettler for chain $1 from $CHAINS_CONFIG_PATH" >&2
    exit 1
  fi
  # Non-zero only if at least one hex digit after 0x is not 0.
  case "$settler" in
    0x*[1-9a-fA-F]*) return 0 ;;
    *) return 1 ;;
  esac
}

# Drops chains without a deployed FullSettler from CHAIN_IDS/RPC_VARS/CHAIN_NAMES/ORIGIN_CHAIN_IDS,
# keeping the index alignment between the first three arrays.
drop_chains_without_full_settler() {
  local -a ids=() rpc_vars=() names=() origin_ids=() skipped=()
  local i

  if ! command -v jq >/dev/null 2>&1; then
    echo "Error: jq is not installed (needed to read $CHAINS_CONFIG_PATH)" >&2
    exit 1
  fi

  for i in "${!CHAIN_IDS[@]}"; do
    if chain_has_full_settler "${CHAIN_IDS[$i]}"; then
      ids+=("${CHAIN_IDS[$i]}")
      rpc_vars+=("${RPC_VARS[$i]}")
      names+=("${CHAIN_NAMES[$i]}")
    else
      skipped+=("${CHAIN_NAMES[$i]} (${CHAIN_IDS[$i]})")
    fi
  done

  for i in "${!ORIGIN_CHAIN_IDS[@]}"; do
    if chain_has_full_settler "${ORIGIN_CHAIN_IDS[$i]}"; then
      origin_ids+=("${ORIGIN_CHAIN_IDS[$i]}")
    fi
  done

  if [ "${#ids[@]}" -lt 2 ]; then
    echo "Error: fewer than 2 chains with a deployed fullSettler for INTENT_ENV=$INTENT_ENV" >&2
    exit 1
  fi
  if [ "${#origin_ids[@]}" -eq 0 ]; then
    echo "Error: no batch origin chain with a deployed fullSettler for INTENT_ENV=$INTENT_ENV" >&2
    exit 1
  fi

  # load_open_intent_chains may be called more than once per run; notify only once.
  if [ "${#skipped[@]}" -gt 0 ] && [ -z "${OPEN_INTENT_SKIPPED_CHAINS_NOTICE:-}" ]; then
    OPEN_INTENT_SKIPPED_CHAINS_NOTICE=1
    echo "Skipping chains without a deployed fullSettler: ${skipped[*]}" >&2
  fi

  CHAIN_IDS=("${ids[@]}")
  RPC_VARS=("${rpc_vars[@]}")
  CHAIN_NAMES=("${names[@]}")
  ORIGIN_CHAIN_IDS=("${origin_ids[@]}")
}

load_open_intent_chains() {
  if [ "$INTENT_ENV" = "mainnet" ]; then
    CHAIN_IDS=(1 8453 964)
    RPC_VARS=(ETH_RPC_URL BASE_RPC_URL SUBTENSOR_EVM_RPC_URL)
    CHAIN_NAMES=("Ethereum" "Base" "Subtensor")
    SUBTENSOR_CHAIN_ID=964
    # Batch opens: Ethereum only (Subtensor uses london EVM; Base is dropped below).
    ORIGIN_CHAIN_IDS=(1)
  else
    CHAIN_IDS=(11155111 421614 945)
    RPC_VARS=(SEPOLIA_RPC_URL ARBITRUM_SEPOLIA_RPC_URL SUBTENSOR_EVM_TESTNET_RPC_URL)
    CHAIN_NAMES=("Sepolia" "Arbitrum Sepolia" "Subtensor")
    SUBTENSOR_CHAIN_ID=945
    ORIGIN_CHAIN_IDS=(11155111 421614)
  fi
  drop_chains_without_full_settler
}

# Chains where WETH (wrapped native) <-> USDC V3 paths are configured for random swap / WETH output.
is_weth_swap_eligible_chain() {
  case "$1" in
    11155111 | 945 | 1 | 964) return 0 ;;
    *) return 1 ;;
  esac
}

is_subtensor_chain() {
  [ "$1" -eq "$SUBTENSOR_CHAIN_ID" ]
}
