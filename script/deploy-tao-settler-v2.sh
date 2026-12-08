#!/usr/bin/env bash
# Deploy TaoGammaMintHelper + TaoFullSettlerV2 on Subtensor EVM via forge create + cast send.
#
# forge script fails on Subtensor (missing prevrandao in block headers).
#
# Order: helper (owner = defaultAdmin) -> settler(helper) -> helper.setSettler(settler).
# setSettler is onlyOwner, so the signer must be defaultAdmin.
#
# Usage (from repo root):
#   source .env
#   RPC_URL=$SUBTENSOR_EVM_TESTNET_RPC_URL bash script/deploy-tao-settler-v2.sh
#
# Env:
#   RPC_URL              — required
#   CHAIN_ID             — default 945 (Subtensor testnet)
#   SUBTENSOR_CHAIN_ID   — default CHAIN_ID
#   GAMMA_HELPER         — reuse an existing helper instead of deploying one (it must not be bound yet)
#   PRIVATE_KEY or CAST_SEND_ACCOUNT — signer (see deploy-lib.sh)
#
# Reads from script/config/chains.json for CHAIN_ID: usdcAddress, settlementChainId, settlementChainUsdcAddress,
# wETH, defaultAdmin, rootSettlerV2Address, layerZero.stargateAdapter, layerZero.dstEid, wstTao, wstAlphaRegistry.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$REPO_ROOT"

# shellcheck source=script/deploy-lib.sh disable=SC1091 # -- the helper is resolved from SCRIPT_DIR at run time
source "$SCRIPT_DIR/deploy-lib.sh"

: "${RPC_URL:?Set RPC_URL (e.g. RPC_URL=\$SUBTENSOR_EVM_TESTNET_RPC_URL)}"

CHAIN_ID="${CHAIN_ID:-945}"
SUBTENSOR_CHAIN_ID="${SUBTENSOR_CHAIN_ID:-$CHAIN_ID}"

if [ -z "${CAST_SEND_ACCOUNT:-}" ] && [ -z "${PRIVATE_KEY:-}" ]; then
  echo "Set PRIVATE_KEY or CAST_SEND_ACCOUNT for the deployer signer" >&2
  exit 1
fi

if ! command -v jq >/dev/null 2>&1; then
  echo "jq is required" >&2
  exit 1
fi

cfg() {
  jq -r --arg id "$CHAIN_ID" ".[\$id]$1 // empty" "$CHAINS_JSON"
}

USDC_ADDRESS="$(cfg .usdcAddress)"
SETTLEMENT_CHAIN_ID="$(cfg .settlementChainId)"
SETTLEMENT_CHAIN_USDC_ADDRESS="$(cfg .settlementChainUsdcAddress)"
WETH_ADDRESS="$(cfg .wETH)"
DEFAULT_ADMIN="$(cfg .defaultAdmin)"
ROOT_SETTLER_V2="$(cfg .rootSettlerV2Address)"
STARGATE_ADAPTER="$(cfg .layerZero.stargateAdapter)"
DST_EID="$(cfg .layerZero.dstEid)"
WST_TAO="$(cfg .wstTao)"
WST_ALPHA_REGISTRY="$(cfg .wstAlphaRegistry)"

for name_val in \
  "usdcAddress:$USDC_ADDRESS" \
  "settlementChainId:$SETTLEMENT_CHAIN_ID" \
  "settlementChainUsdcAddress:$SETTLEMENT_CHAIN_USDC_ADDRESS" \
  "wETH:$WETH_ADDRESS" \
  "defaultAdmin:$DEFAULT_ADMIN" \
  "rootSettlerV2Address:$ROOT_SETTLER_V2" \
  "layerZero.stargateAdapter:$STARGATE_ADAPTER" \
  "layerZero.dstEid:$DST_EID" \
  "wstTao:$WST_TAO" \
  "wstAlphaRegistry:$WST_ALPHA_REGISTRY"
do
  name="${name_val%%:*}"
  val="${name_val#*:}"
  if [ -z "$val" ] || [ "$val" = "null" ] || [ "$val" = "0" ] || [ "$val" = "0x0000000000000000000000000000000000000000" ]; then
    echo "Missing $name for chain $CHAIN_ID in $CHAINS_JSON" >&2
    exit 1
  fi
