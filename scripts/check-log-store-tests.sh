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
#        scripts/check-log-store-tests.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

# Runs a grep for which no match is a result, and fails when the grep itself did. A scan that could
# not run has shown nothing, so the caller ends the check on a failure.
scan() {
  local found=0

  # -a, since GNU grep prints nothing on stdout for a file it takes for binary.
  grep -a "$@" || found=$?

  if [ "$found" -gt 1 ]; then
    echo "error: a scan failed: grep exited $found" >&2
    return "$found"
  fi
}

self_test() {
  # Sourced before the RETURN trap is set, since the end of a sourced file fires that trap too.
  # shellcheck source=scripts/self-test-lib.sh
  . "$(dirname "${BASH_SOURCE[0]}")/self-test-lib.sh"

  local scratch
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-log-store-tests.XXXXXX")"
  trap 'rm -rf "$scratch"' RETURN

  local failures=0 tree="$scratch/case" repo
  repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

  seed() {
    rm -rf "$tree"
    mkdir -p "$tree/Packages/UnitermKit/Tests/LogTests"
    echo 'let store = try OSLogStore(scope: .currentProcessIdentifier)' \
      >"$tree/Packages/UnitermKit/Tests/LogTests/ALogStoreTests.swift"
    cp "$repo/Makefile" "$tree/Makefile"
  }

  # Arguments: a name, accept or reject, and the text a rejection reports.
  expect() {
    local label="$1" want="$2" where="${3:-}" got=0 output

    output="$("$BASH" "${BASH_SOURCE[0]}" "$tree" 2>&1)" || got=$?

    if [ "$want" = "reject" ] && [ "$got" = "0" ]; then
      echo "self-test: $label was accepted" >&2
      failures=1
    elif [ "$want" = "reject" ] && [[ "$output" != *"$where"* ]]; then
      echo "self-test: $label was rejected without $where: $output" >&2
      failures=1
    elif [ "$want" = "accept" ] && [ "$got" != "0" ]; then
      echo "self-test: $label was rejected: $output" >&2
      failures=1
    fi
  }

  seed
  expect "the plain tree" accept

  seed
  echo 'let store = OSLogStore.self' >"$tree/Packages/UnitermKit/Tests/LogTests/ATests.swift"
  expect "a log store read outside its own classes" reject "ATests.swift:1"

  seed
  sed 's/--skip LogStoreTests//' "$repo/Makefile" >"$tree/Makefile"
  expect "a main run that does not skip the classes" reject "does not skip LogStoreTests"

  # A NUL byte or one that is not UTF-8 makes GNU grep take a file for binary.
  gnu_like_grep "$scratch/gnu"

  local byte
  for byte in '\0000' '\0377'; do
    seed
    printf 'let store = OSLogStore.self // %b\n' "$byte" >"$tree/Packages/UnitermKit/Tests/LogTests/ATests.swift"
    PATH="$scratch/gnu:$PATH" expect "a log store read on a line with the byte $byte" reject "ATests.swift:1"
  done

  # A command substitution drops a NUL, so only the other byte can reach a scan of the recipe.
  seed
  perl -pe 's/--skip LogStoreTests/# \xff/' "$repo/Makefile" >"$tree/Makefile"
  PATH="$scratch/gnu:$PATH" expect "a main run that does not skip the classes, with a byte that is not UTF-8" \
    reject "does not skip LogStoreTests"

  seed
  expect_each_scan_checked "$scratch" "grep awk" "$BASH" "${BASH_SOURCE[0]}" "$tree" || failures=1

  seed
  rm -rf "$tree/Packages/UnitermKit/Tests"
  expect "a missing test folder" reject "failed"

  return "$failures"
}

if [ "${1:-}" = "--self-test" ]; then
  self_test
  exit $?
fi

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
HELPER_DIR="Packages/UnitermKit/Tests/LogTestSupport"
status=0

fail() {
  echo "error: $*" >&2
  status=1
}

# BSD grep passes over a folder that is not there without a word when --include is given.
if [ ! -d "$ROOT/Packages/UnitermKit/Tests" ]; then
  echo "error: the scan failed: $ROOT/Packages/UnitermKit/Tests is not a folder" >&2
  exit 1
fi

matches="$(scan -rn "OSLogStore" "$ROOT/Packages/UnitermKit/Tests" --include='*.swift')"

while IFS= read -r match; do
  [ -n "$match" ] || continue
  relative="${match#"$ROOT"/}"
  file="${relative%%:*}"
  rest="${relative#*:}"
  line="${rest%%:*}"

  case "$file" in
  "$HELPER_DIR"/*) continue ;;
  *LogStoreTests.swift) continue ;;
  esac

  fail "$file:$line reads the log store. Move the test into a *LogStoreTests.swift file."
done <<<"$matches"

for target in test-package test-package-shard test-package-planned; do
  # awk reads bytes, so a byte that is not UTF-8 reaches the scans below on every system.
  if ! recipe="$(LC_ALL=C awk -v target="$target" '$0 ~ "^" target ":" { on = 1; next } on && /^[^\t]/ { exit } on { print }' "$ROOT/Makefile")"; then
    echo "error: the scan of the Makefile failed." >&2
    exit 1
  fi
  runs="$(scan -- "swift test" <<<"$recipe")"

  if [ -z "$runs" ]; then
    fail "the $target recipe runs no swift test."
    continue
  fi

  own="--filter LogStoreTests"
  if [ "$target" = test-package-planned ]; then
    own="--filter '\$(log_store_filter)'"
  fi

  main_runs="$(scan -v -F -- "$own" <<<"$runs")"
  unskipped="$(scan -v -- "--skip LogStoreTests" <<<"$main_runs")"
  if [ -n "$unskipped" ]; then
    fail "the $target recipe has a main run that does not skip LogStoreTests."
  fi

  own_runs="$(scan -c -F -- "$own" <<<"$runs")"
  if [ "$own_runs" != 1 ]; then
    fail "the $target recipe does not run LogStoreTests in exactly one run of their own."
  fi
done

# A selected run takes its log store targets from the files that hold the classes.
defined="$(scan "^log_store_targets = .*-name '\*LogStoreTests\.swift'" "$ROOT/Makefile")"
if [ -z "$defined" ]; then
  fail "the Makefile's log_store_targets does not look for *LogStoreTests.swift files."
fi
defined="$(scan '^log_store_filter = .*LogStoreTests$' "$ROOT/Makefile")"
if [ -z "$defined" ]; then
  fail "the Makefile's log_store_filter does not take LogStoreTests classes."
fi

if [ "$status" = "0" ]; then
  echo "Log store tests run in a test process of their own."
fi

exit "$status"
