#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

echo "==> [1/5] Architecture & invariant checks"
if grep -rnE "import (IOBluetooth|AppKit|SwiftUI|ServiceManagement)" Sources/XM6Protocol; then
  echo "ERROR: Sources/XM6Protocol must not import platform/UI frameworks." >&2
  exit 1
fi
if grep -rnE "^\s*@State\b" Sources/XM6Control/UI; then
  echo "ERROR: Avoid @State in Sources/XM6Control/UI (breaks CommandLineTools-only builds)." >&2
  exit 1
fi
echo "OK: Module boundaries and invariants hold."

echo "==> [2/5] Complexity & file-size checks"
python3 scripts/complexity_check.py

echo "==> [3/5] Swift lint (swift format lint --strict)"
swift format lint --strict --configuration .swift-format -r -p Sources Tests

echo "==> [4/5] Unit tests (warnings as errors)"
# shellcheck disable=SC2086
swift test ${SWIFT_BUILD_FLAGS:-} -Xswiftc -warnings-as-errors

echo "==> [5/5] Release build (warnings as errors)"
# shellcheck disable=SC2086
swift build -c release ${SWIFT_BUILD_FLAGS:-} -Xswiftc -warnings-as-errors

echo "ALL CHECKS PASSED."
