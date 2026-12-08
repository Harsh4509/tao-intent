#!/usr/bin/env bash
# Shared helpers for TestnetDeploy.md / ProductionDeploy.md runbooks.
# Source from repo root: source script/deploy-lib.sh
#
# Auth for cast send (one of):
#   CAST_SEND_ACCOUNT  — e.g. mainnetTaoDeployer (production)
#   PRIVATE_KEY        — from .env (testnet)
#
# grant_settler_roles also requires:
#   SOLVER_ROLE, SOLVER_ADDRESS, BRIDGER_ROLE, BRIDGER_ADDRESS
#   REFUNDER_ROLE, REFUNDER_ADDRESS
#   PAUSER_ROLE, PAUSER_ADDRESS (optional — pauser grant skipped if PAUSER_ADDRESS unset)
#   DEFAULT_ADMIN_ROLE, ALT_ADMIN_ADDRESS (optional — admin grant skipped if unset)
#   SOLVER_2_ADDRESS (optional — second SOLVER_ROLE grant skipped if unset)
#   SOLVER_3_ADDRESS (optional — third SOLVER_ROLE grant skipped if unset)

_deploy_lib_dir="$(cd "$(dirname "${BASH_SOURCE[0]:-$0}")" && pwd)"
# _deploy_lib_dir is script/ when run under bash, but collapses to the repo root
# when sourced from a shell that leaves BASH_SOURCE unset (e.g. zsh). Accept both.
if [ -f "${_deploy_lib_dir}/config/chains.json" ]; then
  CHAINS_JSON="${CHAINS_JSON:-${_deploy_lib_dir}/config/chains.json}"
else
  CHAINS_JSON="${CHAINS_JSON:-${_deploy_lib_dir}/script/config/chains.json}"
fi

deploy_cast_send() {
  if [ -n "${CAST_SEND_ACCOUNT:-}" ]; then
    cast send "$@" --account "$CAST_SEND_ACCOUNT"
  else
    : "${PRIVATE_KEY:?Set PRIVATE_KEY or CAST_SEND_ACCOUNT before cast send}"
    cast send "$@" --private-key "$PRIVATE_KEY"
  fi
}

# cast send --create: global flags (--rpc-url, --json) must precede --create (cast 1.3+).
deploy_cast_create() {
  local bytecode="$1"
  shift
  if [ -n "${CAST_SEND_ACCOUNT:-}" ]; then
    cast send "$@" --account "$CAST_SEND_ACCOUNT" --create "$bytecode"
  else
    : "${PRIVATE_KEY:?Set PRIVATE_KEY or CAST_SEND_ACCOUNT before cast send}"
    cast send "$@" --private-key "$PRIVATE_KEY" --create "$bytecode"
  fi
}

to_bytes32() {
  printf "0x%024s%s\n" "" "${1#0x}" | tr ' ' 0
}

chain_swap_router() {
  local chain_id="$1"
  if ! command -v jq >/dev/null 2>&1; then
    echo "jq is required for chain_swap_router" >&2
    return 1
  fi
  if [ ! -f "$CHAINS_JSON" ]; then
    echo "chains.json not found at: $CHAINS_JSON" >&2
    return 1
  fi
  jq -r --arg id "$chain_id" '.[$id].uniswapV3.swapRouter' "$CHAINS_JSON"
}

set_settler_router() {
  local chain_id="$1"
  local settler="$2"
  local rpc_url="$3"
  local router
  router="$(chain_swap_router "$chain_id")"
  if [ -z "$router" ] || [ "$router" = "null" ]; then
    echo "Missing uniswapV3.swapRouter for chain $chain_id in $CHAINS_JSON" >&2
    return 1
  fi
  echo "Setting router on chain $chain_id settler $settler -> $router"
  deploy_cast_send "$settler" "setRouter(address)" "$router" --rpc-url "$rpc_url"
}

grant_settler_roles() {
  local settler="$1"
  local rpc_url="$2"
  : "${SOLVER_ROLE:?SOLVER_ROLE is required}"
  : "${SOLVER_ADDRESS:?SOLVER_ADDRESS is required}"
  : "${BRIDGER_ROLE:?BRIDGER_ROLE is required}"
  : "${BRIDGER_ADDRESS:?BRIDGER_ADDRESS is required}"
  : "${REFUNDER_ROLE:?REFUNDER_ROLE is required}"
  : "${REFUNDER_ADDRESS:?REFUNDER_ADDRESS is required}"

  if [ -n "${ALT_ADMIN_ADDRESS:-}" ]; then
    : "${DEFAULT_ADMIN_ROLE:?DEFAULT_ADMIN_ROLE is required when ALT_ADMIN_ADDRESS is set}"
    deploy_cast_send "$settler" "grantRole(bytes32,address)" "$DEFAULT_ADMIN_ROLE" "$ALT_ADMIN_ADDRESS" \
      --rpc-url "$rpc_url"
  fi
  deploy_cast_send "$settler" "grantRole(bytes32,address)" "$SOLVER_ROLE" "$SOLVER_ADDRESS" \
    --rpc-url "$rpc_url"
  if [ -n "${SOLVER_2_ADDRESS:-}" ]; then
    deploy_cast_send "$settler" "grantRole(bytes32,address)" "$SOLVER_ROLE" "$SOLVER_2_ADDRESS" \
      --rpc-url "$rpc_url"
  fi
  if [ -n "${SOLVER_3_ADDRESS:-}" ]; then
    deploy_cast_send "$settler" "grantRole(bytes32,address)" "$SOLVER_ROLE" "$SOLVER_3_ADDRESS" \
      --rpc-url "$rpc_url"
  fi
  deploy_cast_send "$settler" "grantRole(bytes32,address)" "$BRIDGER_ROLE" "$BRIDGER_ADDRESS" \
    --rpc-url "$rpc_url"
  deploy_cast_send "$settler" "grantRole(bytes32,address)" "$REFUNDER_ROLE" "$REFUNDER_ADDRESS" \
    --rpc-url "$rpc_url"
  # Optional: the constructor already grants PAUSER_ROLE to defaultAdmin, so this is only needed
  # once pausing is delegated to a separate fast-reacting key.
  if [ -n "${PAUSER_ADDRESS:-}" ]; then
    : "${PAUSER_ROLE:?PAUSER_ROLE is required when PAUSER_ADDRESS is set}"
    deploy_cast_send "$settler" "grantRole(bytes32,address)" "$PAUSER_ROLE" "$PAUSER_ADDRESS" \
      --rpc-url "$rpc_url"
  fi
}
