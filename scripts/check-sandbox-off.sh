#!/usr/bin/env bash
#
# Fails when the app could run inside the App Sandbox. A sandboxed app cannot give the shell its
# user's home folder, so the terminal would break.
#
# The check reads the Xcode project and any entitlements file. A built app can be checked as well:
#   scripts/check-sandbox-off.sh path/to/uniterm.app
#
# The helpers are the executables that must be sandboxed: the image decoder, the document
# decoder, and the list converter. Each entitlements file lives outside App/, so the check on the
# app stays as strict as before. The check also asserts that each helper holds the sandbox and no
# file or network entitlement, in the source file and in the copy inside a built app. A new
# sandboxed helper is added to HELPERS and nowhere else.
#
# The `uniterm` command is the one helper that is deliberately not sandboxed, and it is named in
# COMMANDS. `uniterm run` is the user's own process. It reads the script by path, connects to a
# socket by path, and may be granted `--allow fs-read`. A REPL helper starts from a terminal, which
# can pass only a directory, an environment, and a program, so it connects by path too. Janet's own
# sandbox, the memory cap, and process isolation bound it instead. The check still insists that the
# built command exists, is signed, and holds no sandbox entitlement, so it can never be mistaken for
# a sandboxed decoder.
#
# The child guard is the second helper that is deliberately not sandboxed, and it is named in
# UNSANDBOXED. It ends the app's children when the app dies, so it signals processes of the user's own
# that the app started. A probe signed with only `com.apple.security.app-sandbox` and run against a
# sibling process read that process's start time with `proc_pidinfo` and `sysctl KERN_PROC`. It
# found `proc_listallpids` empty, and `kill` with SIGCONT, SIGHUP, and SIGKILL failed each with
# EPERM, "Operation not permitted". So a sandboxed guard can neither list nor signal the children.
# It reads no file and opens
# no socket by path, and it takes its one socket from the app. It holds no entitlement at all, so it
# gets no exception, and the check insists on an empty entitlements file, the hardened runtime, and
# no get-task-allow, in the source and in a built app.
#
# The lookup helper is the third, also named in UNSANDBOXED. It looks up folders and files for the
# app, so that a call stuck on a network drive is stuck in a process the app can end. It must read
# any folder the user can, and the App Sandbox would give it only the folders that uniterm passed
# in open, which uniterm would then have to open itself. That open is a call that can get stuck. So
# it holds no entitlement at all. What bounds it: it takes requests only from uniterm, over its
# private socket, its messages ask for lookups only, and before it reads the first one it applies a
# sandbox profile of its own. That profile denies writing files and preferences, the network,
# starting programs, opening apps, Apple events, launchd jobs, signalling other processes, and
# asking any system service but three.
#
# What stays reachable: every file and preference file the user can read, the file events daemon,
# Launch Services' type database, Core Services' daemon, the traffic the kernel does for a network share, signals to the
# helper itself, and each operation the profile does not name, such as opening an IOKit driver,
# shared memory, and asking about other processes. Folder permissions under the profile are not
# proven, since that takes a Mac that asks for them.
#
# `make test-helper-sandbox` proves the profile against the built helper. The check here insists on
# the same things as for the child guard.
#
# The command holds exactly one entitlement, for unsigned executable memory, so that
# `--allow ffi-jit` code can run under the hardened runtime. Its entitlements file must hold that
# key and no other. The built copy must carry it, and no file, network, exception, or other `cs.`
# entitlement.
#
# The command's build settings must turn the hardened runtime on, and must
# ask codesign for it by flag too, since Xcode drops the hardened runtime from an ad hoc signature.
# They must also keep Xcode from adding get-task-allow to a debug build, since dyld honors its
# variables for a process that holds it. The built command must carry the runtime flag. With System
# Integrity Protection on, that flag is what makes dyld drop the DYLD_ variables before any of the
# command's own code runs. With SIP off, dyld keeps them, and the command drops them itself by
# re-exec when it starts. The flag still matters there, since a command without it would load them
# on every Mac and the app could not tell it from a clean one.
#
# The UI test fixtures are apps the UI tests build and launch, named in FIXTURES. They are not
# helpers. Nothing copies them into uniterm.app, so the shipped-helper rules do not reach them. The
# check insists that each one's build settings turn the App Sandbox off, that no build file in any
# phase copies it, and that a built app holds no copy of it. `--self-test` proves that part against
# scratch copies of the project file.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PROJECT="$ROOT/uniterm.xcodeproj/project.pbxproj"
status=0

