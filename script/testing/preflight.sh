#!/usr/bin/env bash
# Pre-flight checks before cross-swap test campaigns.
#
# Two modes:
#   ./script/testing/preflight.sh testnet
#   ./script/testing/preflight.sh mainnet
#
# Or via Makefile: make preflight-testnet / make preflight-mainnet
#
# Run from tao-intents-smart-contracts repo root (or any cwd — paths are resolved from script location).

set -euo pipefail

usage() {
  cat <<'EOF'
Usage: ./script/testing/preflight.sh <testnet|mainnet>

  testnet   Sepolia, Arbitrum Sepolia, Subtensor 945
            Quotes: Sepolia ↔ Subtensor (USDC). Settlement bond on Arb Sepolia.

  mainnet   Ethereum, Base, Subtensor 964
            Quotes: Ethereum ↔ Subtensor (USDC). Settlement bond on Base.

Requires .env with matching RPC URLs and:
  QUOTER_API_BASE_URL_TESTNET  (testnet mode)
  QUOTER_API_BASE_URL_MAINNET  (mainnet mode)
EOF
}

MODE="${1:-}"
if [[ "$MODE" != "testnet" && "$MODE" != "mainnet" ]]; then
  usage >&2
  exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SC_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd)"
SOLVER_ROOT="${TAO_SOLVER_ROOT:-$(cd "$SC_ROOT/../tao-intent-solver" 2>/dev/null && pwd || echo "")}"
VERIFY_ROLES="$SC_ROOT/script/verify-roles.sh"
CHAINS_JSON="$SC_ROOT/script/config/chains.json"
QUOTER_JS="$SC_ROOT/script/js/quoter-api.js"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

pass() { echo -e "${GREEN}PASS${NC} $*"; }
fail() { echo -e "${RED}FAIL${NC} $*"; FAILED=1; }
warn() { echo -e "${YELLOW}WARN${NC} $*"; }

FAILED=0
TOKENS_CACHE=""

load_env() {
  if [[ -f "$SC_ROOT/.env" ]]; then
    set -a
    # shellcheck disable=SC1091
    source "$SC_ROOT/.env"
    set +a
  elif [[ -n "$SOLVER_ROOT" && -f "$SOLVER_ROOT/.env" ]]; then
    set -a
    # shellcheck disable=SC1091
    source "$SOLVER_ROOT/.env"
    set +a
  fi
}

# Prefer a Node >= 18 (quoter-api.js uses modern syntax). Fall back to PATH / nvm node.
resolve_node() {
  local candidate major
  if [[ -n "${NODE_BIN:-}" && -x "${NODE_BIN}" ]]; then
    printf '%s' "$NODE_BIN"
    return 0
  fi

  local -a candidates=()
  if candidate="$(command -v node 2>/dev/null)"; then
    candidates+=("$candidate")
  fi
  while IFS= read -r candidate; do
    candidates+=("$candidate")
  done < <(ls -1d "$HOME"/.nvm/versions/node/v*/bin/node 2>/dev/null | sort -V -r)

  for candidate in "${candidates[@]}"; do
    [[ -x "$candidate" ]] || continue
    major="$("$candidate" -e 'process.stdout.write(String(process.versions.node.split(".")[0]))' 2>/dev/null || echo 0)"
    if [[ "$major" =~ ^[0-9]+$ && "$major" -ge 18 ]]; then
      printf '%s' "$candidate"
      return 0
    fi
  done
  return 1
}

rpc_block() {
  local url="$1"
  local name="$2"
  if [[ -z "$url" ]]; then
    fail "$name RPC URL not set"
    return
  fi
  local result
  if result=$(cast block-number --rpc-url "$url" 2>/dev/null); then
    pass "$name RPC ok (block $result)"
  else
    fail "$name RPC unreachable"
  fi
}

# cast often appends a human annotation (e.g. "97000000000 [9.7e10]"); keep the raw integer.
cast_uint() {
  local raw="$1"
  printf '%s' "${raw%%[[:space:]]*}"
}

