#!/usr/bin/env bash
#
# Fails when code that runs inside the app or the package test process edits the process
# environment with setenv, unsetenv, or putenv.
#
# uniterm never edits its own environment. A terminal's child gets the environment its engine is
# given, and libghostty keeps its own copy of the process's from its start. An edit from another
# thread races every getenv, and in the test process it leaks from one test class to the next.
#
# What it scans: every Swift, C, and Objective-C file under App/, and under the package's Sources/
# and Tests/. Comments and string literals are skipped, so a name that is only mentioned passes.
# Code inside a string's interpolation is still read. A bare reference such as
# `.forEach(unsetenv)` counts as a use. A file that ends inside a string, an interpolation, or a
# block comment fails, since the scanner must have misread it and skipped the code after.
#
# What it leaves out:
#   - Separate executables, by rule. Each executableTarget in Package.swift runs in a process of
#     its own, and so do Helpers/, the UI test runner, and the UI test fixtures, which it never
#     scans.
#   - Vendored code, by the VENDORED list below. It names the files scripts/vendor-janet.sh copies
#     into the CJanet target. A new vendored file gets a line there.
#
# Named allowances, each pinned to its file and its count of uses. An allowance whose file no
# longer holds exactly that many uses fails, so a stale one cannot linger.
#   - The `uniterm` command's loader scrub, which runs in the command's own process.
#   - The regression probe of libghostty's start, which removes a launch variable in a probe
#     process of its own to prove libghostty's copy survives it.
#
# Usage: scripts/check-no-setenv.sh [root]
#        scripts/check-no-setenv.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

PACKAGE="Packages/UnitermKit"

VENDORED=(
  "$PACKAGE/Sources/CJanet/janet.c"
  "$PACKAGE/Sources/CJanet/janet.h"
  "$PACKAGE/Sources/CJanet/janetconf.h"
  "$PACKAGE/Sources/CJanet/Unbuilt/shell.c"
)

# Each allowance is a path, the name it uses, and how many times.
ALLOWANCES=(
  "$PACKAGE/Sources/ScriptRuntime/LoaderScrub.swift unsetenv 1"
  "$PACKAGE/Tests/TerminalSurfaceTests/GhosttyStartTests.swift unsetenv 1"
)

# Prints the folder of each executable target in the manifest, relative to the root. A target
# with no path lives in Sources/<name>.
executable_folders() {
  perl -0777 -ne '
    my @parts = split /\.executableTarget\s*\(/;
    shift @parts;
    for my $part (@parts) {
      $part =~ s/\.(?:target|testTarget|executableTarget|binaryTarget|systemLibrary)\s*\(.*//s;
      my ($name) = $part =~ /name:\s*"([^"]+)"/;
      my ($path) = $part =~ /path:\s*"([^"]+)"/;
      next unless defined $name;
      print(($path // "Sources/$name"), "\n");
    }
  ' <"$1"
}