HELPERS="ImageDecoder DocumentDecoder ListConverter"
COMMANDS="uniterm"
UNSANDBOXED="ChildGuard LookupHelper"
FIXTURES="UITestOtherApp"
COMMAND_ENTITLEMENTS="Helpers/UnitermCLI/UnitermCLI.entitlements"
COMMAND_ALLOWED="com.apple.security.cs.allow-unsigned-executable-memory"

fail() {
  echo "error: $*" >&2
  status=1
}

# Prints a line for each problem with a test fixture in a project file: a build configuration that
# does not turn the App Sandbox off, a missing configuration or product, and any build file that
# copies the fixture's product. A build file counts whatever its phase is called, by its file
# reference or by the product name it carries.
fixture_problems() {
  python3 -I - "$@" <<'PY'
import re
import sys

text = open(sys.argv[1]).read()
blocks = re.split(r"(?=\n\t\t[0-9A-F]{24} /\* [A-Za-z]+ \*/ = \{\n\t\t\tisa = XCBuildConfiguration;)", text)
build_files = re.findall(
    r"^\t\t[0-9A-F]{24} /\* (.*?) \*/ = \{isa = PBXBuildFile;([^\n]*)", text, re.MULTILINE)

for name in sys.argv[2:]:
    seen = 0

    for block in blocks:
        if "isa = XCBuildConfiguration;" not in block or f"PRODUCT_NAME = {name};" not in block:
            continue

        seen += 1

        if "ENABLE_APP_SANDBOX = NO;" not in block:
            print(f"a {name} build configuration does not turn the App Sandbox off.")

    if seen == 0:
        print(f"the project has no {name} build configuration.")

    product = f"{name}.app"
    references = re.findall(
        rf"^\t\t([0-9A-F]{{24}}) /\* {re.escape(product)} \*/ = \{{isa = PBXFileReference;",
        text, re.MULTILINE)

    if not references:
        print(f"the project has no product reference for {product}.")

    for comment, body in build_files:
        reference = re.search(r"fileRef = ([0-9A-F]{24})", body)
        named = re.match(rf"{re.escape(name)}(\.app)? in ", comment) or product in body

        if named or (reference and reference.group(1) in references):
            print(f"the build file '{comment}' copies the {name} test fixture into a product.")
PY
}

# Proves the fixture check against scratch copies of the project file.
self_test() {
  local scratch failures=0
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-sandbox-off.XXXXXX")"
  trap 'rm -rf "$scratch"' RETURN

  local copy="$scratch/project.pbxproj"
  local reference
  reference="$(grep -oE '^'$'\t\t''[0-9A-F]{24} /\* UITestOtherApp\.app \*/ = \{isa = PBXFileReference;' \
    "$PROJECT" | grep -oE '[0-9A-F]{24}')"

  expect() {
    local label="$1" want="$2" output
    output="$(fixture_problems "$copy" UITestOtherApp)"

    if [ "$want" = "accept" ] && [ -n "$output" ]; then
      echo "self-test: $label was rejected: $output" >&2
      failures=1
    elif [ "$want" = "reject" ] && [ -z "$output" ]; then
      echo "self-test: $label was accepted" >&2
      failures=1
    fi
  }

  with_build_file() {
    awk -v line="$1" '{ print } /^\/\* Begin PBXBuildFile section \*\/$/ { print line }' \
      "$PROJECT" >"$copy"
  }

  cp "$PROJECT" "$copy"
  expect "the project as it stands" accept

  with_build_file $'\t\t''7A00000000000000000000F1 /* UITestOtherApp.app in CopyFiles */ = {isa = PBXBuildFile; fileRef = '"$reference"' /* UITestOtherApp.app */; };'
  expect "a copy phase not named Embed" reject

  with_build_file $'\t\t''7A00000000000000000000F1 /* Other in Resources */ = {isa = PBXBuildFile; fileRef = '"$reference"'; };'
  expect "a build file that names only the fixture's reference" reject

  with_build_file $'\t\t''7A00000000000000000000F1 /* Other in Resources */ = {isa = PBXBuildFile; fileRef = 7A00000000000000000000F2 /* UITestOtherApp.app */; };'
  expect "a build file that names the fixture's product" reject

  cp "$PROJECT" "$copy"
  perl -0pi -e 's/(ENABLE_APP_SANDBOX = )NO;(\n(?:\t\t\t\t[^\n]*\n)*?\t\t\t\tPRODUCT_NAME = UITestOtherApp;)/${1}YES;$2/' \
    "$copy"
  expect "a fixture with the App Sandbox on" reject

  return "$failures"
}