solver_health() {
  local base="$1"
  if [[ -z "$base" ]]; then
    warn "Quoter API base URL not set — skipping solver health"
    return 1
  fi

  local tokens_url="${base%/}/api/v1/tokens"
  local code
  code=$(curl -s -o /tmp/preflight-tokens.json -w "%{http_code}" "$tokens_url" 2>/dev/null || echo "000")
  if [[ "$code" == "200" ]]; then
    TOKENS_CACHE="/tmp/preflight-tokens.json"
    pass "Solver tokens endpoint ok (GET /api/v1/tokens)"
    return 0
  fi

  fail "Solver tokens endpoint returned HTTP $code ($tokens_url)"
  return 1
}

# Compare chains.json fullSettler against solver /api/v1/tokens input/output settlers.
# Optional third arg: "required" (default) fails if chain missing from solver; "optional" warns.
check_solver_settlers() {
  local chain_id="$1"
  local name="$2"
  local required="${3:-required}"

  if [[ -z "$TOKENS_CACHE" || ! -f "$TOKENS_CACHE" ]]; then
    warn "Settler address check skipped for $name (tokens cache missing)"
    return
  fi

  local expected
  expected=$(jq -r --arg id "$chain_id" '.[$id].fullSettler // empty' "$CHAINS_JSON")
  if [[ -z "$expected" || "$expected" == "0x0000000000000000000000000000000000000000" ]]; then
    warn "$name ($chain_id): fullSettler not configured in chains.json"
    return
  fi

  local input_settler output_settler
  input_settler=$(jq -r --arg id "$chain_id" '.networks[$id].input_settler // empty' "$TOKENS_CACHE")
  output_settler=$(jq -r --arg id "$chain_id" '.networks[$id].output_settler // empty' "$TOKENS_CACHE")

  if [[ -z "$input_settler" && -z "$output_settler" ]]; then
    if [[ "$required" == "required" ]]; then
      fail "$name ($chain_id): chain missing from solver /api/v1/tokens"
    else
      warn "$name ($chain_id): chain not advertised by solver /api/v1/tokens"
    fi
    return
  fi

  local expected_lc input_lc output_lc
  expected_lc=$(printf '%s' "$expected" | tr '[:upper:]' '[:lower:]')
  input_lc=$(printf '%s' "$input_settler" | tr '[:upper:]' '[:lower:]')
  output_lc=$(printf '%s' "$output_settler" | tr '[:upper:]' '[:lower:]')

  if [[ "$input_lc" == "$expected_lc" && "$output_lc" == "$expected_lc" ]]; then
    pass "$name ($chain_id) settlers match chains.json ($expected)"
  else
    fail "$name ($chain_id) settler mismatch — chains.json=$expected solver_in=$input_settler solver_out=$output_settler"
  fi
}

quote_smoke() {
  local base="$1"
  local origin="$2"
  local dest="$3"
  local label="$4"
  local amount="${5:-1000000}"

  if [[ -z "$base" ]]; then
    warn "Quoter API base URL not set — skipping quote smoke ($label)"
    return
  fi
  if [[ ! -f "$QUOTER_JS" ]]; then
    fail "Quote smoke $label: missing $QUOTER_JS"
    return
  fi

  local node_bin
  if ! node_bin=$(resolve_node); then
    fail "Quote smoke $label: need Node.js >= 18 (set NODE_BIN or install via nvm)"
    return
  fi

  local input_asset output_asset
  input_asset=$(jq -r --arg id "$origin" '.[$id].usdcAddress // empty' "$CHAINS_JSON")
  output_asset=$(jq -r --arg id "$dest" '.[$id].usdcAddress // empty' "$CHAINS_JSON")
  if [[ -z "$input_asset" || -z "$output_asset" ]]; then
    fail "Quote smoke $label: usdcAddress missing in chains.json for $origin → $dest"
    return
  fi

  local err_file="/tmp/preflight-quote-${origin}-${dest}.err"
  local out
  if out=$(
    "$node_bin" "$QUOTER_JS" output-amount \
      --origin-chain-id "$origin" \
      --destination-chain-id "$dest" \
      --amount "$amount" \
      --input-asset-address "$input_asset" \
      --output-asset-address "$output_asset" \
      --base-url "$base" \
      2>"$err_file"
  ); then
    pass "Quote smoke $label (quoted output $out)"
  else
    fail "Quote smoke $label failed — $(tr '\n' ' ' <"$err_file" | head -c 300)"
  fi
}

