#!/usr/bin/env bash
#
# Fails when code outside the private WebKit module reaches private WebKit API.
#
# Every private WebKit call lives in Packages/UnitermKit/Sources/BrowserInspector. That module checks
# each selector's type encoding first, and it gates each call on the compatibility record. Another
# module that names a private selector skips both. This check reads Swift, Objective-C, and C
# sources with the comments blanked and flags these shapes in any other module:
#
#   - NSSelectorFromString or Selector(...) with an argument that is not a plain string literal, or
#     with a literal that starts with an underscore
#   - #selector or @selector naming an underscore member, and @objc(...) naming an underscore
#     selector
#   - a func or var whose name starts with an underscore, which an @objc protocol could use to
#     declare a private selector
#   - value(forKey:), value(forKeyPath:), and setValue(_:forKey:) with a key that is not a plain
#     literal, or with a literal that starts with an underscore
#   - responds(to:) naming an underscore literal
#   - NSClassFromString with a name that is not a plain literal, or a literal that starts with
#     an underscore, and any class name that starts with _WK, in a string or not
#   - a runtime call that reads, names, or replaces a method, class, or instance variable:
#     class_*, method_*, ivar_*, sel_*, imp_*, objc_msgSend, objc_getClass, and the like
#   - the exact name of any underscore selector in the module's selector table, as a string
#
# A literal such as "undo:" is a public selector name, so it passes. The selector table is read from
# the module's own sources, so a selector added there is covered at once.
#
# The module's own tests and its smoke tests may name private selectors. Two older test helpers read
# the content process id and are exempt by path. So is the input method trace, a test helper that
# swaps two methods to count typed keys. The pinned Janet amalgamation is exempt too. It is
# a vendored C file that scripts/vendor-janet.sh verifies against janet.pin, it never touches
# Objective-C, and its character literals confuse a comment scanner. The code uniterm wrote beside it
# is scanned. Each exemption names its reason below.
#
# Usage: scripts/check-private-webkit.sh [root]
#        scripts/check-private-webkit.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

MODULE="Packages/UnitermKit/Sources/BrowserInspector"
SCAN_DIRS=(App Helpers UITests UITestFixtures Packages/UnitermKit/Sources Packages/UnitermKit/Tests)

allowed_prefixes=(
  "$MODULE/"
  "Packages/UnitermKit/Tests/BrowserInspectorTests/"
  "Packages/UnitermKit/Tests/BrowserInspectorSmokeTests/"
)

# The pinned Janet amalgamation. See the header.
vendored_files=(
  "Packages/UnitermKit/Sources/CJanet/janet.c"
  "Packages/UnitermKit/Sources/CJanet/janet.h"
  "Packages/UnitermKit/Sources/CJanet/janetconf.h"
  "Packages/UnitermKit/Sources/CJanet/Unbuilt/shell.c"
)

# These two tests read the content process id of a web view they build. They kill or sample that
# process, and the module's public read would need a dependency on the module in their targets.
#
# The input method trace swaps two methods for one test's length, to count each typed key on its
# way to the page. It checks both type encodings itself and names no private WebKit selector. The
# swap is test-only, so it has no place in the module.
exempt_files=(
  "Packages/UnitermKit/Tests/TextViewerAppletTests/MarkdownRig.swift"
  "Packages/UnitermKit/Tests/BrowserAppletTests/BrowserRecoveryTests.swift"
  "Packages/UnitermKit/Tests/BrowserAppletTests/InputMethodTrace.swift"
)

# Prints the underscore selector names in the module's selector table, one for each line.
table_names() {
  local root="$1"

  # perl -n only warns about a file it cannot open, so a warning ends it.
  find "$root/$MODULE" -type f -name '*.swift' -print0 \
    | xargs -0 perl -ne 'BEGIN { $SIG{__WARN__} = sub { die @_ } }
        print "$1\n" while /\bname:\s*"(_[A-Za-z0-9_:]+)"/g' \
    | sort -u
}