if [ "${1:-}" = "--self-test" ]; then
  if self_test; then
    echo "The fixture check rejects and accepts the cases it should."
    exit 0
  fi
  exit 1
fi

settings="$(grep -E 'ENABLE_APP_SANDBOX' "$PROJECT" || true)"
[ -n "$settings" ] || fail "$PROJECT does not set ENABLE_APP_SANDBOX."
if printf '%s\n' "$settings" | grep -vq 'ENABLE_APP_SANDBOX = NO;'; then
  fail "ENABLE_APP_SANDBOX is not NO everywhere in $PROJECT."
fi

if grep -rq 'com.apple.security.app-sandbox' "$ROOT/App" 2>/dev/null; then
  fail "an entitlements file under App/ turns the App Sandbox on."
fi

# Only a helper's or the command's build configurations may name an entitlements file, and each
# may name only its own. None may name a file that turns the App Sandbox on unless it belongs to its
# helper.
while IFS= read -r problem; do
  fail "$problem"
done < <(
  python3 -I - "$PROJECT" "$COMMAND_ENTITLEMENTS" $HELPERS $UNSANDBOXED <<'PY'
import re
import sys

project = sys.argv[1]
owners = {name: f"Helpers/{name}/{name}.entitlements" for name in sys.argv[3:]}
owners["uniterm"] = sys.argv[2]
text = open(project).read()
blocks = re.split(r"(?=\n\t\t[0-9A-F]{24} /\* [A-Za-z]+ \*/ = \{\n\t\t\tisa = XCBuildConfiguration;)", text)

for block in blocks:
    if "isa = XCBuildConfiguration;" not in block:
        continue
    owner = next((name for name in owners if f"PRODUCT_NAME = {name};" in block), None)
    for value in re.findall(r"CODE_SIGN_ENTITLEMENTS = ([^;]+);", block):
        value = value.strip().strip('"')
        if owner is None:
            print(f"a build configuration outside the helpers names {value} as its entitlements.")
        elif value != owners[owner]:
            print(f"the {owner} helper names {value} as its entitlements.")
PY
)

# Entitlements that would give a helper a way to read files or reach the network.
helper_forbidden='com\.apple\.security\.(files|network|temporary-exception|inherit|device|personal-information|assets|print|automation|cs\.)'

for helper_name in $HELPERS; do
  entitlements="$ROOT/Helpers/$helper_name/$helper_name.entitlements"

  if [ ! -f "$entitlements" ]; then
    fail "$entitlements is missing."
  else
    grep -A1 'com.apple.security.app-sandbox' "$entitlements" | grep -q '<true/>' ||
      fail "the $helper_name entitlements do not set the App Sandbox to true."
    if grep -Eq "$helper_forbidden" "$entitlements"; then
      fail "the $helper_name entitlements grant file or network access."
    fi
  fi
done

