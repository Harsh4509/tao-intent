#!/usr/bin/env bash
# CI guard: verify that every required AccessControl role on the deployed contracts
# for a given chain (per script/config/chains.json) is granted to at least one expected
# address. Read-only: uses `cast call` (eth_call) only, so it works on every chain
# INCLUDING Subtensor EVM, where `forge script` fails on the missing prevrandao block
# field.
#
# Usage (from repo root):
#   RPC_URL=<rpc> CHAIN_ID=<id> bash script/verify-roles.sh
#
# CHAIN_ID is optional; if unset it is detected via `cast chain-id`. It selects the
# chains.json entry, so pass it explicitly in CI to avoid depending on the RPC.
#
# Requires: cast (foundry), jq.

set -euo pipefail

_script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CHAINS_JSON="${CHAINS_JSON:-${_script_dir}/config/chains.json}"

: "${RPC_URL:?Set RPC_URL}"
command -v cast >/dev/null 2>&1 || { echo "cast (foundry) is required" >&2; exit 2; }
command -v jq   >/dev/null 2>&1 || { echo "jq is required" >&2; exit 2; }
[ -f "$CHAINS_JSON" ] || { echo "chains.json not found at: $CHAINS_JSON" >&2; exit 2; }

CHAIN_ID="${CHAIN_ID:-$(cast chain-id --rpc-url "$RPC_URL")}"

ZERO_ADDRESS="0x0000000000000000000000000000000000000000"
DEFAULT_ADMIN_ROLE="0x0000000000000000000000000000000000000000000000000000000000000000"
PROPOSER_ROLE="$(cast keccak "PROPOSER_ROLE")"
DISPUTE_RESOLVER_ROLE="$(cast keccak "DISPUTE_RESOLVER_ROLE")"
FUNDS_RECEIVED_CALLER="$(cast keccak "FUNDS_RECEIVED_CALLER")"
BRIDGER_ROLE="$(cast keccak "BRIDGER_ROLE")"
REFUNDER_ROLE="$(cast keccak "REFUNDER_ROLE")"
SOLVER_ROLE="$(cast keccak "SOLVER_ROLE")"
PAUSER_ROLE="$(cast keccak "PAUSER_ROLE")"
FEE_CLAIMER_ROLE="$(cast keccak "FEE_CLAIMER_ROLE")"

failures=0

# Read a field from the current chain's chains.json entry; empty string when absent/null.
cfg() {
  local value
  value="$(jq -r --arg id "$CHAIN_ID" --arg key "$1" '.[$id][$key] // ""' "$CHAINS_JSON")"
  [ "$value" = "null" ] && value=""
  printf '%s' "$value"
}

# Read operationalRoles.<field> when the block exists.
# solver is an address list; scripts that need one solver use the first entry.
cfg_operational() {
  local value
  value="$(jq -r --arg id "$CHAIN_ID" --arg key "$1" '
    .[$id].operationalRoles[$key] // "" |
    if $key == "solver" and type == "array" then .[0] // "" else . end
  ' "$CHAINS_JSON")"
  [ "$value" = "null" ] && value=""
  printf '%s' "$value"
}

is_zero() { [ -z "$1" ] || [ "$(echo "$1" | tr '[:upper:]' '[:lower:]')" = "$ZERO_ADDRESS" ]; }

# True if `role` on `target` is held by `account`. A revert (non-AccessControl target)
# counts as "not held".
has_role() {
  local target="$1" role="$2" account="$3" out
  out="$(cast call "$target" "hasRole(bytes32,address)(bool)" "$role" "$account" --rpc-url "$RPC_URL" 2>/dev/null)" || return 1
  [ "$out" = "true" ]
}

# True if `target` exposes a `<getter>()` role constant, i.e. it was deployed from bytecode that
# already declares the role. Lets a newly added role be checked without failing against
# deployments that predate it; enforcement starts automatically once they are redeployed.
has_role_getter() {
  local target="$1" getter="$2" out
  out="$(cast call "$target" "${getter}()(bytes32)" --rpc-url "$RPC_URL" 2>/dev/null)" || return 1
  [ -n "$out" ] && [ "$out" != "0x" ]
}

# Non-zero address with contract code on this chain.
check_deployed() {
  local name="$1" addr="$2" code
  if is_zero "$addr"; then
    echo "[FAIL] $name address is zero in chains.json"
    failures=$((failures + 1))
    return 1
  fi
  code="$(cast code "$addr" --rpc-url "$RPC_URL" 2>/dev/null || echo 0x)"
  if [ "$code" = "0x" ] || [ -z "$code" ]; then
    echo "[FAIL] $name has no code at $addr"
    failures=$((failures + 1))
    return 1
  fi
  return 0
}

# require_role <contractName> <target> <roleName> <roleHash> <candidate...>
# Passes if any non-zero candidate holds the role.
require_role() {
  local contract_name="$1" target="$2" role_name="$3" role="$4"
  shift 4
  local candidate
  for candidate in "$@"; do
    if ! is_zero "$candidate" && has_role "$target" "$role" "$candidate"; then
      echo "[ OK ] ${contract_name}.${role_name} held by $candidate"
      return 0
    fi
  done
  echo "[FAIL] ${contract_name}.${role_name} not held by any expected address"
  failures=$((failures + 1))
}

