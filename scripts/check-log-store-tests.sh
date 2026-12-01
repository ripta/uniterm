#!/usr/bin/env bash
#
# Fails when a package test reads the unified log store outside a test class of its own process.
#
# The unified log quarantines a process for high logging volume and drops its later records. A full
# package run hosts many web views, and WebKit's own logging puts the test process over that limit.
# A log-store read in that process then sees nothing. So every test that reads `OSLogStore` lives in
# a file named `*LogStoreTests.swift`, or in LogTestSupport. `make test-package` skips those classes
# in its main run and runs them in a second `swift test` of their own.
#
# Usage: scripts/check-log-store-tests.sh [root]
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
HELPER_DIR="Packages/UnitermKit/Tests/LogTestSupport"
status=0

fail() {
  echo "error: $*" >&2
  status=1
}

while IFS= read -r match; do
  relative="${match#"$ROOT"/}"
  file="${relative%%:*}"
  rest="${relative#*:}"
  line="${rest%%:*}"

  case "$file" in
  "$HELPER_DIR"/*) continue ;;
  *LogStoreTests.swift) continue ;;
  esac

  fail "$file:$line reads the log store. Move the test into a *LogStoreTests.swift file."
done < <(grep -rn "OSLogStore" "$ROOT/Packages/UnitermKit/Tests" --include='*.swift' 2>/dev/null || true)

recipe="$(awk '/^test-package:/ { on = 1; next } on && /^[^\t]/ { exit } on { print }' "$ROOT/Makefile")"

if ! grep -q -- "--skip LogStoreTests" <<<"$recipe"; then
  fail "the test-package recipe does not skip LogStoreTests in its main run."
fi

if ! grep -q -- "--filter LogStoreTests" <<<"$recipe"; then
  fail "the test-package recipe does not run LogStoreTests in a run of their own."
fi

if [ "$status" = "0" ]; then
  echo "Log store tests run in a test process of their own."
fi

exit "$status"
