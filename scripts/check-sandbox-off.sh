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
# phase copies it, and that a built app holds no copy of it.
#
# A scan that could not run has shown nothing, so each one that fails ends the check. `--self-test`
# proves that and the fixture rules against scratch copies of what the check reads, with a built app
# and a codesign that stand in for the real ones.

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

die() {
  echo "error: $*" >&2
  exit 1
}

# Runs a grep for which no match is a result, and fails when the grep itself did. Call this only
# where set -e ends the check.
scan() {
  local found=0

  # -a, since GNU grep prints nothing on stdout for a file it takes for binary.
  grep -a "$@" || found=$?

  if [ "$found" -gt 1 ]; then
    echo "error: a scan failed: grep exited $found" >&2
    return "$found"
  fi
}

# Runs a scan that prints a line for each problem, and reports each one. Arguments: what is scanned,
# and the scan's command.
report() {
  local what="$1" found problem
  shift

  found="$("$@")" || die "the scan of $what failed."

  while IFS= read -r problem; do
    [ -z "$problem" ] || fail "$problem"
  done <<<"$found"
}

# Prints the entitlements in a signature, and fails when codesign cannot read it.
entitlements_of() {
  codesign -d --entitlements - "$1" 2>/dev/null || {
    echo "error: reading the entitlements of $1 failed." >&2
    return 1
  }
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

# Prints a line for each build configuration that names an entitlements file it may not.
entitlement_name_problems() {
  python3 -I - "$@" <<'PY'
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
}

# Prints a line for each build setting of the uniterm command that is missing or wrong.
command_setting_problems() {
  python3 -I - "$@" <<'PY'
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
}

# Prints a line for each way the command's entitlements file differs from the one key it may hold.
command_entitlement_problems() {
  python3 -I - "$@" <<'PY'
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
}

# Prints a line for each build setting of an unsandboxed helper that is missing or wrong.
unsandboxed_setting_problems() {
  python3 -I - "$@" <<'PY'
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
}

# Prints a line when an unsandboxed helper's entitlements file holds anything.
plain_entitlement_problems() {
  python3 -I - "$@" <<'PY'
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
}

# Proves the fixture check against scratch copies of the project file.
fixture_self_test() {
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

# Proves the whole check against a scratch copy of what it reads: a violation fails it, and so does
# each call of a scan tool that fails.
scan_self_test() {
  # Sourced before the RETURN trap is set, since the end of a sourced file fires that trap too.
  # shellcheck source=scripts/self-test-lib.sh
  . "$(dirname "${BASH_SOURCE[0]}")/self-test-lib.sh"

  local scratch failures=0
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-sandbox-off.XXXXXX")"
  trap 'rm -rf "$scratch"' RETURN

  local tree="$scratch/tree" app="$scratch/tree/built/uniterm.app" name

  seed() {
    rm -rf "$tree"
    mkdir -p "$tree/scripts" "$tree/App" "$tree/uniterm.xcodeproj" "$app/Contents/Helpers"
    cp "${BASH_SOURCE[0]}" "$tree/scripts/check-sandbox-off.sh"
    cp "$PROJECT" "$tree/uniterm.xcodeproj/project.pbxproj"
    echo 'let x = 1' >"$tree/App/Main.swift"

    for name in $HELPERS $UNSANDBOXED; do
      mkdir -p "$tree/Helpers/$name"
      cp "$ROOT/Helpers/$name/$name.entitlements" "$tree/Helpers/$name/"
    done

    mkdir -p "$tree/$(dirname "$COMMAND_ENTITLEMENTS")"
    cp "$ROOT/$COMMAND_ENTITLEMENTS" "$tree/$COMMAND_ENTITLEMENTS"

    for name in $HELPERS $COMMANDS $UNSANDBOXED; do
      printf '#!/bin/sh\n' >"$app/Contents/Helpers/$name"
      chmod +x "$app/Contents/Helpers/$name"
    done
  }

  # A codesign that answers for the built app above as it would for a good one.
  mkdir -p "$scratch/signed"
  cat >"$scratch/signed/codesign" <<'SH'
#!/bin/sh
case "$*" in
*--verify*) exit 0 ;;
-dv*)
  echo 'CodeDirectory v=20500 size=1 flags=0x10002(adhoc,runtime) hashes=1' >&2
  exit 0
  ;;
esac
for target; do :; done
key=
case "$target" in
*/ImageDecoder | */DocumentDecoder | */ListConverter) key=com.apple.security.app-sandbox ;;
*/uniterm) key=com.apple.security.cs.allow-unsigned-executable-memory ;;
esac
[ -z "$key" ] || printf '[Key] %s\n[Value]\n\t[Bool] true\n' "$key"
case "$target" in
*/"${EXTRA_TARGET:-none}") printf '[Key] %s \377\n' "$EXTRA_KEY" ;;
esac
SH
  chmod +x "$scratch/signed/codesign"

  # Arguments: a name, accept or reject, the text a rejection reports, and the check's own arguments.
  # A folder in $tools stands in for some of the tools.
  local tools=""
  expect() {
    local label="$1" want="$2" where="$3" got=0 output
    shift 3

    output="$(PATH="${tools:+$tools:}$scratch/signed:$PATH" "$BASH" "$tree/scripts/check-sandbox-off.sh" \
      "$@" 2>&1)" || got=$?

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
  expect "the plain tree" accept ""
  expect "the plain tree with a built app" accept "" "$app"

  PATH="$scratch/signed:$PATH" expect_each_scan_checked "$scratch" "grep python3 find codesign" \
    "$BASH" "$tree/scripts/check-sandbox-off.sh" "$app" || failures=1

  mkdir -p "$scratch/broken-python3"
  printf '#!/bin/sh\nexit 1\n' >"$scratch/broken-python3/python3"
  chmod +x "$scratch/broken-python3/python3"
  tools="$scratch/broken-python3"
  expect "Python scans that fail" reject "failed"
  tools=""

  rm -rf "$tree/App"
  expect "a missing App folder" reject "failed"

  seed
  sed 's/ENABLE_APP_SANDBOX = NO;/ENABLE_APP_SANDBOX = YES;/' "$PROJECT" >"$tree/uniterm.xcodeproj/project.pbxproj"
  expect "a project with the App Sandbox on" reject "ENABLE_APP_SANDBOX is not NO everywhere"

  seed
  echo 'com.apple.security.app-sandbox' >"$tree/App/App.entitlements"
  expect "an app entitlements file with the App Sandbox" reject "under App/"

  seed
  echo '<key>com.apple.security.network.client</key>' >>"$tree/Helpers/ImageDecoder/ImageDecoder.entitlements"
  expect "a helper with network access" reject "grant file or network access"

  # A NUL byte or one that is not UTF-8 makes GNU grep take a file for binary.
  gnu_like_grep "$scratch/gnu"
  tools="$scratch/gnu"

  local byte
  for byte in '\0000' '\0377'; do
    seed
    printf '<key>com.apple.security.network.client</key><!-- %b -->\n' "$byte" \
      >>"$tree/Helpers/ImageDecoder/ImageDecoder.entitlements"
    expect "network access on a line with the byte $byte" reject "grant file or network access"

    seed
    printf '\t\t\t\tENABLE_APP_SANDBOX = YES; /* %b */\n' "$byte" >>"$tree/uniterm.xcodeproj/project.pbxproj"
    expect "the App Sandbox on, on a line with the byte $byte" reject "ENABLE_APP_SANDBOX is not NO everywhere"
  done

  # A command substitution drops a NUL, so only the other byte can reach a scan of a signature.
  seed
  EXTRA_TARGET=uniterm.app EXTRA_KEY=com.apple.security.app-sandbox \
    expect "a sandboxed app, with a byte that is not UTF-8" reject "carries the App Sandbox entitlement" "$app"
  EXTRA_TARGET=ChildGuard EXTRA_KEY=com.apple.security.network.client \
    expect "an entitled guard, with a byte that is not UTF-8" reject "carries an entitlement" "$app"
  tools=""

  return "$failures"
}

