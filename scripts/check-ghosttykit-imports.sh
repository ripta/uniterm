#!/usr/bin/env bash
#
# Fails when any code outside the terminal surface module can reach GhosttyKit.
#
# libghostty is reached only through the terminal surface protocol. So only the TerminalSurface
# target may depend on GhosttyKit, and only its own sources and tests may import it. Inside that
# module, the import must be `internal import`, so no libghostty type leaks through public API.
#
# Usage: scripts/check-ghosttykit-imports.sh [root]
#        scripts/check-ghosttykit-imports.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

self_test() {
  # Sourced before the RETURN trap is set, since the end of a sourced file fires that trap too.
  # shellcheck source=scripts/self-test-lib.sh
  . "$(dirname "${BASH_SOURCE[0]}")/self-test-lib.sh"

  local scratch self
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-ghosttykit-imports.XXXXXX")"
  trap 'rm -rf "$scratch"' RETURN
  self="${BASH_SOURCE[0]}"

  local failures=0 tree="$scratch/case"

  # A scan step that runs and fails, the way a crash or an unreadable tree would.
  mkdir -p "$scratch/broken-python" "$scratch/broken-grep"
  printf '#!/bin/sh\nexit 1\n' >"$scratch/broken-python/python3"
  printf '#!/bin/sh\nexit 2\n' >"$scratch/broken-grep/grep"
  chmod +x "$scratch/broken-python/python3" "$scratch/broken-grep/grep"

  seed() {
    rm -rf "$tree"
    mkdir -p "$tree/App" "$tree/Helpers" "$tree/UITests" "$tree/UITestFixtures" \
      "$tree/Packages/UnitermKit/Sources/TerminalSurface" "$tree/Packages/UnitermKit/Sources/WindowKit" \
      "$tree/Packages/UnitermKit/Tests" "$tree/uniterm.xcodeproj"

    echo 'internal import GhosttyKit' >"$tree/Packages/UnitermKit/Sources/TerminalSurface/Surface.swift"
    echo 'import Foundation' >"$tree/Packages/UnitermKit/Sources/WindowKit/Window.swift"
    manifest '.target(name: "TerminalSurface", dependencies: ["GhosttyKit"])'
    echo '/* Verify GhosttyKit */' >"$tree/uniterm.xcodeproj/project.pbxproj"
  }

  manifest() {
    printf 'let targets = [\n  %s,\n]\n' "$1" >"$tree/Packages/UnitermKit/Package.swift"
  }

  # Arguments: a name, accept or reject, the text a rejection reports, and a folder of stand-in tools.
  expect() {
    local name="$1" want="$2" where="${3:-}" tools="${4:-}" got=0 output

    output="$(PATH="${tools:+$tools:}$PATH" "$BASH" "$self" "$tree" 2>&1)" || got=$?

    if [ "$want" = "reject" ] && [ "$got" = "0" ]; then
      echo "self-test: $name was accepted" >&2
      failures=1
    elif [ "$want" = "reject" ] && [[ "$output" != *"$where"* ]]; then
      echo "self-test: $name was rejected without $where: $output" >&2
      failures=1
    elif [ "$want" = "accept" ] && [ "$got" != "0" ]; then
      echo "self-test: $name was rejected: $output" >&2
      failures=1
    fi
  }

  seed
  expect "the plain tree" accept

  seed
  echo 'import GhosttyKit' >"$tree/Packages/UnitermKit/Sources/WindowKit/Forge.swift"
  expect "an import outside the terminal surface" reject "imports GhosttyKit"

  seed
  echo 'public import GhosttyKit' >"$tree/Packages/UnitermKit/Sources/TerminalSurface/Surface.swift"
  expect "a re-export" reject "re-exports GhosttyKit"

  seed
  echo 'import GhosttyKit' >"$tree/Packages/UnitermKit/Sources/TerminalSurface/Surface.swift"
  expect "an import that is not internal" reject "must use"

  seed
  manifest '.target(name: "WindowKit", dependencies: ["GhosttyKit"])'
  expect "a package dependency" reject "outside the TerminalSurface target"

  seed
  echo 'GhosttyKit.xcframework in Frameworks' >"$tree/uniterm.xcodeproj/project.pbxproj"
  expect "the app linking the library" reject "outside the build verification step"

  # A NUL byte or one that is not UTF-8 makes GNU grep take a file for binary.
  gnu_like_grep "$scratch/gnu"

  local byte surface="$tree/Packages/UnitermKit/Sources/TerminalSurface/Surface.swift"
  for byte in '\0000' '\0377'; do
    seed
    printf 'public import GhosttyKit // %b\n' "$byte" >"$surface"
    expect "a re-export on a line with the byte $byte" reject "re-exports GhosttyKit" "$scratch/gnu"

    seed
    printf 'import GhosttyKit // %b\n' "$byte" >"$surface"
    expect "a plain import on a line with the byte $byte" reject "must use" "$scratch/gnu"

    seed
    printf 'GhosttyKit.xcframework in Frameworks %b\n' "$byte" >"$tree/uniterm.xcodeproj/project.pbxproj"
    expect "the app linking the library on a line with the byte $byte" \
      reject "outside the build verification step" "$scratch/gnu"
  done

  seed
  expect_each_scan_checked "$scratch" "grep python3" "$BASH" "$self" "$tree" || failures=1

  seed
  expect "a manifest scan that fails" reject "failed" "$scratch/broken-python"

  seed
  expect "an import scan that fails" reject "failed" "$scratch/broken-grep"

  seed
  rm -rf "$tree/UITests"
  expect "a source folder the import scan cannot read" reject "failed"

  seed
  rm "$tree/Packages/UnitermKit/Package.swift"
  expect "a missing manifest" reject "failed"

  seed
  rm "$tree/uniterm.xcodeproj/project.pbxproj"
  expect "a missing project" reject "failed"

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

# An import is any line that starts with optional modifiers, `import`, and a GhosttyKit module path.
# `@_exported` and `public` re-export the module, so they get their own message.
import_pattern='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*(public[[:space:]]+|package[[:space:]]+|internal[[:space:]]+|fileprivate[[:space:]]+|private[[:space:]]+)?(@[A-Za-z_]+[[:space:]]+)*import[[:space:]]+(struct[[:space:]]+|class[[:space:]]+|enum[[:space:]]+|func[[:space:]]+|var[[:space:]]+|let[[:space:]]+|typealias[[:space:]]+|protocol[[:space:]]+)?GhosttyKit([[:space:].]|$)'

# Runs a grep for which no match is a result, and fails when the grep itself did. A scan that could
# not run has shown nothing, so call this only where set -e ends the check.
scan() {
  local found=0

  # -a, since GNU grep prints nothing on stdout for a file it takes for binary.
  grep -a "$@" || found=$?

  if [ "$found" -gt 1 ]; then
    echo "error: a scan failed: grep exited $found" >&2
    return "$found"
  fi
}

allowed_dirs=(
  "Packages/UnitermKit/Sources/TerminalSurface"
  "Packages/UnitermKit/Tests/TerminalSurfaceTests"
)

# BSD grep passes over a folder that is not there without a word when --include is given.
source_dirs=(
  "$ROOT/App"
  "$ROOT/Helpers"
  "$ROOT/UITests"
  "$ROOT/UITestFixtures"
  "$ROOT/Packages/UnitermKit/Sources"
  "$ROOT/Packages/UnitermKit/Tests"
)
for dir in "${source_dirs[@]}"; do
  if [ ! -d "$dir" ]; then
    echo "error: the import scan failed: $dir is not a folder" >&2
    exit 1
  fi
done

importers="$(scan -rlE "$import_pattern" "${source_dirs[@]}" --include='*.swift')"

while IFS= read -r file; do
  [ -n "$file" ] || continue
  relative="${file#"$ROOT"/}"

  allowed=0
  for dir in "${allowed_dirs[@]}"; do
    case "$relative" in
    "$dir"/*) allowed=1 ;;
    esac
  done

  if [ "$allowed" = "0" ]; then
    fail "$relative imports GhosttyKit. Only the TerminalSurface module may."
    continue
  fi

  case "$relative" in
  Packages/UnitermKit/Sources/TerminalSurface/*)
    reexports="$(scan -E '^[[:space:]]*(@_exported[[:space:]]+|public[[:space:]]+|package[[:space:]]+)+import[[:space:]]+GhosttyKit' "$file")"
    if [ -n "$reexports" ]; then
      fail "$relative re-exports GhosttyKit. Use \`internal import GhosttyKit\`."
    else
      imports="$(scan -E "$import_pattern" "$file")"
      others="$(scan -vE '^[[:space:]]*internal[[:space:]]+import[[:space:]]+GhosttyKit' <<<"$imports")"
      [ -z "$others" ] || fail "$relative must use \`internal import GhosttyKit\`."
    fi
    ;;
  esac
done <<<"$importers"

# Only TerminalSurface may list GhosttyKit as a dependency in the package manifest.
manifest="$ROOT/Packages/UnitermKit/Package.swift"
read -r -d '' manifest_check <<'PY' || true
import re
import sys

text = open(sys.argv[1]).read()
for match in re.finditer(r"\.(target|testTarget|executableTarget)\(\s*name:\s*\"([A-Za-z0-9_]+)\"", text):
    start = match.start()
    depth = 0
    end = start
    for index in range(start, len(text)):
        if text[index] == "(":
            depth += 1
        elif text[index] == ")":
            depth -= 1
            if depth == 0:
                end = index
                break
    body = text[start:end]
    if "GhosttyKit" in body and match.group(2) != "TerminalSurface":
        print(" ".join(body.split()))
PY

if ! found="$(python3 -I -c "$manifest_check" "$manifest")"; then
  echo "error: the scan of Package.swift failed" >&2
  exit 1
fi

while IFS= read -r line; do
  [ -z "$line" ] || fail "Package.swift names GhosttyKit outside the TerminalSurface target: $line"
done <<<"$found"

# The Xcode project must not link GhosttyKit into the app directly.
project="$ROOT/uniterm.xcodeproj/project.pbxproj"
references="$(scan -E 'GhosttyKit' "$project")"
if [ -n "$references" ]; then
  outside="$(scan -vE 'Verify GhosttyKit|GhosttyKit\.xcframework/Info\.plist|build-ghostty|ghostty-verified' <<<"$references")"
  [ -z "$outside" ] || fail "uniterm.xcodeproj references GhosttyKit outside the build verification step."
fi

if [ "$status" = "0" ]; then
  echo "GhosttyKit is imported only by the TerminalSurface module."
fi

exit "$status"