# Prints "line name" for each use of an environment-editing call in a file, outside comments and
# string literals. Comments and literal text keep only their newlines, so the line numbers stay
# true. Code inside a Swift interpolation, such as `"\(f("x"))"`, is kept as code, however deeply
# its strings nest. A C character literal such as `'"'` is skipped whole.
scan_file() {
  perl -0777 -e '
    my $file = shift;
    my $swift = $file =~ /\.swift\z/;
    open(my $fh, "<", $file) or die "cannot read $file\n";
    local $/;
    my $src = <$fh>;
    my $n = length $src;
    my $text = "";
    my $open;

    # Each frame is a string being read, with its closing delimiter and its interpolation
    # opener, or an interpolation being read as code, with its count of open parentheses.
    my @stack;
    my $i = 0;

    while ($i < $n) {
      my $top = @stack ? $stack[-1] : undef;

      if ($top && $top->{kind} eq "string") {
        if (substr($src, $i, length $top->{close}) eq $top->{close}) {
          $i += length $top->{close};
          pop @stack;
        } elsif (defined $top->{interp}
                 && substr($src, $i, length $top->{interp}) eq $top->{interp}) {
          $i += length $top->{interp};
          push @stack, { kind => "interp", depth => 0 };
        } elsif (substr($src, $i, length $top->{escape}) eq $top->{escape}) {
          $i += length $top->{escape};
          my $c = substr($src, $i, 1);
          $text .= "\n" if $c eq "\n";
          $i++;
        } else {
          my $c = substr($src, $i, 1);
          $text .= "\n" if $c eq "\n";
          $i++;
        }
        next;
      }

      if (substr($src, $i, 2) eq "//") {
        my $end = index($src, "\n", $i);
        $i = $end < 0 ? $n : $end;
        next;
      }

      # Swift nests block comments. C ends one at the first */, whatever it holds.
      if (substr($src, $i, 2) eq "/*") {
        my $depth = 0;
        while ($i < $n) {
          if (substr($src, $i, 2) eq "/*" && ($swift || $depth == 0)) {
            $depth++;
            $i += 2;
            next;
          }
          if (substr($src, $i, 2) eq "*/") { $depth--; $i += 2; last if $depth == 0; next; }
          $text .= "\n" if substr($src, $i, 1) eq "\n";
          $i++;
        }
        $open = "block comment" if $depth > 0;
        next;
      }

      # Swift reads """ as a multi-line opener only when nothing but whitespace follows it on its
      # line. Otherwise it is one quote that opens a one-line string, such as #""""#. C strings
      # have no raw form and no interpolation.
      pos($src) = $i;
      if ($swift && $src =~ /\G(#*)("""(?=[ \t]*\r?\n)|")/gc) {
        my ($hashes, $quote) = ($1, $2);
        $i += length($hashes) + length($quote);
        push @stack, {
          kind => "string", close => $quote . $hashes,
          interp => "\\" . $hashes . "(", escape => "\\" . $hashes,
        };
        next;
      }

      if (!$swift && substr($src, $i, 1) eq "\"") {
        $i++;
        push @stack, { kind => "string", close => "\"", interp => undef, escape => "\\" };
        next;
      }

      pos($src) = $i;
      if ($src =~ /\G(\x27(?:\\.|[^\x27\\\n])\x27)/gc) {
        $i += length $1;
        next;
      }

      my $c = substr($src, $i, 1);

      if ($top && $top->{kind} eq "interp") {
        if ($c eq "(") {
          $top->{depth}++;
        } elsif ($c eq ")") {
          if ($top->{depth} == 0) {
            pop @stack;
            $text .= " ";
            $i++;
            next;
          }
          $top->{depth}--;
        }
      }

      $text .= $c;
      $i++;
    }

    # A file that ends inside a literal means the scanner misread it, and code after the misread
    # went unscanned. Say so instead of passing quietly.
    $open = $stack[-1]{kind} eq "interp" ? "interpolation" : "string" if @stack;
    print "unclosed $open\n" if defined $open;

    my $line = 1;
    for my $chunk (split /(\n)/, $text) {
      if ($chunk eq "\n") { $line++; next; }
      while ($chunk =~ /\b(setenv|unsetenv|putenv)\b/g) {
        print "$line $1\n";
      }
    }
  ' "$1"
}

check_root() {
  local root="$1"
  local status=0

  fail() {
    echo "error: $*" >&2
    status=1
  }

  unclosed() {
    fail "$1: ends inside an unclosed $2, so the rest of it was not scanned. The scanner in scripts/check-no-setenv.sh misread it; fix the scanner, not the file."
  }

  local -a skipped=()
  local folder folders
  if ! folders="$(executable_folders "$root/$PACKAGE/Package.swift")"; then
    fail "the scan of $PACKAGE/Package.swift failed."
    return 1
  fi

  while IFS= read -r folder; do
    [ -n "$folder" ] && skipped+=("$PACKAGE/$folder")
  done <<<"$folders"

  local file files relative line name skip allowance findings

  # find fails on a folder that is not there.
  if ! files="$(find "$root/App" "$root/$PACKAGE/Sources" "$root/$PACKAGE/Tests" \
    -type f \( -name '*.swift' -o -name '*.c' -o -name '*.h' -o -name '*.m' -o -name '*.mm' \) \
    -not -path '*/.build/*' | sort)"; then
    fail "the scan for source files failed."
    return 1
  fi

  while IFS= read -r file; do
    [ -n "$file" ] || continue
    relative="${file#"$root"/}"

    skip=0
    for folder in "${skipped[@]}"; do
      [[ "$relative" == "$folder"/* ]] && skip=1
    done
    for vendored in "${VENDORED[@]}"; do
      [ "$relative" = "$vendored" ] && skip=1
    done
    [ "$skip" = 1 ] && continue

    allowance=""
    for entry in "${ALLOWANCES[@]}"; do
      [ "${entry%% *}" = "$relative" ] && allowance="$entry"
    done
    [ -n "$allowance" ] && continue

    if ! findings="$(scan_file "$file")"; then
      fail "the scan of $relative failed."
      continue
    fi

    while IFS=' ' read -r line name; do
      [ -n "$name" ] || continue
      if [ "$line" = "unclosed" ]; then
        unclosed "$relative" "$name"
        continue
      fi
      fail "$relative:$line: calls $name. uniterm never edits its own environment; give the child an environment instead."
    done <<<"$findings"
  done <<<"$files"

  for entry in "${ALLOWANCES[@]}"; do
    read -r relative name count <<<"$entry"

    findings=""
    if [ -f "$root/$relative" ] && ! findings="$(scan_file "$root/$relative")"; then
      fail "the scan of $relative failed."
      continue
    fi

    local open
    if ! open="$(awk '$1 == "unclosed" { $1 = ""; sub(/^ /, ""); print }' <<<"$findings")"; then
      fail "the scan of $relative failed."
      continue
    fi
    if [ -n "$open" ]; then
      unclosed "$relative" "$open"
      continue
    fi

    local found others
    if ! found="$(awk -v n="$name" 'NF && $2 == n' <<<"$findings" | wc -l | tr -d ' ')" ||
      ! others="$(awk -v n="$name" 'NF && $2 != n' <<<"$findings" | wc -l | tr -d ' ')"; then
      fail "the count of the uses in $relative failed."
      continue
    fi

    if [ "$found" != "$count" ]; then
      fail "$relative: allowed $count use of $name, and found $found. Update the allowance in scripts/check-no-setenv.sh."
    fi

    if [ "$others" != "0" ]; then
      fail "$relative: uses an environment-editing call other than its allowed $name."
    fi
  done

  return "$status"
}

self_test() {
  # Sourced before the RETURN trap is set, since the end of a sourced file fires that trap too.
  # shellcheck source=scripts/self-test-lib.sh
  . "$(dirname "${BASH_SOURCE[0]}")/self-test-lib.sh"

  local scratch
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-no-setenv.XXXXXX")"
  trap 'rm -rf "$scratch"' RETURN

  local failures=0
  local case_root="$scratch/case"

  seed() {
    rm -rf "$case_root"
    mkdir -p "$case_root/App" "$case_root/$PACKAGE/Sources/TerminalSurface" \
      "$case_root/$PACKAGE/Sources/ScriptRuntime" "$case_root/$PACKAGE/Sources/CJanet" \
      "$case_root/$PACKAGE/Sources/ScriptHelper" "$case_root/$PACKAGE/Tests/TerminalSurfaceTests" \
      "$case_root/$PACKAGE/Tests/NativeFixture" "$case_root/$PACKAGE/Tests/FileCallProbe" \
      "$case_root/UITests" "$case_root/Helpers/Tool"

    cat >"$case_root/$PACKAGE/Package.swift" <<'EOF'
let package = Package(
  targets: [
    .target(name: "ScriptRuntime"),
    .executableTarget(name: "ScriptHelper", dependencies: ["ScriptRuntime"]),
    .executableTarget(
      name: "NativeFixture", dependencies: [],
      path: "Tests/NativeFixture"),
    .target(name: "FileCallProbe", path: "Tests/FileCallProbe"),
  ]
)
EOF
    printf 'func enforce() {\n  unsetenv(marker)\n}\n' \
      >"$case_root/$PACKAGE/Sources/ScriptRuntime/LoaderScrub.swift"
    printf 'func probe() {\n  unsetenv(name)\n}\n' \
      >"$case_root/$PACKAGE/Tests/TerminalSurfaceTests/GhosttyStartTests.swift"
    printf 'let x = 1\n' >"$case_root/App/Main.swift"
  }

  expect() {
    local label="$1" want="$2" where="${3:-}" got=0 output

    output="$(check_root "$case_root" 2>&1)" || got=$?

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
  printf 'func start() {\n\n  setenv("GHOSTTY_RESOURCES_DIR", path, 1)\n}\n' \
    >"$case_root/$PACKAGE/Sources/TerminalSurface/Engine.swift"
  expect "a setenv in a library" reject "Sources/TerminalSurface/Engine.swift:3: calls setenv"

  seed
  printf 'names.forEach(unsetenv)\n' >"$case_root/$PACKAGE/Sources/TerminalSurface/Scrub.swift"
  expect "a bare reference" reject "Scrub.swift:1: calls unsetenv"

  seed
  printf 'unsetenv("SHELL")\n' >"$case_root/App/Main.swift"
  expect "an unsetenv in the app" reject "App/Main.swift:1: calls unsetenv"

  seed
  printf 'void f(void) { putenv(entry); }\n' >"$case_root/$PACKAGE/Tests/FileCallProbe/probe.c"
  expect "a putenv in C linked into the tests" reject "probe.c:1: calls putenv"

  seed
  printf 'int f(void) { return setenv("A", "1", 1); }\n' \
    >"$case_root/$PACKAGE/Sources/CJanet/uniterm_janet.c"
  expect "uniterm's own C beside the vendored Janet" reject "uniterm_janet.c:1: calls setenv"

  seed
  printf 'let forms = ["fiber/setenv", "os/setenv"]\n// setenv would race getenv\n/* unsetenv\n   putenv */\nlet doc = """\n  setenv(x)\n  """\nlet raw = #"unsetenv("A")"#\n' \
    >"$case_root/$PACKAGE/Sources/ScriptRuntime/Lint.swift"
  expect "names in strings and comments" accept

  seed
  cat >"$case_root/$PACKAGE/Sources/TerminalSurface/Interpolated.swift" <<'EOF'
let label = "\(name("x"))"; setenv("A", "1", 1)
EOF
  expect "a call after an interpolation that holds a string" reject \
    "Interpolated.swift:1: calls setenv"

  seed
  cat >"$case_root/$PACKAGE/Sources/TerminalSurface/Interpolated.swift" <<'EOF'
let quote = "\(name("\""))"; unsetenv("B")
EOF
  expect "a call after an interpolation that holds an escaped quote" reject \
    "Interpolated.swift:1: calls unsetenv"

  seed
  cat >"$case_root/$PACKAGE/Sources/TerminalSurface/Interpolated.swift" <<'EOF'
let raw = #"\#(name(")"))"#; putenv(entry)
let multi = """
  \(name("""
    inner
    """)) setenv
  """
let call = "\(setenv("C", "1", 1))"
EOF
  expect "a call after a raw interpolation" reject "Interpolated.swift:1: calls putenv"
  expect "a call inside an interpolation" reject "Interpolated.swift:7: calls setenv"

  seed
  cat >"$case_root/$PACKAGE/Sources/TerminalSurface/Raw.swift" <<'EOF'
let empty = #""""#
setenv("A", "1", 1)
let quoted = #"""x"""#; unsetenv("B")
EOF
  expect "a call after a one-line raw string that starts with three quotes" reject \
    "Raw.swift:2: calls setenv"
  expect "a call after a one-line raw string that holds quotes" reject \
    "Raw.swift:3: calls unsetenv"

  seed
  printf 'let doc = #"""  \n  setenv("A", "1", 1)\n  """#\nlet x = 1\n' \
    >"$case_root/$PACKAGE/Sources/TerminalSurface/Raw.swift"
  expect "a multi-line raw string whose opener has trailing spaces" accept

  seed
  printf 'let open = "abc\nsetenv("A", "1", 1)\n' \
    >"$case_root/$PACKAGE/Sources/TerminalSurface/Open.swift"
  expect "a file that ends inside a string" reject "Open.swift: ends inside an unclosed string"

  seed
  printf 'let open = "\\(f(\n' >"$case_root/$PACKAGE/Sources/TerminalSurface/Open.swift"
  expect "a file that ends inside an interpolation" reject \
    "Open.swift: ends inside an unclosed interpolation"

  seed
  printf 'let x = 1\n/* open\n' >"$case_root/$PACKAGE/Sources/TerminalSurface/Open.swift"
  expect "a file that ends inside a block comment" reject \
    "Open.swift: ends inside an unclosed block comment"

  seed
  printf 'func probe() {\n  unsetenv(name)\n}\nlet open = "\n' \
    >"$case_root/$PACKAGE/Tests/TerminalSurfaceTests/GhosttyStartTests.swift"
  expect "an allowed file that ends inside a string" reject \
    "GhosttyStartTests.swift: ends inside an unclosed string"

  seed
  printf '/* a /* b */ int f(void) { return setenv("A", "1", 1); }\n' \
    >"$case_root/$PACKAGE/Sources/CJanet/nested.c"
  expect "a C comment that holds a comment opener" reject "nested.c:1: calls setenv"

  seed
  printf 'char quote = \x27"\x27; int f(void) { return setenv("A", "1", 1); }\n' \
    >"$case_root/$PACKAGE/Sources/CJanet/quote.c"
  expect "a call after a C character literal that holds a quote" reject \
    "quote.c:1: calls setenv"

  seed
  printf '/* outer /* inner */ setenv still a comment */ unsetenv("B")\n' \
    >"$case_root/$PACKAGE/Sources/TerminalSurface/Nested.swift"
  expect "a call after a nested Swift block comment" reject "Nested.swift:1: calls unsetenv"

  seed
  printf '/* outer /* inner */ setenv still a comment */\nlet x = 1\n' \
    >"$case_root/$PACKAGE/Sources/TerminalSurface/Nested.swift"
  expect "a name inside a nested Swift block comment" accept

  seed
  printf 'int main(void) { setenv("A", "1", 1); return 0; }\n' \
    >"$case_root/$PACKAGE/Sources/ScriptHelper/main.c"
  printf 'int main(void) { setenv("A", "1", 1); return 0; }\n' \
    >"$case_root/$PACKAGE/Tests/NativeFixture/main.c"
  expect "executable targets" accept

  seed
  printf 'static int f(void) { return setenv("A", "1", 1); }\n' \
    >"$case_root/$PACKAGE/Sources/CJanet/janet.c"
  printf 'setenv("A", "1", 1)\n' >"$case_root/UITests/Launch.swift"
  printf 'setenv("A", "1", 1)\n' >"$case_root/Helpers/Tool/main.swift"
  expect "vendored Janet, UI tests, and helpers" accept

  seed
  printf 'func probe() {}\n' >"$case_root/$PACKAGE/Tests/TerminalSurfaceTests/GhosttyStartTests.swift"
  expect "a stale allowance" reject "allowed 1 use of unsetenv, and found 0"

  seed
  printf 'func probe() {\n  unsetenv(a)\n  unsetenv(b)\n}\n' \
    >"$case_root/$PACKAGE/Tests/TerminalSurfaceTests/GhosttyStartTests.swift"
  expect "a second use in an allowed file" reject "allowed 1 use of unsetenv, and found 2"

  seed
  printf 'func enforce() {\n  unsetenv(marker)\n  setenv(a, b, 1)\n}\n' \
    >"$case_root/$PACKAGE/Sources/ScriptRuntime/LoaderScrub.swift"
  expect "another call in an allowed file" reject "other than its allowed unsetenv"

  seed
  expect_each_scan_checked "$scratch" "perl find sort awk wc tr" "$BASH" "${BASH_SOURCE[0]}" \
    "$case_root" || failures=1

  seed
  rm -rf "$case_root/App"
  expect "a source folder that is gone" reject "failed"

  seed
  rm "$case_root/$PACKAGE/Package.swift"
  expect "a missing manifest" reject "failed"

  # macOS's bash 3.2 keeps a descriptor open for each process substitution in a loop, and past its
  # limit the scans stop without a word. So a violation at the end of a large tree is scanned under
  # that bash. How far the leak gets depends on the descriptor limit, so the case sets macOS's usual
  # 256.
  if [ -x /bin/bash ]; then
    seed

    local i output got=0
    for i in $(seq 1 600); do
      printf 'let x = 1\n' >"$case_root/App/F$i.swift"
    done
    printf 'unsetenv("SHELL")\n' >"$case_root/App/Zz.swift"

    output="$(ulimit -n 256 && /bin/bash "${BASH_SOURCE[0]}" "$case_root" 2>&1)" || got=$?

    if [ "$got" = "0" ] || [[ "$output" != *"App/Zz.swift:1: calls unsetenv"* ]]; then
      echo "self-test: /bin/bash did not scan to the end of a tree of 600 files: $output" >&2
      failures=1
    fi
  fi

  return "$failures"
}

if [ "${1:-}" = "--self-test" ]; then
  self_test
  exit $?
fi

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

if check_root "$ROOT"; then
  echo "Nothing linked into the app or the package test process edits the process environment."
else
  exit 1
fi