if [ "${1:-}" = "--self-test" ]; then
  if fixture_self_test && scan_self_test; then
    echo "The sandbox check rejects and accepts the cases it should."
    exit 0
  fi
  exit 1
fi

settings="$(scan -E 'ENABLE_APP_SANDBOX' "$PROJECT")"
[ -n "$settings" ] || fail "$PROJECT does not set ENABLE_APP_SANDBOX."

others="$(scan -v 'ENABLE_APP_SANDBOX = NO;' <<<"$settings")"
[ -z "$others" ] || fail "ENABLE_APP_SANDBOX is not NO everywhere in $PROJECT."

[ -d "$ROOT/App" ] || die "the scan of App/ failed: $ROOT/App is not a folder."

sandboxed="$(scan -rl 'com.apple.security.app-sandbox' "$ROOT/App")"
[ -z "$sandboxed" ] || fail "an entitlements file under App/ turns the App Sandbox on."

# Only a helper's or the command's build configurations may name an entitlements file, and each
# may name only its own. None may name a file that turns the App Sandbox on unless it belongs to its
# helper.
report "the entitlements each configuration names" \
  entitlement_name_problems "$PROJECT" "$COMMAND_ENTITLEMENTS" $HELPERS $UNSANDBOXED

# Entitlements that would give a helper a way to read files or reach the network.
helper_forbidden='com\.apple\.security\.(files|network|temporary-exception|inherit|device|personal-information|assets|print|automation|cs\.)'

for helper_name in $HELPERS; do
  entitlements="$ROOT/Helpers/$helper_name/$helper_name.entitlements"

  if [ ! -f "$entitlements" ]; then
    fail "$entitlements is missing."
  else
    sandbox="$(scan -A1 'com.apple.security.app-sandbox' "$entitlements")"
    enabled="$(scan '<true/>' <<<"$sandbox")"
    [ -n "$enabled" ] ||
      fail "the $helper_name entitlements do not set the App Sandbox to true."

    granted="$(scan -E "$helper_forbidden" "$entitlements")"
    [ -z "$granted" ] || fail "the $helper_name entitlements grant file or network access."
  fi