# Run script/verify-roles.sh for one chain; maps its exit status into pass/fail.
check_roles_for_chain() {
  local chain_id="$1"
  local name="$2"
  local rpc="$3"

  if [[ -z "$rpc" ]]; then
    warn "$name ($chain_id): RPC URL not set — skipping role checks"
    return
  fi
  if [[ ! -f "$VERIFY_ROLES" ]]; then
    fail "verify-roles.sh not found at $VERIFY_ROLES"
    return
  fi

  local full_settler settlement_chain_id root_settler
  full_settler=$(jq -r --arg id "$chain_id" '.[$id].fullSettler // empty' "$CHAINS_JSON")
  settlement_chain_id=$(jq -r --arg id "$chain_id" '.[$id].settlementChainId // empty' "$CHAINS_JSON")
  root_settler=$(jq -r --arg id "$chain_id" '.[$id].rootSettlerAddress // empty' "$CHAINS_JSON")

  # Base (and similar) may only host RootSettler — skip verify-roles when there is no local FullSettler.
  if [[ -z "$full_settler" || "$full_settler" == "0x0000000000000000000000000000000000000000" ]]; then
    if [[ "$chain_id" == "$settlement_chain_id" && -n "$root_settler" && "$root_settler" != "0x0000000000000000000000000000000000000000" ]]; then
      pass "$name ($chain_id) RootSettler configured: $root_settler (no local FullSettler)"
    else
      warn "$name ($chain_id): fullSettler unset — skipping role checks"
    fi
    return
  fi

  echo "  · $name ($chain_id)"
  local output status=0
  set +e
  output=$(RPC_URL="$rpc" CHAIN_ID="$chain_id" CHAINS_JSON="$CHAINS_JSON" bash "$VERIFY_ROLES" 2>&1)
  status=$?
  set -e

  # Indent verify-roles output under the chain header.
  while IFS= read -r line; do
    [[ -z "$line" ]] && continue
    # Skip the banner lines already covered by our header.
    [[ "$line" == "=== VerifyRoles ===" ]] && continue
    [[ "$line" == chainId:* ]] && continue
    echo "    $line"
  done <<<"$output"

  if [[ "$status" -eq 0 ]]; then
    pass "$name ($chain_id) roles ok"
  else
    fail "$name ($chain_id) roles check failed"
  fi
}

check_proposer_bond() {
  local settlement_chain_id="$1"
  local rpc="$2"
  local name="$3"

  if [[ -z "$rpc" ]]; then
    warn "Proposer bond check skipped ($name RPC unset)"
    return
  fi

  local proposer usdc
  proposer=$(jq -r --arg id "$settlement_chain_id" '.[$id].operationalRoles.proposer // empty' "$CHAINS_JSON")
  usdc=$(jq -r --arg id "$settlement_chain_id" '.[$id].usdcAddress // empty' "$CHAINS_JSON")
  if [[ -z "$proposer" || -z "$usdc" ]]; then
    warn "Proposer / USDC not configured for settlement chain $settlement_chain_id"
    return
  fi

  local raw bal
  raw=$(cast call "$usdc" "balanceOf(address)(uint256)" "$proposer" --rpc-url "$rpc" 2>/dev/null || echo "0")
  bal=$(cast_uint "$raw")
  # Threshold: > 10000 USDC (6 decimals). Compare as strings via awk to avoid bash int overflow.
  if [[ "$bal" =~ ^[0-9]+$ ]] && awk -v b="$bal" 'BEGIN { exit !(b > 10000000000) }'; then
    pass "Proposer USDC balance on $name looks funded ($bal)"
  else
    warn "Proposer USDC balance low on $name ($bal)"
  fi
}

# Resolve the quoter URL for the selected mode from env-specific vars.
resolve_quoter_base() {
  local mode="$1"
  local specific
  if [[ "$mode" == "mainnet" ]]; then
    specific="${QUOTER_API_BASE_URL_MAINNET:-}"
  else
    specific="${QUOTER_API_BASE_URL_TESTNET:-}"
  fi

  if [[ -n "$specific" ]]; then
    printf '%s' "$specific"
    return 0
  fi
  return 1
}