full_settler="$(cfg fullSettler)"
root_settler="$(cfg rootSettlerAddress)"
settlement_chain_id="$(cfg settlementChainId)"
default_admin="$(cfg defaultAdmin)"
operational_solver="$(cfg_operational solver)"
operational_bridger="$(cfg_operational bridger)"
operational_refunder="$(cfg_operational refunder)"
operational_pauser="$(cfg_operational pauser)"
operational_fee_claimer="$(cfg_operational feeClaimer)"

echo "=== VerifyRoles ==="
echo "chainId:      $CHAIN_ID"
echo "defaultAdmin: ${default_admin:-<missing>}"
if ! is_zero "$operational_refunder"; then
  echo "refunder:     $operational_refunder"
fi
if ! is_zero "$operational_pauser"; then
  echo "pauser:       $operational_pauser"
fi
if ! is_zero "$operational_fee_claimer"; then
  echo "feeClaimer:   $operational_fee_claimer"
fi

if is_zero "$default_admin"; then
  echo "[FAIL] defaultAdmin is the zero address in chains.json"
  failures=$((failures + 1))
fi

# --- FullSettler: deployed on every chain. Constructor grants admin/bridger/refunder to defaultAdmin. ---
if check_deployed "fullSettler" "$full_settler"; then
  require_role "fullSettler" "$full_settler" "DEFAULT_ADMIN_ROLE" "$DEFAULT_ADMIN_ROLE" "$default_admin"
  require_role "fullSettler" "$full_settler" "BRIDGER_ROLE" "$BRIDGER_ROLE" "$default_admin" "$operational_bridger"
  require_role "fullSettler" "$full_settler" "REFUNDER_ROLE" "$REFUNDER_ROLE" "$default_admin" "$operational_refunder"

  # Post-deploy operational keys from grant_settler_roles (TestnetDeploy.md / ProductionDeploy.md).
  if ! is_zero "$operational_solver" || ! is_zero "$operational_bridger" || ! is_zero "$operational_refunder"; then
    require_role "fullSettler" "$full_settler" "SOLVER_ROLE" "$SOLVER_ROLE" "$operational_solver"
    require_role "fullSettler" "$full_settler" "BRIDGER_ROLE" "$BRIDGER_ROLE" "$operational_bridger"
    require_role "fullSettler" "$full_settler" "REFUNDER_ROLE" "$REFUNDER_ROLE" "$operational_refunder"
  fi
  # Pausing must stay reachable: defaultAdmin gets PAUSER_ROLE in the constructor, and the
  # fast-reacting key gets it post-deploy once configured.
  if has_role_getter "$full_settler" "PAUSER_ROLE"; then
    require_role "fullSettler" "$full_settler" "PAUSER_ROLE" "$PAUSER_ROLE" "$default_admin" "$operational_pauser"
  else
    echo "[SKIP] fullSettler.PAUSER_ROLE — deployment predates the role; redeploy to enforce"
  fi
fi

# --- RootSettler: only deployed on the settlement chain. Elsewhere rootSettlerAddress
#     points to a remote contract, so role checks would read empty state. ---
if [ "$CHAIN_ID" = "$settlement_chain_id" ]; then
  if check_deployed "rootSettler" "$root_settler"; then
    require_role "rootSettler" "$root_settler" "DEFAULT_ADMIN_ROLE" "$DEFAULT_ADMIN_ROLE" "$default_admin"
    require_role "rootSettler" "$root_settler" "PROPOSER_ROLE" "$PROPOSER_ROLE" "$default_admin"
    require_role "rootSettler" "$root_settler" "DISPUTE_RESOLVER_ROLE" "$DISPUTE_RESOLVER_ROLE" "$default_admin"
    # FUNDS_RECEIVED_CALLER is granted post-deploy to the same-chain settler (which calls
    # fundsReceived directly). Accept the settlement-chain fullSettler or defaultAdmin.
    require_role "rootSettler" "$root_settler" "FUNDS_RECEIVED_CALLER" "$FUNDS_RECEIVED_CALLER" \
      "$full_settler" "$default_admin"
    if has_role_getter "$root_settler" "PAUSER_ROLE"; then
      require_role "rootSettler" "$root_settler" "PAUSER_ROLE" "$PAUSER_ROLE" "$default_admin" "$operational_pauser"
    else
      echo "[SKIP] rootSettler.PAUSER_ROLE — deployment predates the role; redeploy to enforce"
    fi
    if ! is_zero "$operational_fee_claimer"; then
      if has_role_getter "$root_settler" "FEE_CLAIMER_ROLE"; then
        require_role "rootSettler" "$root_settler" "FEE_CLAIMER_ROLE" "$FEE_CLAIMER_ROLE" "$operational_fee_claimer"
      else
        echo "[SKIP] rootSettler.FEE_CLAIMER_ROLE — deployment predates the role; redeploy to enforce"
      fi
    else
      echo "[SKIP] rootSettler.FEE_CLAIMER_ROLE — feeClaimer unset (0x0) in chains.json"
    fi
  fi
else
  echo "Skipping RootSettler role check; settlement chain is $settlement_chain_id"
fi

if [ "$failures" -ne 0 ]; then
  echo "VerifyRoles: required roles are not set (see [FAIL] lines above)" >&2
  exit 1
fi
echo "OK: all required roles are set for chain $CHAIN_ID"