if [ "$#" -ge 1 ]; then
  if codesign -d --entitlements - "$1" 2>/dev/null | grep -q 'com.apple.security.app-sandbox'; then
    fail "$1 carries the App Sandbox entitlement."
  fi

  for helper_name in $HELPERS; do
    helper="$1/Contents/Helpers/$helper_name"
    if [ ! -x "$helper" ]; then
      fail "$helper is missing from the built app."
    else
      signed="$(codesign -d --entitlements - "$helper" 2>/dev/null || true)"
      printf '%s\n' "$signed" | grep -A2 'com.apple.security.app-sandbox' | grep -q 'Bool\] true' ||
        fail "the built $helper_name does not carry the App Sandbox entitlement set to true."
      if printf '%s\n' "$signed" | grep -Eq "$helper_forbidden"; then
        fail "the built $helper_name carries a file or network entitlement."
      fi
    fi
  done
fi

while IFS= read -r problem; do
  fail "$problem"
done < <(
  python3 -I - "$PROJECT" "$COMMAND_ENTITLEMENTS" <<'PY'
import re
import sys

text = open(sys.argv[1]).read()
entitlements = sys.argv[2]
blocks = re.split(r"(?=\n\t\t[0-9A-F]{24} /\* [A-Za-z]+ \*/ = \{\n\t\t\tisa = XCBuildConfiguration;)", text)
seen = 0

for block in blocks:
    if "isa = XCBuildConfiguration;" not in block or "PRODUCT_NAME = uniterm;" not in block:
        continue

    seen += 1

    if "ENABLE_HARDENED_RUNTIME = YES;" not in block:
        print("a uniterm command build configuration does not enable the hardened runtime.")

    if 'OTHER_CODE_SIGN_FLAGS = "--options=runtime";' not in block:
        print("a uniterm command build configuration does not sign with --options=runtime.")

    if "CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO;" not in block:
        print("a uniterm command build configuration lets Xcode add get-task-allow.")

    if f"CODE_SIGN_ENTITLEMENTS = {entitlements};" not in block:
        print(f"a uniterm command build configuration does not sign with {entitlements}.")

    if "ENABLE_APP_SANDBOX = YES;" in block:
        print("a uniterm command build configuration enables the App Sandbox.")

if seen == 0:
    print("the project has no uniterm command build configuration.")
PY
)

while IFS= read -r problem; do
  fail "$problem"
done < <(
  python3 -I - "$ROOT/$COMMAND_ENTITLEMENTS" "$COMMAND_ALLOWED" <<'PY'
import plistlib
import sys

path, allowed = sys.argv[1], sys.argv[2]

try:
    with open(path, "rb") as source:
        entitlements = plistlib.load(source)
except (OSError, plistlib.InvalidFileException, ValueError) as error:
    print(f"{path} cannot be read as a property list: {error}")
    sys.exit(0)

if not isinstance(entitlements, dict):
    print(f"{path} is not a dictionary of entitlements.")
    sys.exit(0)

for key in sorted(set(entitlements) - {allowed}):
    print(f"the uniterm command entitlements hold {key}. They may hold only {allowed}.")

if entitlements.get(allowed) is not True:
    print(f"the uniterm command entitlements do not set {allowed} to true.")
PY
)

if [ "$#" -ge 1 ]; then
  for command_name in $COMMANDS; do
    command_path="$1/Contents/Helpers/$command_name"
    if [ ! -x "$command_path" ]; then
      fail "$command_path is missing from the built app."
    else
      if ! codesign --verify "$command_path" 2>/dev/null; then
        fail "the built $command_name is unsigned or its signature does not verify."
      fi

      # The output is read whole first. A grep -q that stops early would end codesign with SIGPIPE,
      # and pipefail would count that as a missing flag.
      details="$(codesign -dv "$command_path" 2>&1 || true)"
      if ! printf '%s\n' "$details" | grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\([^)]*runtime'; then
        fail "the built $command_name does not carry the hardened runtime."
      fi

      signed="$(codesign -d --entitlements - "$command_path" 2>/dev/null || true)"
      if printf '%s\n' "$signed" | grep -q 'com.apple.security.app-sandbox'; then
        fail "the built $command_name carries the App Sandbox entitlement. It must stay unsandboxed."
      fi

      printf '%s\n' "$signed" | grep -A2 -F "$COMMAND_ALLOWED" | grep -q 'Bool\] true' ||
        fail "the built $command_name does not carry $COMMAND_ALLOWED set to true."

      if printf '%s\n' "$signed" | grep -vF "$COMMAND_ALLOWED" | grep -Eq "$helper_forbidden"; then
        fail "the built $command_name carries an entitlement it must not hold."
      fi

      if printf '%s\n' "$signed" | grep -q 'com.apple.security.get-task-allow'; then
        fail "the built $command_name carries get-task-allow, which lets dyld variables inject code."
      fi
    fi
  done
