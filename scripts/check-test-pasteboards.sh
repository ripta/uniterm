#!/usr/bin/env bash
#
# Fails when Swift code makes a pasteboard with NSPasteboard.withUniqueName().
#
# Its names are not unique across processes made at the same moment. 60 processes that each made
# 20 such pasteboards at once shared 3 names. `swift test --parallel` runs every test in its own
# process, so two tests could share one "private" pasteboard: one test's clear or image then lands
# in the other's. Name the pasteboard with a UUID instead, and release it when done.
#
# Usage: scripts/check-test-pasteboards.sh [root]
#        scripts/check-test-pasteboards.sh --self-test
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
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-test-pasteboards.XXXXXX")"
  trap 'rm -rf "$scratch"' RETURN

  local failures=0 tree="$scratch/case"

  seed() {
    rm -rf "$tree"
    mkdir -p "$tree/App" "$tree/Packages/UnitermKit" "$tree/UITests" "$tree/UITestFixtures"
    echo 'let a = NSPasteboard(name: name)' >"$tree/App/Main.swift"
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
  echo 'let a = NSPasteboard.withUniqueName()' >"$tree/App/Main.swift"
  expect "a pasteboard with a unique name" reject "App/Main.swift:1"

  # A NUL byte or one that is not UTF-8 makes GNU grep take a file for binary.
  gnu_like_grep "$scratch/gnu"

  local byte
  for byte in '\0000' '\0377'; do
    seed
    printf 'let a = NSPasteboard.withUniqueName() // %b\n' "$byte" >"$tree/App/Main.swift"
    PATH="$scratch/gnu:$PATH" expect "a unique name on a line with the byte $byte" reject "App/Main.swift:1"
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

# BSD grep passes over a folder that is not there without a word when --include is given.
source_dirs=(
  "$ROOT/App"
  "$ROOT/Packages/UnitermKit"
  "$ROOT/UITests"
  "$ROOT/UITestFixtures"
)
for dir in "${source_dirs[@]}"; do
  if [ ! -d "$dir" ]; then
    echo "error: the scan failed: $dir is not a folder" >&2
    exit 1
  fi
done

matches="$(scan -rn "withUniqueName" "${source_dirs[@]}" --include='*.swift' --exclude-dir=.build)"

while IFS= read -r match; do
  [ -n "$match" ] || continue
  relative="${match#"$ROOT"/}"
  file="${relative%%:*}"
  rest="${relative#*:}"
  line="${rest%%:*}"

  echo "error: $file:$line calls NSPasteboard.withUniqueName(), whose names can repeat across processes." \
    'Use NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)")).' >&2
  status=1
done <<<"$matches"

if [ "$status" = "0" ]; then
  echo "No Swift code makes a pasteboard with a name that can repeat across processes."
fi

exit "$status"
