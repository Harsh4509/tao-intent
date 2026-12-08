#!/usr/bin/env bash
# Shared helpers for open-intent shell scripts.
# Source after REPO_ROOT is set: source "$SCRIPT_DIR/open-intent-lib.sh"

OPEN_EVENT_TOPIC0="0x3448bbc2203c608599ad448eeb1007cea04b788ac631f9f558e8dd01a3c27b3d"

# Resolve the forge broadcast JSON for a script contract on a chain.
# Optional third arg is the entrypoint name (e.g. runNoSwap, runWithSwap, runNoSwapBatch).
resolve_forge_broadcast_file() {
  local contract_script="$1"
  local chain_id="$2"
  local sig_name="${3:-}"
  local dir="${REPO_ROOT}/broadcast/${contract_script}/${chain_id}"

  if [ ! -d "$dir" ]; then
    return 1
  fi

  if [ -n "$sig_name" ] && [ -f "$dir/${sig_name}-latest.json" ]; then
    echo "$dir/${sig_name}-latest.json"
    return 0
  fi

  if [ -f "$dir/run-latest.json" ]; then
    echo "$dir/run-latest.json"
    return 0
  fi

  local newest
  newest="$(ls -t "$dir"/run-*.json 2>/dev/null | head -1 || true)"
  if [ -n "$newest" ]; then
    echo "$newest"
    return 0
  fi

  return 1
}

print_intent_open_result_from_output() {
  local output="$1"
  local line
  while IFS= read -r line; do
    echo "$line"
  done < <(grep 'INTENT_OPEN_RESULT' <<<"$output" || true)
}

print_order_ids_from_broadcast() {
  local broadcast_file="$1"
  if [ ! -f "$broadcast_file" ]; then
    echo "Warning: broadcast file not found ($broadcast_file); cannot print order ID" >&2
    return 0
  fi
  local order_ids
  order_ids="$(jq -r --arg topic "$OPEN_EVENT_TOPIC0" \
    '[.receipts[].logs[] | select(.topics[0] == $topic) | .topics[1]] | .[]' \
    "$broadcast_file")"
  if [ -z "$order_ids" ]; then
    echo "Warning: no Open event in broadcast receipts ($broadcast_file)" >&2
    return 0
  fi
  local order_id
  while IFS= read -r order_id; do
    echo "Order ID: $order_id"
  done <<<"$order_ids"
}

print_open_results_from_forge_run() {
  local contract_script="$1"
  local chain_id="$2"
  local sig_name="${3:-}"
  local forge_output="$4"

  print_intent_open_result_from_output "$forge_output"

  local broadcast_file
  if broadcast_file="$(resolve_forge_broadcast_file "$contract_script" "$chain_id" "$sig_name")"; then
    print_order_ids_from_broadcast "$broadcast_file"
  else
    echo "Warning: could not resolve broadcast file for $contract_script on chain $chain_id" >&2
  fi
}
