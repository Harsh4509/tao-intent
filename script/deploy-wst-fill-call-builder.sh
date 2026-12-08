#!/usr/bin/env bash
# Deploy WstFillCallBuilder with cast. Subtensor only. Not a CREATE2 address.
set -euo pipefail

cd "$(dirname "$0")/.."
# shellcheck disable=SC1091
source script/deploy-lib.sh

: "${RPC_URL:?Set RPC_URL}"

forge build
BYTECODE="$(forge inspect src/contracts/WstFillCallBuilder.sol:WstFillCallBuilder bytecode)"
RECEIPT="$(deploy_cast_create "$BYTECODE" --rpc-url "$RPC_URL" --json)"
echo "WstFillCallBuilder: $(echo "$RECEIPT" | jq -er '.contractAddress')"
