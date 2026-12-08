#!/usr/bin/env bash
#
# Round-robin open intents across Sepolia, Arbitrum Sepolia, and Subtensor.
# Uses runNoSwap() with a 15-minute delay between each call and round-robin USDC amounts.
# Runs indefinitely until stopped (Ctrl+C). Requires: SEPOLIA_RPC_URL, ARBITRUM_SEPOLIA_RPC_URL,
# Runs indefinitely until stopped (Ctrl+C). Requires: SEPOLIA_RPC_URL, ARBITRUM_SEPOLIA_RPC_URL,
# SUBTENSOR_EVM_TESTNET_RPC_URL, PRIVATE_KEY, QUOTER_API_BASE_URL_TESTNET (e.g. from .env).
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
require_open_intent_env

# Chain IDs and corresponding RPC env var names
ORIGIN_IDS=(11155111 421614 945)
RPC_VARS=(SEPOLIA_RPC_URL ARBITRUM_SEPOLIA_RPC_URL SUBTENSOR_EVM_TESTNET_RPC_URL)
CHAIN_NAMES=("Sepolia" "Arbitrum Sepolia" "Subtensor")

# USDC amounts (6 decimals):
AMOUNTS=(5000000 10000000 20000000 50000000 100000000)

run_index=0
while true; do
  cycle=$((run_index / 6 + 1))
  echo "=== Cycle $cycle starting ==="
  for i in "${!ORIGIN_IDS[@]}"; do
    for j in "${!ORIGIN_IDS[@]}"; do
      [ "$i" -eq "$j" ] && continue
      origin_id="${ORIGIN_IDS[$i]}"
      dest_id="${ORIGIN_IDS[$j]}"
      rpc_var="${RPC_VARS[$i]}"
      rpc_url="${!rpc_var}"
      amount="${AMOUNTS[$((run_index % ${#AMOUNTS[@]}))]}"
      origin_asset_address="$(node -e 'const fs = require("fs"); const cfg = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); const chain = cfg[process.argv[2]]; if (!chain?.usdcAddress) { process.stderr.write(`Missing usdcAddress for chain ${process.argv[2]}\n`); process.exit(1); } process.stdout.write(chain.usdcAddress);' "$CHAINS_CONFIG_PATH" "$origin_id")"
      dest_asset_address="$(node -e 'const fs = require("fs"); const cfg = JSON.parse(fs.readFileSync(process.argv[1], "utf8")); const chain = cfg[process.argv[2]]; if (!chain?.usdcAddress) { process.stderr.write(`Missing usdcAddress for chain ${process.argv[2]}\n`); process.exit(1); } process.stdout.write(chain.usdcAddress);' "$CHAINS_CONFIG_PATH" "$dest_id")"

      echo "--- Run $((run_index + 1)): ${CHAIN_NAMES[$i]} ($origin_id) -> ${CHAIN_NAMES[$j]} ($dest_id), amount $amount USDC (6 decimals) ---"
      echo "  Input asset: $origin_asset_address"
      echo "  Output asset: $dest_asset_address"
      echo "  Quoter base URL: $QUOTER_API_BASE_URL"
      export OPEN_INTENT_DESTINATION_CHAIN_ID="$dest_id"
      export OPEN_INTENT_ORIGIN_CHAIN_ID="$origin_id"
      export OPEN_INTENT_AMOUNT="$amount"
      quoter_cmd=(
        node "$REPO_ROOT/script/js/quoter-api.js" output-amount
        --origin-chain-id "$origin_id"
        --destination-chain-id "$dest_id"
        --amount "$amount"
        --input-asset-address "$origin_asset_address"
        --output-asset-address "$dest_asset_address"
        --base-url "$QUOTER_API_BASE_URL"
      )

      if ! quoted_output_amount="$("${quoter_cmd[@]}")"; then
        echo "Error: quoter failed for origin $origin_id -> destination $dest_id with amount $amount" >&2
        exit 1
      fi

      if [ -z "$quoted_output_amount" ]; then
        echo "Error: quoter returned an empty output amount" >&2
        exit 1
      fi

      export OPEN_INTENT_OUTPUT_AMOUNT="$quoted_output_amount"

      # If quoter is unavailable, use a fallback amount
      # export OPEN_INTENT_OUTPUT_AMOUNT="$((amount - 500000))"

      echo "  Output amount: $OPEN_INTENT_OUTPUT_AMOUNT"
      if [ "$origin_id" -eq 945 ]; then
        make open-intent-direct-subtensor
      else
        forge script script/OpenIntent.s.sol:OpenIntent --sig "runNoSwap()" \
          --rpc-url "$rpc_url" --broadcast --private-key "$PRIVATE_KEY"
      fi

      run_index=$((run_index + 1))
      echo "Waiting 15 minutes before next run..."
      sleep 900 # 15 minutes
    done
  done
  echo "Cycle $cycle complete. Starting next cycle..."
done