done

signer_args() {
  if [ -n "${CAST_SEND_ACCOUNT:-}" ]; then
    echo "--account $CAST_SEND_ACCOUNT"
  else
    echo "--private-key $PRIVATE_KEY"
  fi
}

deployed_address() {
  printf '%s\n' "$1" | awk '/Deployed to:/{print $3; exit}'
}

if [ -z "${GAMMA_HELPER:-}" ]; then
  echo "Deploying TaoGammaMintHelper on chain $CHAIN_ID (owner $DEFAULT_ADMIN)"
  # shellcheck disable=SC2046 # -- signer_args expands to two words on purpose
  HELPER_OUT="$(forge create src/contracts/TaoGammaMintHelper.sol:TaoGammaMintHelper \
    --rpc-url "$RPC_URL" \
    --legacy \
    --broadcast \
    $(signer_args) \
    --constructor-args "$DEFAULT_ADMIN")"
  echo "$HELPER_OUT"
  GAMMA_HELPER="$(deployed_address "$HELPER_OUT")"
  if [ -z "$GAMMA_HELPER" ]; then
    echo "Could not parse deployed TaoGammaMintHelper address from forge create output" >&2
    exit 1
  fi
fi

echo "Deploying TaoFullSettlerV2 on chain $CHAIN_ID"
echo "  usdc:              $USDC_ADDRESS"
echo "  settlement:        $SETTLEMENT_CHAIN_ID / $SETTLEMENT_CHAIN_USDC_ADDRESS"
echo "  wTAO:              $WETH_ADDRESS"
echo "  admin:             $DEFAULT_ADMIN"
echo "  rootSettlerV2:     $ROOT_SETTLER_V2"
echo "  stargateAdapter:   $STARGATE_ADAPTER"
echo "  dstEid:            $DST_EID"
echo "  wstTao:            $WST_TAO"
echo "  wstAlphaRegistry:  $WST_ALPHA_REGISTRY"
echo "  gammaHelper:       $GAMMA_HELPER"

# foundry.toml caps TaoFullSettlerV2 at 1 optimizer run to stay under the EIP-170 size limit.
# shellcheck disable=SC2046 # -- signer_args expands to two words on purpose
SETTLER_OUT="$(forge create src/contracts/bridge-specific-settlers/TaoFullSettlerV2.sol:TaoFullSettlerV2 \
  --rpc-url "$RPC_URL" \
  --legacy \
  --optimizer-runs 1 \
  --broadcast \
  $(signer_args) \
  --constructor-args \
    "$USDC_ADDRESS" \
    "$SETTLEMENT_CHAIN_ID" \
    "$SETTLEMENT_CHAIN_USDC_ADDRESS" \
    "$WETH_ADDRESS" \
    "$DEFAULT_ADMIN" \
    "$ROOT_SETTLER_V2" \
    "$SUBTENSOR_CHAIN_ID" \
    "$STARGATE_ADAPTER" \
    "$DST_EID" \
    "($WST_TAO,$WST_ALPHA_REGISTRY,$GAMMA_HELPER)")"
echo "$SETTLER_OUT"

TAO_SETTLER_V2="$(deployed_address "$SETTLER_OUT")"
if [ -z "$TAO_SETTLER_V2" ]; then
  echo "Could not parse deployed TaoFullSettlerV2 address from forge create output" >&2
  exit 1
fi

echo "Binding TaoGammaMintHelper $GAMMA_HELPER to settler $TAO_SETTLER_V2"
deploy_cast_send "$GAMMA_HELPER" "setSettler(address)" "$TAO_SETTLER_V2" --rpc-url "$RPC_URL"

echo ""
echo "Chain ID: $CHAIN_ID"
echo "TaoGammaMintHelper deployed at: $GAMMA_HELPER"
echo "TaoFullSettlerV2 deployed at: $TAO_SETTLER_V2"
echo ""
echo "Update script/config/chains.json for chain $CHAIN_ID: gammaHelper=$GAMMA_HELPER fullSettlerV2=$TAO_SETTLER_V2"
