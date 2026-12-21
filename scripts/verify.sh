#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

MIN_PROTOCOL_LINE_COVERAGE=65
MIN_APPCORE_LINE_COVERAGE=52

PERIPHERY_BIN="$(mise which periphery)"

echo "==> [1/5] SwiftLint (AST complexity, safety, architecture boundaries)"
./scripts/swiftlint.sh

echo "==> [2/5] Apple swift-format lint"
swift format lint --strict --configuration .swift-format -r -p Sources Tests

echo "==> [3/5] Unit tests + line coverage gates"
# shellcheck disable=SC2086
swift test --enable-code-coverage ${SWIFT_BUILD_FLAGS:-} -Xswiftc -warnings-as-errors

# shellcheck disable=SC2086
BIN_DIR="$(swift build --show-bin-path ${SWIFT_BUILD_FLAGS:-})"
PROFDATA="$BIN_DIR/codecov/default.profdata"

gate_coverage() {
  local module="$1" floor="$2"
  shift 2
  local test_bin="$BIN_DIR/XM6ControlPackageTests.xctest/Contents/MacOS/XM6ControlPackageTests"
  if [[ ! -f "$test_bin" ]]; then
    test_bin="$BIN_DIR/${module}Tests.xctest/Contents/MacOS/${module}Tests"
  fi
  if [[ ! -f "$PROFDATA" || ! -f "$test_bin" ]]; then
    echo "ERROR: Coverage artifacts not found at $PROFDATA and $test_bin" >&2
    exit 1
  fi

  local report line_cov
  report="$(xcrun llvm-cov report "$test_bin" -instr-profile="$PROFDATA" "$@" "Sources/$module")"
  echo "$report"
  line_cov="$(echo "$report" | awk '/^TOTAL/ { gsub(/%/, "", $10); print $10 }')"
  if awk "BEGIN { exit !($line_cov + 0 < $floor) }"; then
    echo "ERROR: $module line coverage (${line_cov}%) is below ${floor}%." >&2
    exit 1
  fi
  echo "OK: $module line coverage is ${line_cov}% (>= ${floor}%)."
}

gate_coverage XM6Protocol "$MIN_PROTOCOL_LINE_COVERAGE"
# RFCOMMTransport wraps IOBluetooth and needs real hardware to run.
gate_coverage XM6AppCore "$MIN_APPCORE_LINE_COVERAGE" -ignore-filename-regex='RFCOMMTransport\.swift'

echo "==> [4/5] Periphery dead-code scan"
INDEX_STORE=""
for candidate in ".build/out" ".build/debug/index/store" ".build/arm64-apple-macosx/debug/index/store"; do
  if [[ -d "$candidate/v5" ]]; then
    INDEX_STORE="$candidate"
    break
  fi
done
if [[ -z "$INDEX_STORE" ]]; then
  echo "ERROR: Could not locate Swift index store under .build/." >&2
  exit 1
fi
"$PERIPHERY_BIN" scan --skip-build --index-store-path "$INDEX_STORE" --config .periphery.yml

echo "==> [5/5] Release build (warnings as errors)"
# shellcheck disable=SC2086
swift build -c release ${SWIFT_BUILD_FLAGS:-} -Xswiftc -warnings-as-errors

echo "ALL CHECKS PASSED."
