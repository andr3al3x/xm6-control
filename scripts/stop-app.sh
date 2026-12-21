#!/usr/bin/env bash
# Stops running copies of this repo's build/XM6Control.app, and no other copy.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd -P)"
EXECUTABLE="$ROOT_DIR/build/XM6Control.app/Contents/MacOS/XM6Control"

# Matches the launch path, not the file on disk: rebuilding replaces the binary under a running copy.
running_pids() {
  ps -axww -o pid=,comm= | EXECUTABLE="$EXECUTABLE" awk '{
    pid = $1
    sub(/^[ \t]*[0-9]+[ \t]+/, "")
    if ($0 == ENVIRON["EXECUTABLE"]) print pid
  }'
}

PIDS="$(running_pids)"
if [[ -n "$PIDS" ]]; then
  echo "Stopping previous build (pid $(echo $PIDS))..."
  # shellcheck disable=SC2086
  kill $PIDS
  for _ in {1..50}; do
    [[ -z "$(running_pids)" ]] && break
    sleep 0.1
  done
  if [[ -n "$(running_pids)" ]]; then
    echo "ERROR: $EXECUTABLE is still running after 5s." >&2
    exit 1
  fi
fi

OTHERS="$(ps -axww -o pid=,comm= | grep '/XM6Control$' || true)"
if [[ -n "$OTHERS" ]]; then
  echo "WARNING: other XM6Control copies are still running and were left alone:" >&2
  echo "$OTHERS" >&2
fi
