#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
cd "$ROOT_DIR"

MIN_PROTOCOL_LINE_COVERAGE=65

find_tool() {
  local name="$1"
  local mise_bin
  mise_bin="$(find "$HOME/.local/share/mise/installs/$name" -maxdepth 2 -type f -name "$name" 2>/dev/null | head -n 1 || true)"
  if [[ -n "$mise_bin" && -x "$mise_bin" ]]; then
    echo "$mise_bin"
    return 0
  fi
  if command -v "$name" >/dev/null 2>&1; then
    command -v "$name"
    return 0
  fi
  echo "ERROR: '$name' not found. Run 'mise install' to install repo tools." >&2
  return 1
}

SWIFTLINT_BIN="$(find_tool swiftlint)"
PERIPHERY_BIN="$(find_tool periphery)"

echo "==> [1/5] SwiftLint (AST complexity, safety, architecture boundaries)"
DYLD_FRAMEWORK_PATH=/Library/Developer/CommandLineTools/usr/lib \
  "$SWIFTLINT_BIN" lint --strict --config .swiftlint.yml --no-cache

echo "==> [2/5] Apple swift-format lint"
swift format lint --strict --configuration .swift-format -r -p Sources Tests

echo "==> [3/5] Unit tests + XM6Protocol coverage gate (>= ${MIN_PROTOCOL_LINE_COVERAGE}%)"
# shellcheck disable=SC2086
swift test --enable-code-coverage ${SWIFT_BUILD_FLAGS:-} -Xswiftc -warnings-as-errors

# shellcheck disable=SC2086
BIN_DIR="$(swift build --show-bin-path ${SWIFT_BUILD_FLAGS:-})"
PROFDATA="$BIN_DIR/codecov/default.profdata"
TEST_BIN="$BIN_DIR/XM6ControlPackageTests.xctest/Contents/MacOS/XM6ControlPackageTests"
if [[ ! -f "$TEST_BIN" ]]; then
  TEST_BIN="$BIN_DIR/XM6ProtocolTests.xctest/Contents/MacOS/XM6ProtocolTests"
fi

if [[ -f "$PROFDATA" && -f "$TEST_BIN" ]]; then
  COV_REPORT="$(xcrun llvm-cov report "$TEST_BIN" -instr-profile="$PROFDATA" Sources/XM6Protocol)"
  echo "$COV_REPORT"
  LINE_COV="$(echo "$COV_REPORT" | awk '/^TOTAL/ { gsub(/%/, "", $10); print $10 }')"
  if awk "BEGIN { exit !($LINE_COV + 0 < $MIN_PROTOCOL_LINE_COVERAGE) }"; then
    echo "ERROR: XM6Protocol line coverage (${LINE_COV}%) is below ${MIN_PROTOCOL_LINE_COVERAGE}%." >&2
    exit 1
  fi
  echo "OK: XM6Protocol line coverage is ${LINE_COV}% (>= ${MIN_PROTOCOL_LINE_COVERAGE}%)."
else
  echo "ERROR: Coverage artifacts not found at $PROFDATA" >&2
  exit 1
fi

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
