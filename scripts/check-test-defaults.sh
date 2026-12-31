#!/usr/bin/env bash
#
# Fails when a test opens a named defaults domain without the TestDefaults helper.
#
# A named domain leaves a plist in ~/Library/Preferences. Emptying it with removePersistentDomain
# does not delete the file, and cfprefsd rewrites an emptied file about 20 seconds later. Only
# TestDefaults.discard() deletes it for good. So only DefaultsTestSupport may open a suite or
# write a persistent domain by name.
#
# Usage: scripts/check-test-defaults.sh [root]
#        scripts/check-test-defaults.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

HELPER_DIR="Packages/UnitermKit/Tests/DefaultsTestSupport"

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
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-test-defaults.XXXXXX")"
  trap 'rm -rf "$scratch"' RETURN

  local failures=0 tree="$scratch/case"

  seed() {
    rm -rf "$tree"
    mkdir -p "$tree/$HELPER_DIR" "$tree/UITests"
    echo 'let a = UserDefaults(suiteName: name)' >"$tree/$HELPER_DIR/Helper.swift"
    echo 'let b = TestDefaults()' >"$tree/UITests/A.swift"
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
  echo 'let b = UserDefaults(suiteName: "x")' >"$tree/UITests/A.swift"
  expect "a named domain outside the helper" reject "UITests/A.swift:1"

  # A NUL byte or one that is not UTF-8 makes GNU grep take a file for binary.
  gnu_like_grep "$scratch/gnu"

  local byte
  for byte in '\0000' '\0377'; do
    seed
    printf 'let b = UserDefaults(suiteName: "x") // %b\n' "$byte" >"$tree/UITests/A.swift"
    PATH="$scratch/gnu:$PATH" expect "a named domain on a line with the byte $byte" reject "UITests/A.swift:1"
  done

  seed
  expect_each_scan_checked "$scratch" "grep" "$BASH" "${BASH_SOURCE[0]}" "$tree" || failures=1

  seed
  rm -rf "$tree/UITests"
  expect "a folder that is gone" reject "failed"

  return "$failures"
}

if [ "${1:-}" = "--self-test" ]; then
  self_test
  exit $?
fi

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
status=0

fail() {
  echo "error: $*" >&2
  status=1
}

pattern='UserDefaults[[:space:]]*\([[:space:]]*suiteName:|setPersistentDomain[[:space:]]*\('

# BSD grep passes over a folder that is not there without a word when --include is given.
source_dirs=(
  "$ROOT/Packages/UnitermKit/Tests"
  "$ROOT/UITests"
)
for dir in "${source_dirs[@]}"; do
  if [ ! -d "$dir" ]; then
    echo "error: the scan failed: $dir is not a folder" >&2
    exit 1
  fi
done

matches="$(scan -rnE "$pattern" "${source_dirs[@]}" --include='*.swift')"

while IFS= read -r match; do
  [ -n "$match" ] || continue
  relative="${match#"$ROOT"/}"
  file="${relative%%:*}"
  rest="${relative#*:}"
  line="${rest%%:*}"

  case "$file" in
  "$HELPER_DIR"/*) continue ;;
  esac

  fail "$file:$line opens a named defaults domain. Use TestDefaults from DefaultsTestSupport."
done <<<"$matches"

if [ "$status" = "0" ]; then
  echo "Tests open named defaults domains only through TestDefaults."
fi

exit "$status"
