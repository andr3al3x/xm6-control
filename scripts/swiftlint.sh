#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

SWIFTLINT_BIN="$(mise which swiftlint)"
DYLD_FRAMEWORK_PATH="$(xcode-select -p)/usr/lib" \
  "$SWIFTLINT_BIN" lint --strict --config .swiftlint.yml --no-cache