done

if [ "$#" -ge 1 ]; then
  signed="$(entitlements_of "$1")"
  sandbox="$(scan 'com.apple.security.app-sandbox' <<<"$signed")"
  [ -z "$sandbox" ] || fail "$1 carries the App Sandbox entitlement."

  for helper_name in $HELPERS; do
    helper="$1/Contents/Helpers/$helper_name"
    if [ ! -x "$helper" ]; then
      fail "$helper is missing from the built app."
    else
      signed="$(entitlements_of "$helper")"
      sandbox="$(scan -A2 'com.apple.security.app-sandbox' <<<"$signed")"
      enabled="$(scan 'Bool\] true' <<<"$sandbox")"
      [ -n "$enabled" ] ||
        fail "the built $helper_name does not carry the App Sandbox entitlement set to true."
      granted="$(scan -E "$helper_forbidden" <<<"$signed")"
      [ -z "$granted" ] || fail "the built $helper_name carries a file or network entitlement."
    fi
  done
fi

report "the command's build settings" command_setting_problems "$PROJECT" "$COMMAND_ENTITLEMENTS"

report "the command's entitlements" \
  command_entitlement_problems "$ROOT/$COMMAND_ENTITLEMENTS" "$COMMAND_ALLOWED"

if [ "$#" -ge 1 ]; then
  for command_name in $COMMANDS; do
    command_path="$1/Contents/Helpers/$command_name"
    if [ ! -x "$command_path" ]; then
      fail "$command_path is missing from the built app."
    else
      if ! codesign --verify "$command_path" 2>/dev/null; then
        fail "codesign --verify failed: the built $command_name is unsigned or its signature does not verify."
      fi

      # The output is read whole first. A grep -q that stops early would end codesign with SIGPIPE,
      # and pipefail would count that as a missing flag.
      details="$(codesign -dv "$command_path" 2>&1)" || die "reading the signature of $command_path failed."
      runtime="$(scan -E '^CodeDirectory .*flags=0x[0-9a-f]*\([^)]*runtime' <<<"$details")"
      if [ -z "$runtime" ]; then
        fail "the built $command_name does not carry the hardened runtime."
      fi

      signed="$(entitlements_of "$command_path")"

      sandbox="$(scan 'com.apple.security.app-sandbox' <<<"$signed")"
      [ -z "$sandbox" ] ||
        fail "the built $command_name carries the App Sandbox entitlement. It must stay unsandboxed."

      allowed="$(scan -A2 -F "$COMMAND_ALLOWED" <<<"$signed")"
      enabled="$(scan 'Bool\] true' <<<"$allowed")"
      [ -n "$enabled" ] ||
        fail "the built $command_name does not carry $COMMAND_ALLOWED set to true."

      others="$(scan -vF "$COMMAND_ALLOWED" <<<"$signed")"
      granted="$(scan -E "$helper_forbidden" <<<"$others")"
      [ -z "$granted" ] || fail "the built $command_name carries an entitlement it must not hold."

      injectable="$(scan 'com.apple.security.get-task-allow' <<<"$signed")"
      [ -z "$injectable" ] ||
        fail "the built $command_name carries get-task-allow, which lets dyld variables inject code."
    fi
  done
fi

report "the unsandboxed helpers' build settings" unsandboxed_setting_problems "$PROJECT" $UNSANDBOXED

for plain_name in $UNSANDBOXED; do
  plain_entitlements="$ROOT/Helpers/$plain_name/$plain_name.entitlements"

  report "the $plain_name entitlements" plain_entitlement_problems "$plain_entitlements"
done

if [ "$#" -ge 1 ]; then
  for plain_name in $UNSANDBOXED; do
    plain_path="$1/Contents/Helpers/$plain_name"
    if [ ! -x "$plain_path" ]; then
      fail "$plain_path is missing from the built app."
    else
      if ! codesign --verify "$plain_path" 2>/dev/null; then
        fail "codesign --verify failed: the built $plain_name is unsigned or its signature does not verify."
      fi

      details="$(codesign -dv "$plain_path" 2>&1)" || die "reading the signature of $plain_path failed."
      runtime="$(scan -E '^CodeDirectory .*flags=0x[0-9a-f]*\([^)]*runtime' <<<"$details")"
      if [ -z "$runtime" ]; then
        fail "the built $plain_name does not carry the hardened runtime."
      fi

      signed="$(entitlements_of "$plain_path")"
      granted="$(scan 'com.apple.' <<<"$signed")"
      [ -z "$granted" ] || fail "the built $plain_name carries an entitlement. It may hold none."
    fi
  done
fi

report "the test fixtures" fixture_problems "$PROJECT" $FIXTURES

if [ "$#" -ge 1 ]; then
  for fixture_name in $FIXTURES; do
    copies="$(find "$1" -name "$fixture_name*" -print -quit)" || die "the scan of $1 failed."
    [ -z "$copies" ] || fail "the built app holds a copy of the $fixture_name test fixture."
  done
fi

if [ "$status" = "0" ]; then
  echo "The App Sandbox is off."
fi

exit "$status"
