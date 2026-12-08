#!/usr/bin/env bash
# Deploy TaoAlphaSwapV2 on Subtensor EVM via forge create + cast send.
#
# forge script fails on Subtensor (missing prevrandao in block headers).
#
# Usage (from repo root):
#   source .env
#   RPC_URL=$SUBTENSOR_EVM_TESTNET_RPC_URL bash script/deploy-tao-alpha-swap-v2.sh
#
# Env:
#   RPC_URL              — required
#   CHAIN_ID             — default 945 (Subtensor testnet)
#   DELEGATOR_HOTKEY     — bytes32; falls back to OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY
#   PRIVATE_KEY or CAST_SEND_ACCOUNT — signer (see deploy-lib.sh)

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

# shellcheck source=script/deploy-lib.sh
source "$SCRIPT_DIR/deploy-lib.sh"

: "${RPC_URL:?Set RPC_URL (e.g. RPC_URL=\$SUBTENSOR_EVM_TESTNET_RPC_URL)}"

CHAIN_ID="${CHAIN_ID:-945}"
DELEGATOR_HOTKEY="${DELEGATOR_HOTKEY:-${OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY:-}}"
if [ -z "$DELEGATOR_HOTKEY" ]; then
  echo "DELEGATOR_HOTKEY or OPEN_INTENT_ALPHA_DELEGATOR_HOTKEY is required" >&2
  exit 1
fi

if [ -z "${CAST_SEND_ACCOUNT:-}" ] && [ -z "${PRIVATE_KEY:-}" ]; then
  echo "Set PRIVATE_KEY or CAST_SEND_ACCOUNT for the deployer signer" >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "jq is required" >&2
  exit 1
fi

WETH_ADDRESS="$(jq -r --arg id "$CHAIN_ID" '.[$id].wETH // empty' "$CHAINS_JSON")"
WST_TAO="$(jq -r --arg id "$CHAIN_ID" '.[$id].wstTao // empty' "$CHAINS_JSON")"
WST_ALPHA_REGISTRY="$(jq -r --arg id "$CHAIN_ID" '.[$id].wstAlphaRegistry // empty' "$CHAINS_JSON")"
DEFAULT_ADMIN="$(jq -r --arg id "$CHAIN_ID" '.[$id].defaultAdmin // empty' "$CHAINS_JSON")"
ROUTER_ADDRESS="$(jq -r --arg id "$CHAIN_ID" '.[$id].uniswapV3.swapRouter // empty' "$CHAINS_JSON")"

for name_val in \
  "wETH:$WETH_ADDRESS" \
  "wstTao:$WST_TAO" \
  "wstAlphaRegistry:$WST_ALPHA_REGISTRY" \
  "defaultAdmin:$DEFAULT_ADMIN" \
  "uniswapV3.swapRouter:$ROUTER_ADDRESS"
do
  name="${name_val%%:*}"
  val="${name_val#*:}"
  if [ -z "$val" ] || [ "$val" = "null" ]; then
    echo "Missing $name for chain $CHAIN_ID in $CHAINS_JSON" >&2
    exit 1
  fi
done

echo "Deploying TaoAlphaSwapV2 on chain $CHAIN_ID"
echo "  wTAO:              $WETH_ADDRESS"
echo "  wstTao:            $WST_TAO"
echo "  wstAlphaRegistry:  $WST_ALPHA_REGISTRY"
echo "  admin:             $DEFAULT_ADMIN"
echo "  router:            $ROUTER_ADDRESS"
echo "  hotkey:            $DELEGATOR_HOTKEY"

# Default optimizer_runs (100_000) puts this contract over Subtensor's code-size limit.
# The ci profile already caps it at 200 runs.
CREATE_OUT="$(forge create src/contracts/TaoAlphaSwapV2.sol:TaoAlphaSwapV2 \
  --rpc-url "$RPC_URL" \
  --legacy \
  --optimizer-runs 200 \
  --broadcast \
  $(if [ -n "${CAST_SEND_ACCOUNT:-}" ]; then echo "--account $CAST_SEND_ACCOUNT"; else echo "--private-key $PRIVATE_KEY"; fi) \
  --constructor-args "$WETH_ADDRESS" "$WST_TAO" "$WST_ALPHA_REGISTRY" "$DEFAULT_ADMIN" "$DELEGATOR_HOTKEY")"

echo "$CREATE_OUT"

ALPHA_SWAP="$(printf '%s\n' "$CREATE_OUT" | awk '/Deployed to:/{print $3; exit}')"
if [ -z "$ALPHA_SWAP" ]; then
  echo "Could not parse deployed TaoAlphaSwapV2 address from forge create output" >&2
  exit 1
fi

echo "Setting router on $ALPHA_SWAP -> $ROUTER_ADDRESS"
deploy_cast_send "$ALPHA_SWAP" "setRouter(address)" "$ROUTER_ADDRESS" --rpc-url "$RPC_URL"

echo ""
echo "Follow-up: set the fee on the final asset (defaults to 0):"
echo "  cast send $ALPHA_SWAP \"setFeeBps(uint16)\" <bps> --rpc-url \$RPC_URL ..."
echo ""
echo "Chain ID: $CHAIN_ID"
echo "TaoAlphaSwapV2 deployed at: $ALPHA_SWAP"
echo "wTAO Address: $WETH_ADDRESS"
echo "wstTao Address: $WST_TAO"
echo "wstAlphaRegistry Address: $WST_ALPHA_REGISTRY"
echo "Router Address: $ROUTER_ADDRESS"
echo "Default Admin: $DEFAULT_ADMIN"
echo ""
echo "Update script/config/chains.json taoAlphaSwapV2 for chain $CHAIN_ID to: $ALPHA_SWAP"
