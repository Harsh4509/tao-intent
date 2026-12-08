#!/usr/bin/env bash
#
# Open random intents using the smallest configured amount.
# Runs sequentially to avoid same-sender nonce races on each origin chain.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
OPEN_INTENT_ONCE="$SCRIPT_DIR/open-intent-random-once.sh"
INTENT_COUNT=10

cd "$REPO_ROOT"

usage() {
  cat <<'USAGE'
Usage: script/open-intent-burst.sh [--intent-count COUNT] [OPEN_INTENT_RANDOM_ONCE_ARGS...]

Runs COUNT sequential calls to:
  script/open-intent-random-once.sh --smallest-amount

Options:
  --intent-count COUNT  Number of intents to open. Default: 10.
  -h, --help           Show this help.

Any extra args are forwarded to open-intent-random-once.sh.
USAGE
}

OPEN_INTENT_ARGS=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    --intent-count)
      if [ "$#" -lt 2 ]; then
        echo "Error: --intent-count requires a value" >&2
        exit 1
      fi
      INTENT_COUNT="$2"
      shift 2
      ;;
    --intent-count=*)
      INTENT_COUNT="${1#*=}"
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      OPEN_INTENT_ARGS+=("$1")
      shift
      ;;
  esac
done

if [[ ! "$INTENT_COUNT" =~ ^[1-9][0-9]*$ ]]; then
  echo "Error: --intent-count must be a positive integer, got: $INTENT_COUNT" >&2
  exit 1
fi

if [ ! -x "$OPEN_INTENT_ONCE" ]; then
  echo "Error: $OPEN_INTENT_ONCE is not executable" >&2
  exit 1
fi

for i in $(seq 1 "$INTENT_COUNT"); do
  echo "=== Burst intent $i/$INTENT_COUNT started at $(date -u +%Y-%m-%dT%H:%M:%SZ) ==="
  "$OPEN_INTENT_ONCE" --smallest-amount "${OPEN_INTENT_ARGS[@]}"
  echo "Burst intent $i/$INTENT_COUNT completed."
done

echo "Burst complete: all $INTENT_COUNT intents finished successfully."