fi

while IFS= read -r problem; do
  fail "$problem"
done < <(
  python3 -I - "$PROJECT" $UNSANDBOXED <<'PY'
import re
import sys

text = open(sys.argv[1]).read()
blocks = re.split(r"(?=\n\t\t[0-9A-F]{24} /\* [A-Za-z]+ \*/ = \{\n\t\t\tisa = XCBuildConfiguration;)", text)

for name in sys.argv[2:]:
    seen = 0

    for block in blocks:
        if "isa = XCBuildConfiguration;" not in block or f"PRODUCT_NAME = {name};" not in block:
            continue

        seen += 1

        if "ENABLE_HARDENED_RUNTIME = YES;" not in block:
            print(f"a {name} build configuration does not enable the hardened runtime.")

        if 'OTHER_CODE_SIGN_FLAGS = "--options=runtime";' not in block:
            print(f"a {name} build configuration does not sign with --options=runtime.")

        if "CODE_SIGN_INJECT_BASE_ENTITLEMENTS = NO;" not in block:
            print(f"a {name} build configuration lets Xcode add get-task-allow.")

        if "ENABLE_APP_SANDBOX = YES;" in block:
            print(f"a {name} build configuration enables the App Sandbox.")

    if seen == 0:
        print(f"the project has no {name} build configuration.")
PY
)

for plain_name in $UNSANDBOXED; do
  plain_entitlements="$ROOT/Helpers/$plain_name/$plain_name.entitlements"

  while IFS= read -r problem; do
    fail "$problem"
  done < <(
    python3 -I - "$plain_entitlements" <<'PY'
import plistlib
import sys

path = sys.argv[1]

try:
    with open(path, "rb") as source:
        entitlements = plistlib.load(source)
except (OSError, plistlib.InvalidFileException, ValueError) as error:
    print(f"{path} cannot be read as a property list: {error}")
    sys.exit(0)

if entitlements != {}:
    print(f"{path} holds entitlements. It may hold none.")
PY
  )
done

if [ "$#" -ge 1 ]; then
  for plain_name in $UNSANDBOXED; do
    plain_path="$1/Contents/Helpers/$plain_name"
    if [ ! -x "$plain_path" ]; then
      fail "$plain_path is missing from the built app."
    else
      if ! codesign --verify "$plain_path" 2>/dev/null; then
        fail "the built $plain_name is unsigned or its signature does not verify."
      fi

      details="$(codesign -dv "$plain_path" 2>&1 || true)"
      if ! printf '%s\n' "$details" | grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]*\([^)]*runtime'; then
        fail "the built $plain_name does not carry the hardened runtime."
      fi

      signed="$(codesign -d --entitlements - "$plain_path" 2>/dev/null || true)"
      if printf '%s\n' "$signed" | grep -q 'com.apple.'; then
        fail "the built $plain_name carries an entitlement. It may hold none."
      fi
    fi
  done
fi

while IFS= read -r problem; do
  fail "$problem"
done < <(fixture_problems "$PROJECT" $FIXTURES)

if [ "$#" -ge 1 ]; then
  for fixture_name in $FIXTURES; do
    if [ -n "$(find "$1" -name "$fixture_name*" -print -quit)" ]; then
      fail "the built app holds a copy of the $fixture_name test fixture."
    fi
  done
fi

if [ "$status" = "0" ]; then
  echo "The App Sandbox is off."
fi

exit "$status"
