#!/usr/bin/env bash
#
# Fails when Janet can reach the app process.
#
# Janet never runs in the app. A script that exhausts memory or crashes the VM would end every
# shell in every window, so each VM lives in a helper process. Only the script helper targets may
# depend on the Janet C target, and the Xcode project may link it only into the helper commands.
#
# Usage: scripts/check-janet-isolation.sh [root]
#        scripts/check-janet-isolation.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

self_test() {
  local scratch self
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-janet-isolation.XXXXXX")"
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
      "$tree/Packages/UnitermKit/Sources/ScriptRuntime" "$tree/Packages/UnitermKit/Sources/WindowKit" \
      "$tree/Packages/UnitermKit/Tests" "$tree/uniterm.xcodeproj"

    echo 'import CJanet' >"$tree/Packages/UnitermKit/Sources/ScriptRuntime/VM.swift"
    echo 'import Foundation' >"$tree/Packages/UnitermKit/Sources/WindowKit/Window.swift"
    manifest '.target(name: "WindowKit")'
    project ScriptHost
  }

  manifest() {
    printf 'let targets = [\n  .target(name: "CJanet"),\n  %s,\n]\n' "$1" >"$tree/Packages/UnitermKit/Package.swift"
  }

  # An Xcode project whose app target links one package product.
  project() {
    printf '\t\t%s /* %s */ = {\n\t\t\tisa = XCSwiftPackageProductDependency;\n\t\t};\n' \
      AAAAAAAAAAAAAAAAAAAAAAAA "$1" >"$tree/uniterm.xcodeproj/project.pbxproj"
    printf '\t\t%s /* uniterm */ = {\n\t\t\tisa = PBXNativeTarget;\n\t\t\tname = uniterm;\n' \
      BBBBBBBBBBBBBBBBBBBBBBBB >>"$tree/uniterm.xcodeproj/project.pbxproj"
    printf '\t\t\tpackageProductDependencies = (\n\t\t\t\tAAAAAAAAAAAAAAAAAAAAAAAA,\n\t\t\t);\n\t\t};\n' \
      >>"$tree/uniterm.xcodeproj/project.pbxproj"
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
  echo 'import CJanet' >"$tree/Packages/UnitermKit/Sources/WindowKit/Forge.swift"
  expect "an import outside the script helper" reject "imports Janet"

  seed
  manifest '.target(name: "WindowKit", dependencies: ["CJanet"])'
  expect "a package dependency" reject "WindowKit depend on CJanet"

  seed
  manifest '.target(name: "ScriptHost", dependencies: ["ScriptRuntime"])'
  expect "a dependency of the script host" reject "makes ScriptHost depend on Janet"

  seed
  project ScriptRuntime
  expect "the app linking the runtime" reject "the uniterm target links ScriptRuntime"

  seed
  expect "a manifest and project scan that fails" reject "failed" "$scratch/broken-python"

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

# The targets that may name CJanet, or ScriptRuntime which carries it. A new helper is added here
# and nowhere else.
allowed_targets="CJanet ScriptRuntime ScriptHelper"

import_pattern='^[[:space:]]*(@[A-Za-z_]+[[:space:]]+)*(public[[:space:]]+|package[[:space:]]+|internal[[:space:]]+|fileprivate[[:space:]]+|private[[:space:]]+)?(@[A-Za-z_]+[[:space:]]+)*import[[:space:]]+(struct[[:space:]]+|class[[:space:]]+|enum[[:space:]]+|func[[:space:]]+|var[[:space:]]+|let[[:space:]]+|typealias[[:space:]]+|protocol[[:space:]]+)?(CJanet|ScriptRuntime)([[:space:].]|$)'

# Runs a grep for which no match is a result, and fails when the grep itself did. A scan that could
# not run has shown nothing, so call this only where set -e ends the check.
scan() {
  local found=0
  grep "$@" || found=$?

  if [ "$found" -gt 1 ]; then
    echo "error: a scan failed: grep exited $found" >&2
    return "$found"
  fi
}

allowed_dirs=(
  "Packages/UnitermKit/Sources/CJanet"
  "Packages/UnitermKit/Sources/ScriptRuntime"
  "Packages/UnitermKit/Sources/ScriptHelper"
  "Packages/UnitermKit/Tests/ScriptRuntimeTests"
  "Helpers/UnitermCLI"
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
    fail "$relative imports Janet. Only the script helper targets may."
  fi
done <<<"$importers"

manifest="$ROOT/Packages/UnitermKit/Package.swift"
read -r -d '' manifest_check <<'PY' || true
import re
import sys

text = open(sys.argv[1]).read()
allowed = set(sys.argv[2:])
forbidden = ("CJanet", "ScriptRuntime", "ScriptHelper")

for match in re.finditer(r"\.(target|testTarget|executableTarget)\(\s*name:\s*\"([A-Za-z0-9_]+)\"", text):
    name = match.group(2)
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
    dependencies = re.search(r"dependencies:\s*\[([^\]]*)\]", body)
    names = re.findall(r"\"([A-Za-z0-9_]+)\"", dependencies.group(1)) if dependencies else []
    if name in allowed:
        continue
    for dependency in names:
        if dependency in forbidden and not name.endswith("Tests"):
            print(f"lets {name} depend on {dependency}. Only the script helper targets may depend on Janet.")

# The script host is the app side, so it and the wire may never reach Janet, even through tests.
for target in ("ScriptHost", "ScriptWire"):
    match = re.search(r"\.target\(\s*name:\s*\"" + target + r"\"[^)]*\)", text)
    if match and re.search(r"CJanet|ScriptRuntime", match.group(0)):
        print(f"makes {target} depend on Janet.")
PY

if ! found="$(python3 -I -c "$manifest_check" "$manifest" $allowed_targets)"; then
  echo "error: the scan of Package.swift failed" >&2
  exit 1
fi

while IFS= read -r line; do
  [ -z "$line" ] || fail "Package.swift $line"
done <<<"$found"

# In the Xcode project, only the helper command may link ScriptRuntime. The app links ScriptHost.
project="$ROOT/uniterm.xcodeproj/project.pbxproj"

read -r -d '' project_check <<'PY' || true
import re
import sys

text = open(sys.argv[1]).read()
forbidden = {"CJanet", "ScriptRuntime", "ScriptHelper"}
products = {}
product_pattern = r"\t\t([0-9A-F]{24}) /\* ([A-Za-z]+) \*/ = \{\n\t\t\tisa = XCSwiftPackageProductDependency;"

for match in re.finditer(product_pattern, text):
    products[match.group(1)] = match.group(2)

target_pattern = r"\t\t[0-9A-F]{24} /\* [^*]+ \*/ = \{\n\t\t\tisa = PBXNativeTarget;.*?\n\t\t\};"
dependency_pattern = r"packageProductDependencies = \((.*?)\);"

for match in re.finditer(target_pattern, text, re.S):
    body = match.group(0)
    name = re.search(r"\n\t\t\tname = ([^;]+);", body).group(1).strip('"')
    section = re.search(dependency_pattern, body, re.S)
    ids = re.findall(r"([0-9A-F]{24})", section.group(1)) if section else []
    for identifier in ids:
        product = products.get(identifier)
        if product in forbidden and name != "UnitermCLI":
            print("the " + name + " target links " + product + ". Only the UnitermCLI target may.")
PY

if ! found="$(python3 -I -c "$project_check" "$project")"; then
  echo "error: the scan of the Xcode project failed" >&2
  exit 1
fi

while IFS= read -r problem; do
  [ -z "$problem" ] || fail "$problem"
done <<<"$found"

if [ "$status" = "0" ]; then
  echo "Janet is reachable only from the script helper targets."
fi

exit "$status"