# Prints "path:line:what" for each private WebKit reach in one Swift file. One pass blanks comments
# and keeps strings, so a slash pair inside a string starts no comment and a name inside a string
# is still seen. Newlines survive, so the line numbers hold.
find_reaches() {
  local file="$1" relative="$2"
  shift 2

  perl -0777 -e '
    my ($file, $relative, @names) = @ARGV;
    open(my $in, "<", $file) or die "cannot read $file\n";
    local $/;
    my $text = <$in>;
    $text =~ s{("""(?:.|\n)*?""")|("(?:\\.|[^"\\\n])*")|(//[^\n]*)|(/\*.*?\*/)}{
      (defined $3 || defined $4) ? do { (my $m = $&) =~ s/[^\n]/ /g; $m } : $&
    }gse;

    my $literal = qr/"(?:[^"\\\n]|\\.)*"/;
    my $public = qr/"(?!_)(?:[^"\\\n]|\\.)*"/;
    my @patterns = (
      ["NSSelectorFromString with a name that is not a plain literal",
        qr/\bNSSelectorFromString\s*\(\s*+(?!\(*\s*+$literal\s*\))/],
      ["NSSelectorFromString naming a private selector", qr/\bNSSelectorFromString\s*\(\s*+\(*\s*+"_/],
      ["Selector(...) with a name that is not a plain public literal",
        qr/\bSelector\s*\(\s*+(?!\(*\s*+$public\s*\))/],
      ["#selector naming an underscore member", qr/#selector\s*\([^)]*\b_[A-Za-z]/],
      ["@selector or @objc naming an underscore selector", qr/@(?:selector|objc)\s*\(\s*_/],
      ["a func or var named with a leading underscore", qr/\b(?:func|var)\s+_[A-Za-z]/],
      ["KVC read with a key that is not a plain public literal",
        qr/\b(?:value|mutableArrayValue|mutableSetValue|mutableOrderedSetValue)\s*\(\s*forKey(?:Path)?\s*:\s*+(?!$public\s*\))/],
      ["KVC write with a key that is not a plain public literal",
        qr/\bsetValue\s*\((?:[^;{}])*?\bforKey(?:Path)?\s*:\s*+(?!$public\s*\))/],
      ["responds(to:) naming a private selector", qr/\bresponds\s*\(\s*to\s*:[^)]*"_/],
      ["NSClassFromString with a name that is not a plain public literal",
        qr/\bNSClassFromString\s*\(\s*+(?!$public\s*\))/],
      ["a _WK class", qr/\b_WK[A-Za-z0-9_]*/],
      ["a runtime method, class, or variable call",
        qr/\b(?:class_[A-Za-z]+|method_[A-Za-z]+|ivar_[A-Za-z]+|sel_[A-Za-z]+|imp_[A-Za-z]+|objc_(?:msgSend[A-Za-z_]*|getClass|lookUpClass|getRequiredClass|getMetaClass|copyClassList|allocateClassPair|registerClassPair)|object_(?:getIvar|setIvar|getInstanceVariable|setInstanceVariable))\s*\(/],
    );
    foreach my $name (@names) {
      push @patterns, ["the private selector $name", qr/"\Q$name\E"/];
    }

    my %seen;
    foreach my $pattern (@patterns) {
      my ($what, $regex) = @$pattern;
      while ($text =~ /$regex/g) {
        my $line = 1 + (() = substr($text, 0, $-[0]) =~ /\n/g);
        next if $seen{"$line:$what"}++;
        print "$relative:$line:$what\n";
      }
    }
  ' "$file" "$relative" "$@"
}

check_root() {
  local root="$1"
  local status=0 names=() name dir file files table relative prefix allowed exempt hit hits

  if [ ! -d "$root/$MODULE" ]; then
    echo "error: $MODULE: the module does not exist, so no private selector table was read." >&2

    return 1
  fi

  if ! table="$(table_names "$root")"; then
    echo "error: the scan of the private selector table failed." >&2

    return 1
  fi

  while IFS= read -r name; do
    [ -n "$name" ] && names+=("$name")
  done <<<"$table"

  if [ "${#names[@]}" = "0" ]; then
    echo "error: $MODULE: it holds no underscore selector in a name: \"_...\" table, so the check has nothing to compare. Update scripts/check-private-webkit.sh if the table moved." >&2

    return 1
  fi

  for dir in "${SCAN_DIRS[@]}"; do
    # find fails on a folder that is not there.
    if ! files="$(find "$root/$dir" -type f \( -name '*.swift' -o -name '*.m' -o -name '*.mm' -o -name '*.h' -o -name '*.c' -o -name '*.cc' -o -name '*.cpp' \) | sort)"; then
      echo "error: the scan of $dir failed." >&2

      return 1
    fi

    while IFS= read -r file; do
      [ -n "$file" ] || continue
      relative="${file#"$root"/}"
      allowed=0

      for prefix in "${allowed_prefixes[@]}"; do
        case "$relative" in
        "$prefix"*) allowed=1 ;;
        esac
      done

      for exempt in "${vendored_files[@]}" "${exempt_files[@]}"; do
        [ "$relative" = "$exempt" ] && allowed=1
      done

      [ "$allowed" = "1" ] && continue

      # bash 3.2 keeps a descriptor open for each process substitution inside this loop, so the
      # reaches come through a command substitution instead.
      if ! hits="$(find_reaches "$file" "$relative" "${names[@]}")"; then
        echo "error: the scan of $relative failed." >&2
        status=1
        continue
      fi

      while IFS= read -r hit; do
        [ -n "$hit" ] || continue
        echo "error: $hit. Only $MODULE may reach private WebKit API." >&2
        status=1
      done <<<"$hits"
    done <<<"$files"
  done

  return "$status"
}

# Each case writes a scratch tree, runs the check on it, and compares the outcome.
scratch=""

self_test() {
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-private-webkit.XXXXXX")"
  trap 'rm -rf "$scratch"' EXIT

  local failures=0 case_dir="$scratch/case" dir
  # shellcheck source=scripts/self-test-lib.sh
  . "$(dirname "${BASH_SOURCE[0]}")/self-test-lib.sh"

  reset() {
    rm -rf "$case_dir"
    mkdir -p "$case_dir/$MODULE" "$case_dir/Packages/UnitermKit/Sources/Other"
    for dir in "${SCAN_DIRS[@]}"; do
      mkdir -p "$case_dir/$dir"
    done
    printf 'static let a = PrivateSelector(owner: "WKWebView", name: "_webProcessIdentifier", encoding: "i16@0:8")\n' \
      >"$case_dir/$MODULE/Table.swift"
  }

  # Arguments: a name, and the text the rejection reports.
  expect_failure() {
    local name="$1" text="$2" got=0 output
    output="$(check_root "$case_dir" 2>&1)" || got=$?

    if [ "$got" = "0" ] || [[ "$output" != *"$text"* ]]; then
      echo "self-test: $name was not reported: $output" >&2
      failures=1
    fi
  }

  # expect NAME accept|reject [FILE:LINE]. A reject must also report that file and line.
  expect() {
    local name="$1" want="$2" where="${3:-}" got=0 output
    output="$(check_root "$case_dir" 2>&1)" || got=$?

    if [ "$want" = "reject" ] && [ "$got" = "0" ]; then
      echo "self-test: $name was accepted" >&2
      failures=1
    elif [ "$want" = "reject" ] && [[ "$output" != *"error: $where:"* ]]; then
      echo "self-test: $name was rejected without $where: $output" >&2
      failures=1
    elif [ "$want" = "accept" ] && [ "$got" != "0" ]; then
      echo "self-test: $name was rejected: $output" >&2
      failures=1
    fi
  }

  other="$MODULE/../Other"
  other="Packages/UnitermKit/Sources/Other/A.swift"

  reset
  printf 'func f() {\n  let name = "_webProcessIdentifier"\n  view.responds(to: NSSelectorFromString(name))\n}\n' \
    >"$case_dir/$other"
  expect "a private selector read through a variable" reject "$other:3"

  reset
  printf 'let n = "_webProcessIdentifier"\n' >"$case_dir/$other"
  expect "a table name as a string" reject "$other:1"

  reset
  printf 'func f() {\n  _ = NSSelectorFromString("_setSomething:")\n}\n' >"$case_dir/$other"
  expect "a private selector literal" reject "$other:2"

  reset
  printf 'func f() {\n  _ = NSSelectorFromString("undo:")\n  _ = NSSelectorFromString("performFindPanelAction:")\n}\n' \
    >"$case_dir/$other"
  expect "a public selector literal" accept

  reset
  printf 'func f() {\n  _ = NSSelectorFromString(\n    name)\n}\n' >"$case_dir/$other"
  expect "a selector call split across lines" reject "$other:2"

  reset
  printf 'let a = view.value(forKey: "_thing")\n' >"$case_dir/$other"
  expect "KVC with an underscore key" reject "$other:1"

  reset
  printf 'let a = view.value(forKey: key)\n' >"$case_dir/$other"
  expect "KVC with a variable key" reject "$other:1"

  reset
  printf 'let a = view.value(forKey: "title")\n' >"$case_dir/$other"
  expect "KVC with a plain key" accept

  reset
  printf 'let a = NSClassFromString("_WKInspector")\nlet b = _WKThing.self\n' >"$case_dir/$other"
  expect "a private class name" reject "$other:1"

  reset
  printf 'let m = class_getInstanceMethod(c, s)\nlet e = method_getTypeEncoding(m)\n' >"$case_dir/$other"
  expect "a runtime method read" reject "$other:1"

  reset
  printf '// view.value(forKey: "_webProcessIdentifier") and _WKInspector\n/* NSSelectorFromString(name) */\nlet x = 1\n' \
    >"$case_dir/$other"
  expect "private names in comments" accept

  reset
  printf 'let rels = "_rels"\nlet u = "http://x"; let p = NSSelectorFromString(s)\n' >"$case_dir/$other"
  expect "a call after a slash pair in a string" reject "$other:2"

  reset
  printf 'let rels = "_rels/.rels"\nlet s = "/*"\nlet t = "*/"\n' >"$case_dir/$other"
  expect "an unrelated underscore string" accept

  reset
  printf 'func f() {\n  view.perform(Selector(("_foo")))\n}\n' >"$case_dir/$other"
  expect "Selector with a nested underscore literal" reject "$other:2"

  reset
  printf 'let s = Selector("_foo")\n' >"$case_dir/$other"
  expect "Selector with an underscore literal" reject "$other:1"

  reset
  printf 'let s = Selector(name)\n' >"$case_dir/$other"
  expect "Selector with a variable" reject "$other:1"

  reset
  printf 'let s = Selector("undo:")\nlet t = #selector(MainWindow.undoEdit(_:))\n' >"$case_dir/$other"
  expect "public selectors" accept

  reset
  printf 'let s = #selector(WKWebView._foo)\n' >"$case_dir/$other"
  expect "a selector expression on an underscore member" reject "$other:1"

  reset
  printf '@objc protocol P {\n  func _setFoo(_ x: Int)\n}\n' >"$case_dir/$other"
  expect "an objc protocol declaring an underscore method" reject "$other:2"

  reset
  printf 'view.setValue(1, forKey: "_foo")\n' >"$case_dir/$other"
  expect "KVC write with an underscore key" reject "$other:1"

  reset
  printf 'view.setValue(make(1), forKey: key)\n' >"$case_dir/$other"
  expect "KVC write with a variable key" reject "$other:1"

  reset
  printf 'view.setValue(1, forKey: "title")\n' >"$case_dir/$other"
  expect "KVC write with a public key" accept

  reset
  printf 'let a = view.value(forKeyPath: "_foo")\n' >"$case_dir/$other"
  expect "KVC path read with an underscore key" reject "$other:1"

  reset
  printf 'defaults.addObserver(self, forKeyPath: path, options: [], context: nil)\n' >"$case_dir/$other"
  expect "a KVO observer" accept

  reset
  printf 'let n = NSClassFromString(name)\n' >"$case_dir/$other"
  expect "a class looked up by a variable" reject "$other:1"

  for call in class_copyMethodList method_getImplementation method_setImplementation \
    method_exchangeImplementations class_replaceMethod ivar_getName sel_registerName; do
    reset
    printf 'let x = %s(a, b)\n' "$call" >"$case_dir/$other"
    expect "$call" reject "$other:1"
  done

  reset
  printf '@objc(undo:) func undoEdit() {}\n@objc(_foo:) func g() {}\n' >"$case_dir/$other"
  expect "an objc name that starts with an underscore" reject "$other:2"

  reset
  printf 'void f(id v) {\n  [v performSelector:@selector(_foo)];\n}\n' >"$case_dir/Packages/UnitermKit/Sources/Other/B.m"
  expect "a private selector in Objective-C" reject "Packages/UnitermKit/Sources/Other/B.m:2"

  reset
  printf 'void f(void) {\n  Method m = class_getInstanceMethod(c, s);\n}\n' >"$case_dir/Packages/UnitermKit/Sources/Other/C.c"
  expect "a runtime call in C" reject "Packages/UnitermKit/Sources/Other/C.c:2"

  reset
  printf '// _WKInspector in a C comment\nint x = 1;\n' >"$case_dir/Packages/UnitermKit/Sources/Other/C.h"
  expect "a private name in a C comment" accept

  reset
  mkdir -p "$case_dir/Packages/UnitermKit/Sources/CJanet"
  printf 'int x = method_getName(a);\n' >"$case_dir/Packages/UnitermKit/Sources/CJanet/janet.c"
  expect "the vendored Janet amalgamation" accept

  reset
  mkdir -p "$case_dir/Packages/UnitermKit/Sources/CJanet"
  printf 'int x = method_getName(a);\n' >"$case_dir/Packages/UnitermKit/Sources/CJanet/uniterm_janet.c"
  expect "uniterm's own C beside the vendored Janet" reject "Packages/UnitermKit/Sources/CJanet/uniterm_janet.c:1"

  reset
  printf 'func f() {\n  let name = "_webProcessIdentifier"\n  _ = NSSelectorFromString(name)\n}\n' \
    >"$case_dir/$MODULE/Call.swift"
  expect "the module's own call" accept

  reset
  mkdir -p "$case_dir/Packages/UnitermKit/Tests/BrowserInspectorTests"
  printf 'let n = "_webProcessIdentifier"\n' \
    >"$case_dir/Packages/UnitermKit/Tests/BrowserInspectorTests/T.swift"
  expect "the module's own tests" accept

  reset
  mkdir -p "$case_dir/Packages/UnitermKit/Tests/BrowserInspectorSmokeTests"
  printf 'let n = "_webProcessIdentifier"\n' \
    >"$case_dir/Packages/UnitermKit/Tests/BrowserInspectorSmokeTests/T.swift"
  expect "the module's smoke tests" accept

  reset
  mkdir -p "$case_dir/Packages/UnitermKit/Tests/TextViewerAppletTests"
  printf 'let n = "_webProcessIdentifier"\n' \
    >"$case_dir/Packages/UnitermKit/Tests/TextViewerAppletTests/MarkdownRig.swift"
  expect "an exempt test helper" accept

  reset
  mkdir -p "$case_dir/Packages/UnitermKit/Tests/TextViewerAppletTests"
  printf 'let n = "_webProcessIdentifier"\n' \
    >"$case_dir/Packages/UnitermKit/Tests/TextViewerAppletTests/Other.swift"
  expect "a test that is not exempt" reject "Packages/UnitermKit/Tests/TextViewerAppletTests/Other.swift:1"

  reset
  printf 'let n = "_webProcessIdentifier"\n' >"$case_dir/App/Hook.swift"
  expect "the app" reject "App/Hook.swift:1"

  reset
  printf 'static let a = PrivateSelector(owner: "NSObject", name: "plain", encoding: "v")\n' \
    >"$case_dir/$MODULE/Table.swift"
  expect "a module with no underscore selector in its table" reject "$MODULE"

  # CI's runners have only macOS's bash 3.2. A scan that leaks a descriptor for each file runs it
  # out of room partway through a tree the size of uniterm's, and bash dies of a bus error. So a
  # large tree is scanned under that bash, whichever bash runs the self-test.
  if [ -x /bin/bash ]; then
    reset

    for i in $(seq 1 600); do
      printf 'let x = 1\n' >"$case_dir/App/F$i.swift"
    done

    if ! output="$(/bin/bash "${BASH_SOURCE[0]}" "$case_dir" 2>&1)"; then
      echo "self-test: /bin/bash could not scan a tree of 600 files: $output" >&2
      failures=1
    fi
  fi

  reset
  printf 'let x = 1\n' >"$case_dir/App/A.swift"
  expect_each_scan_checked "$scratch" "find sort xargs perl" "$BASH" "${BASH_SOURCE[0]}" "$case_dir" ||
    failures=1

  reset
  ln -s nobody@nowhere.1:1 "$case_dir/App/.#A.swift"
  expect "an editor's lock file" accept

  reset
  mkdir "$case_dir/App/X.swift"
  expect "a folder named like a source file" accept

  reset
  ln -s nobody@nowhere.1:1 "$case_dir/$MODULE/.#Table.swift"
  expect "an editor's lock file in the module" accept

  reset
  mkdir "$case_dir/$MODULE/X.swift"
  expect "a folder named like a source file in the module" accept

  reset
  rm -rf "$case_dir/UITests"
  expect_failure "a source folder that is gone" "the scan of UITests failed"

  rm -rf "$case_dir"
  expect "a missing module" reject "$MODULE"

  if [ "$failures" = "0" ]; then
    echo "The private WebKit check rejects and accepts the cases it should."
  fi

  return "$failures"
}

if [ "${1:-}" = "--self-test" ]; then
  self_test
  exit $?
fi

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

if check_root "$ROOT"; then
  echo "Private WebKit API is reached only by the BrowserInspector module."
else
  exit 1
fi
