#!/usr/bin/env bash
#
# Fails when a package test reads the unified log store outside a test class of its own process.
#
# The unified log quarantines a process for high logging volume and drops its later records. A full
# package run hosts many web views, and WebKit's own logging puts the test process over that limit.
# A log-store read in that process then sees nothing. So every test that reads `OSLogStore` lives in
# a file named `*LogStoreTests.swift`, or in LogTestSupport. `make test-package` skips those classes
# in its main run and runs them in a second `swift test` of their own. `make test-package-shard`
# skips them in each half's main run, and runs them in a `swift test` of their own in one half.
# `make test-package-planned` does the same for the targets CI's subsets name, and runs the classes
# of those targets alone.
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

for target in test-package test-package-shard test-package-planned; do
  recipe="$(awk -v target="$target" '$0 ~ "^" target ":" { on = 1; next } on && /^[^\t]/ { exit } on { print }' "$ROOT/Makefile")"
  runs="$(grep -- "swift test" <<<"$recipe" || true)"

  if [ -z "$runs" ]; then
    fail "the $target recipe runs no swift test."
    continue
  fi

  own="--filter LogStoreTests"
  if [ "$target" = test-package-planned ]; then
    own="--filter '\$(log_store_filter)'"
  fi

  if grep -v -F -- "$own" <<<"$runs" | grep -v -q -- "--skip LogStoreTests"; then
    fail "the $target recipe has a main run that does not skip LogStoreTests."
  fi

  if [ "$(grep -c -F -- "$own" <<<"$runs")" != 1 ]; then
    fail "the $target recipe does not run LogStoreTests in exactly one run of their own."
  fi
done

# A selected run takes its log store targets from the files that hold the classes.
if ! grep -q "^log_store_targets = .*-name '\*LogStoreTests\.swift'" "$ROOT/Makefile"; then
  fail "the Makefile's log_store_targets does not look for *LogStoreTests.swift files."
fi
if ! grep -q '^log_store_filter = .*LogStoreTests$' "$ROOT/Makefile"; then
  fail "the Makefile's log_store_filter does not take LogStoreTests classes."
fi

if [ "$status" = "0" ]; then
  echo "Log store tests run in a test process of their own."
fi

exit "$status"
