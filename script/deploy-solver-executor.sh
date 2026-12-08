#!/usr/bin/env bash
# Deploy SolverExecutorFactory (nonce 0) and SolverExecutor via cast.
# Do not use forge script. Run once per chain with the same key, OWNER, SALT,
# and EXPECTED_EXECUTOR. Always builds with FOUNDRY_PROFILE=default: the ci
# profile changes SolverExecutor bytecode, so predict() would not match.
#
# Required: RPC_URL, OWNER, EXPECTED_EXECUTOR, and PRIVATE_KEY or CAST_SEND_ACCOUNT
# Optional: SALT (default keccak256("SolverExecutor.v1")), FACTORY (skip factory deploy)
set -euo pipefail

if [ -n "${FOUNDRY_PROFILE:-}" ] && [ "$FOUNDRY_PROFILE" != "default" ]; then
  echo "Refusing to deploy with FOUNDRY_PROFILE=$FOUNDRY_PROFILE." >&2
  echo "SolverExecutor bytecode must be built with the default profile so the executor address matches across chains." >&2
  exit 1
fi
export FOUNDRY_PROFILE=default

cd "$(dirname "$0")/.."
# shellcheck disable=SC1091
source script/deploy-lib.sh

: "${RPC_URL:?Set RPC_URL}"
: "${OWNER:?Set OWNER}"
: "${EXPECTED_EXECUTOR:?Set EXPECTED_EXECUTOR to the executor address for this OWNER and SALT}"
SALT="${SALT:-$(cast keccak "SolverExecutor.v1")}"

if [ -n "${CAST_SEND_ACCOUNT:-}" ]; then
  DEPLOYER="$(cast wallet address --account "$CAST_SEND_ACCOUNT")"
else
  : "${PRIVATE_KEY:?Set PRIVATE_KEY or CAST_SEND_ACCOUNT}"
  DEPLOYER="$(cast wallet address --private-key "$PRIVATE_KEY")"
fi

normalize_address() {
  printf '%s' "$1" | tr -d '[:space:]' | tr '[:upper:]' '[:lower:]'
}

predict_executor_offline() {
  local factory="$1"
  local create enc init
  create="$(forge inspect src/contracts/SolverExecutor.sol:SolverExecutor bytecode)"
  enc="$(cast abi-encode "constructor(address)" "$OWNER")"
  init="0x${create#0x}${enc#0x}"
  cast create2 --deployer "$factory" --salt "$SALT" --init-code "$init" | awk '{print $NF}'
}

forge build

if [ -n "${FACTORY:-}" ]; then
  FACTORY_ADDR="$FACTORY"
else
  FACTORY_ADDR="$(cast compute-address "$DEPLOYER" --nonce 0 | awk '{print $NF}')"
fi

PREDICTED="$(predict_executor_offline "$FACTORY_ADDR")"
PREDICTED_NORM="$(normalize_address "$PREDICTED")"
EXPECTED_NORM="$(normalize_address "$EXPECTED_EXECUTOR")"
if [ "$PREDICTED_NORM" != "$EXPECTED_NORM" ]; then
  echo "Local CREATE2 executor $PREDICTED does not match EXPECTED_EXECUTOR $EXPECTED_EXECUTOR." >&2
  echo "SolverExecutor bytecode, factory address, OWNER, or SALT differ. Refusing to send any transaction." >&2
  exit 1
fi

NONCE="$(cast nonce "$DEPLOYER" --rpc-url "$RPC_URL")"
FACTORY_CODE="$(cast code "$FACTORY_ADDR" --rpc-url "$RPC_URL")"
if [ "$FACTORY_CODE" = "0x" ]; then
  if [ -n "${FACTORY:-}" ]; then
    echo "FACTORY=$FACTORY is set but has no code on this chain." >&2
    exit 1
  fi
  if [ "$NONCE" != "0" ]; then
    echo "Refusing to deploy SolverExecutorFactory from $DEPLOYER at nonce $NONCE." >&2
    echo "Predicted factory $FACTORY_ADDR is not deployed and nonce is not 0." >&2
    exit 1
  fi
  FACTORY_BYTECODE="$(forge inspect src/contracts/SolverExecutorFactory.sol:SolverExecutorFactory bytecode)"
  RECEIPT="$(deploy_cast_create "$FACTORY_BYTECODE" --rpc-url "$RPC_URL" --json)"
  DEPLOYED_FACTORY="$(echo "$RECEIPT" | jq -er '.contractAddress')"
  if [ "$(normalize_address "$DEPLOYED_FACTORY")" != "$(normalize_address "$FACTORY_ADDR")" ]; then
    echo "Factory deployed at $DEPLOYED_FACTORY, expected $FACTORY_ADDR." >&2
    exit 1
  fi
  echo "Factory: $FACTORY_ADDR"
else
  echo "Factory already deployed: $FACTORY_ADDR"
fi
FACTORY="$FACTORY_ADDR"

ONCHAIN_PREDICTED="$(cast call "$FACTORY" "predict(address,bytes32)(address)" "$OWNER" "$SALT" --rpc-url "$RPC_URL")"
if [ "$(normalize_address "$ONCHAIN_PREDICTED")" != "$EXPECTED_NORM" ]; then
  echo "On-chain factory predict $ONCHAIN_PREDICTED does not match EXPECTED_EXECUTOR $EXPECTED_EXECUTOR." >&2
  echo "Bytecode at $FACTORY is not the repo SolverExecutorFactory for this build. Refusing to deploy executor." >&2
  exit 1
fi

EXECUTOR_CODE="$(cast code "$PREDICTED" --rpc-url "$RPC_URL")"
if [ "$EXECUTOR_CODE" != "0x" ]; then
  echo "Executor already deployed: $PREDICTED"
  exit 0
fi

deploy_cast_send "$FACTORY" "deploy(address,bytes32)" "$OWNER" "$SALT" --rpc-url "$RPC_URL"
echo "Executor: $PREDICTED"