load_env

echo "=== Cross-Swap Pre-flight ($MODE) ==="
echo "SC repo: $SC_ROOT"
echo ""

if [[ ! -f "$CHAINS_JSON" ]]; then
  fail "chains.json not found at $CHAINS_JSON"
  echo ""
  echo -e "${RED}Pre-flight FAILED${NC}"
  exit 1
fi

QUOTER_BASE=""
if QUOTER_BASE=$(resolve_quoter_base "$MODE"); then
  # Export so any child (e.g. quoter-api.js without --base-url) uses the mode URL.
  export QUOTER_API_BASE_URL="$QUOTER_BASE"
  echo "Quoter: $QUOTER_BASE"
  echo ""
else
  warn "QUOTER_API_BASE_URL_${MODE^^} not set — solver/quoter checks will be skipped"
  echo ""
fi

run_testnet() {
  echo "--- RPC health (testnet) ---"
  rpc_block "${SEPOLIA_RPC_URL:-}" "Sepolia"
  rpc_block "${ARBITRUM_SEPOLIA_RPC_URL:-}" "Arbitrum Sepolia"
  rpc_block "${SUBTENSOR_EVM_TESTNET_RPC_URL:-}" "Subtensor 945"

  echo ""
  echo "--- Solver / quoter ---"
  if solver_health "$QUOTER_BASE"; then
    check_solver_settlers 11155111 "Sepolia"
    check_solver_settlers 421614 "Arbitrum Sepolia"
    check_solver_settlers 945 "Subtensor"
    quote_smoke "$QUOTER_BASE" 11155111 945 "Sepolia→Subtensor (USDC)"
    quote_smoke "$QUOTER_BASE" 945 11155111 "Subtensor→Sepolia (USDC)"
  fi

  echo ""
  echo "--- Role grants (per chain) ---"
  check_roles_for_chain 11155111 "Sepolia" "${SEPOLIA_RPC_URL:-}"
  check_roles_for_chain 421614 "Arbitrum Sepolia" "${ARBITRUM_SEPOLIA_RPC_URL:-}"
  check_roles_for_chain 945 "Subtensor" "${SUBTENSOR_EVM_TESTNET_RPC_URL:-}"

  echo ""
  echo "--- Settlement-chain bond ---"
  check_proposer_bond 421614 "${ARBITRUM_SEPOLIA_RPC_URL:-}" "Arb Sepolia"
}

run_mainnet() {
  echo "--- RPC health (mainnet) ---"
  rpc_block "${ETH_RPC_URL:-}" "Ethereum"
  rpc_block "${BASE_RPC_URL:-}" "Base"
  rpc_block "${SUBTENSOR_EVM_RPC_URL:-}" "Subtensor 964"

  echo ""
  echo "--- Solver / quoter ---"
  if solver_health "$QUOTER_BASE"; then
    check_solver_settlers 1 "Ethereum"
    # Base hosts RootSettler only (no FullSettler) — optional if not advertised.
    check_solver_settlers 8453 "Base" optional
    check_solver_settlers 964 "Subtensor"
    quote_smoke "$QUOTER_BASE" 1 964 "Ethereum→Subtensor (USDC)"
    quote_smoke "$QUOTER_BASE" 964 1 "Subtensor→Ethereum (USDC)"
  fi

  echo ""
  echo "--- Role grants (per chain) ---"
  check_roles_for_chain 1 "Ethereum" "${ETH_RPC_URL:-}"
  check_roles_for_chain 8453 "Base" "${BASE_RPC_URL:-}"
  check_roles_for_chain 964 "Subtensor" "${SUBTENSOR_EVM_RPC_URL:-}"

  echo ""
  echo "--- Settlement-chain bond ---"
  check_proposer_bond 8453 "${BASE_RPC_URL:-}" "Base"
}

if [[ "$MODE" == "testnet" ]]; then
  run_testnet
else
  run_mainnet
fi

echo ""
if [[ "$FAILED" -ne 0 ]]; then
  echo -e "${RED}Pre-flight FAILED${NC}"
  exit 1
fi
echo -e "${GREEN}Pre-flight PASSED${NC}"
