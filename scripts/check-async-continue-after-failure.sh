#!/usr/bin/env bash
#
# Fails when a test file that holds an async test method also sets continueAfterFailure to false.
#
# A failed assertion in an async test, with that setting, ends the test process instead of the one
# test. xctest exits with status 75 and prints no summary, so every test after it is lost. Leave
# the setting at its default in a class that holds async tests. End a test early with a thrown
# error where a later line would trap on a failed precondition.
#
# What it scans:
#   - Every Swift file under the package's Tests/. A file fails when it holds the assignment and
#     any async method. The scan is per file, since a signature may wrap async onto its own line.
#   - Every Swift file under UITests/. UnitermUITestCase sets the setting for every UI test class
#     through inheritance, so a file there fails when it holds an async method at all.
#
# Comments and string literals are skipped, so a name that is only mentioned passes. Only a
# declaration whose parameter clause is followed by `async` counts as an async method.
#
# Usage: scripts/check-async-continue-after-failure.sh [root]
#        scripts/check-async-continue-after-failure.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

PACKAGE_TESTS="Packages/UnitermKit/Tests"
UI_TESTS="UITests"

# Prints "assigns" when the file assigns false to continueAfterFailure, and "async" when it declares
# an async function, initializer, or subscript. Both are read outside comments and string literals.
# Code inside a string's interpolation is still read. A file that ends inside a string or a comment
# prints "unclosed", since the code after the misread went unscanned.
#
# The scanner follows scripts/check-no-setenv.sh. A declaration is async when `async` comes right
# after its parameter clause, so a call such as `DispatchQueue.main.async` and a parameter of async
# function type do not count.
scan_file() {
  perl -0777 -e '
    my $file = shift;
    open(my $fh, "<", $file) or die "cannot read $file\n";
    local $/;
    my $src = <$fh>;
    my $n = length $src;
    my $code = "";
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
          $code .= " ";
        } elsif (substr($src, $i, length $top->{interp}) eq $top->{interp}) {
          $i += length $top->{interp};
          push @stack, { kind => "interp", depth => 0 };
        } elsif (substr($src, $i, length $top->{escape}) eq $top->{escape}) {
          $i += length($top->{escape}) + 1;
        } else {
          $i++;
        }
        next;
      }

      if (substr($src, $i, 2) eq "//") {
        my $end = index($src, "\n", $i);
        $i = $end < 0 ? $n : $end;
        next;
      }

      # Swift nests block comments.
      if (substr($src, $i, 2) eq "/*") {
        my $depth = 0;
        while ($i < $n) {
          if (substr($src, $i, 2) eq "/*") { $depth++; $i += 2; next; }
          if (substr($src, $i, 2) eq "*/") { $depth--; $i += 2; last if $depth == 0; next; }
          $i++;
        }
        $open = "block comment" if $depth > 0;
        $code .= " ";
        next;
      }

      # Swift reads """ as a multi-line opener only when nothing but whitespace follows it on its
      # line. Otherwise it is one quote that opens a one-line string, such as #""""#.
      pos($src) = $i;
      if ($src =~ /\G(#*)("""(?=[ \t]*\r?\n)|")/gc) {
        my ($hashes, $quote) = ($1, $2);
        $i += length($hashes) + length($quote);
        push @stack, {
          kind => "string", close => $quote . $hashes,
          interp => "\\" . $hashes . "(", escape => "\\" . $hashes,
        };
        next;
      }

      my $c = substr($src, $i, 1);

      if ($top && $top->{kind} eq "interp") {
        if ($c eq "(") {
          $top->{depth}++;
        } elsif ($c eq ")") {
          if ($top->{depth} == 0) {
            pop @stack;
            $code .= " ";
            $i++;
            next;
          }
          $top->{depth}--;
        }
      }

      $code .= $c;
      $i++;
    }

    $open = $stack[-1]{kind} eq "interp" ? "interpolation" : "string" if @stack;

    if (defined $open) {
      print "unclosed $open\n";
      exit 0;
    }

    print "assigns\n" if $code =~ /\bcontinueAfterFailure\s*=\s*false\b/;

    # Walks each declaration past its name and generic clause to its parameter clause, then reads
    # the effect that follows the clause.
    while ($code =~ /\b(?:func\s+[^\s(<]+|init[?!]?|subscript)\s*/g) {
      my $j = pos($code);

      if (substr($code, $j, 1) eq "<") {
        my $angles = 0;
        while ($j < length $code) {
          my $c = substr($code, $j, 1);
          $angles++ if $c eq "<";
          $angles-- if $c eq ">";
          $j++;
          last if $angles == 0;
        }
        $j++ while substr($code, $j, 1) =~ /\s/;
      }

      next unless substr($code, $j, 1) eq "(";

      my $parens = 0;
      while ($j < length $code) {
        my $c = substr($code, $j, 1);
        $parens++ if $c eq "(";
        $parens-- if $c eq ")";
        $j++;
        last if $parens == 0;
      }

      if (substr($code, $j) =~ /\A\s*async\b/) {
        print "async\n";
        last;
      }
    }
  ' "$1"
}

check_root() {
  local root="$1"
  local status=0

  unclosed() {
    echo "error: $1: ends inside an unclosed $2, so the rest of it was not scanned. The scanner in scripts/check-async-continue-after-failure.sh misread it; fix the scanner, not the file." >&2
    status=1
  }

  local file files relative found assigns async

  # find fails on a folder that is not there.
  if ! files="$(find "$root/$PACKAGE_TESTS" -type f -name '*.swift' -not -path '*/.build/*' | sort)"; then
    echo "error: the scan of $PACKAGE_TESTS failed." >&2
    return 1
  fi

  while IFS= read -r file; do
    [ -n "$file" ] || continue
    relative="${file#"$root"/}"

    if ! found="$(scan_file "$file")"; then
      echo "error: the scan of $relative failed." >&2
      status=1
      continue
    fi

    if [[ "$found" == unclosed* ]]; then
      unclosed "$relative" "${found#unclosed }"
      continue
    fi

    assigns=0
    async=0
    [[ "$found" == *assigns* ]] && assigns=1
    [[ "$found" == *async* ]] && async=1

    if [ "$assigns" = 1 ] && [ "$async" = 1 ]; then
      echo "error: $relative: sets continueAfterFailure = false and holds an async method. A failed assertion would end the whole test run. Remove the setting, or make the method sync." >&2
      status=1
    fi
  done <<<"$files"

  if ! files="$(find "$root/$UI_TESTS" -type f -name '*.swift' | sort)"; then
    echo "error: the scan of $UI_TESTS failed." >&2
    return 1
  fi

  while IFS= read -r file; do
    [ -n "$file" ] || continue
    relative="${file#"$root"/}"

    if ! found="$(scan_file "$file")"; then
      echo "error: the scan of $relative failed." >&2
      status=1
      continue
    fi

    if [[ "$found" == unclosed* ]]; then
      unclosed "$relative" "${found#unclosed }"
      continue
    fi

    if [[ "$found" == *async* ]]; then
      echo "error: $relative: holds an async method, and every UI test class sets continueAfterFailure = false through UnitermUITestCase. A failed assertion would end the whole test run. Make the method sync." >&2
      status=1
    fi
  done <<<"$files"

  return "$status"
}

self_test() {
  # Sourced before the RETURN trap is set, since the end of a sourced file fires that trap too.
  # shellcheck source=scripts/self-test-lib.sh
  . "$(dirname "${BASH_SOURCE[0]}")/self-test-lib.sh"

  local scratch
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-async-caf.XXXXXX")"
  trap 'rm -rf "$scratch"' RETURN

  local failures=0
  local case_root="$scratch/case"

  seed() {
    rm -rf "$case_root"
    mkdir -p "$case_root/$PACKAGE_TESTS/FooTests" "$case_root/$UI_TESTS"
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

  local foo="$case_root/$PACKAGE_TESTS/FooTests/FooTests.swift"

  seed
  printf 'final class FooTests: XCTestCase {\n  override func setUp() {\n    continueAfterFailure = false\n  }\n  func testA() async throws {}\n}\n' >"$foo"
  expect "the setting with an async test" reject "FooTests.swift: sets continueAfterFailure"

  seed
  printf 'final class FooTests: XCTestCase {\n  override func setUp() {\n    continueAfterFailure = false\n  }\n  func testA() throws {}\n}\n' >"$foo"
  expect "the setting with only sync tests" accept

  seed
  printf 'final class FooTests: XCTestCase {\n  // continueAfterFailure = false would end the run\n  /* continueAfterFailure = false */\n  func testA() async throws {}\n}\n' >"$foo"
  expect "the setting named only in comments" accept

  seed
  printf 'final class FooTests: XCTestCase {\n  override func setUp() {\n    continueAfterFailure = false\n  }\n  // an async note\n  func testA() throws {}\n}\n' >"$foo"
  expect "async named only in a comment" accept

  seed
  printf 'final class FooTests: XCTestCase {\n  override func setUp() {\n    continueAfterFailure = false\n  }\n  func testA()\n    async throws\n  {\n  }\n}\n' >"$foo"
  expect "async wrapped onto the next line" reject "FooTests.swift: sets continueAfterFailure"

  seed
  printf 'final class FooTests: XCTestCase {\n  func testA() async throws {}\n}\n' >"$foo"
  expect "an async test with the default setting" accept

  seed
  printf 'final class FooUITests: UnitermUITestCase {\n  func testA() async throws {}\n}\n' \
    >"$case_root/$UI_TESTS/FooUITests.swift"
  expect "a UI test file with an async method" reject "UITests/FooUITests.swift: holds an async method"

  seed
  printf 'final class FooUITests: UnitermUITestCase {\n  func testA() throws {}\n}\n' \
    >"$case_root/$UI_TESTS/FooUITests.swift"
  expect "a UI test file with only sync methods" accept

  seed
  printf 'final class FooTests: XCTestCase {\n  let glob = "a/*.json"\n  override func setUp() {\n    continueAfterFailure = false\n  }\n  func testA() async throws {}\n}\n' >"$foo"
  expect "the setting and an async test after a string that holds /*" reject \
    "FooTests.swift: sets continueAfterFailure"

  seed
  printf 'final class FooUITests: UnitermUITestCase {\n  func testA() throws {\n    DispatchQueue.main.async {}\n  }\n}\n' \
    >"$case_root/$UI_TESTS/FooUITests.swift"
  expect "a UI test file whose sync method calls DispatchQueue.main.async" accept

  seed
  printf 'final class FooTests: XCTestCase {\n  override func setUp() {\n    continueAfterFailure = false\n  }\n  func testA() throws {\n    XCTAssertEqual(word, "async")\n  }\n}\n' >"$foo"
  expect "the setting beside async only in a string" accept

  seed
  printf 'final class FooTests: XCTestCase {\n  override func setUp() {\n    continueAfterFailure = false\n  }\n  func run(_ body: () async -> Void) {}\n  func testA() throws {}\n}\n' >"$foo"
  expect "the setting beside a sync method that takes an async closure" accept

  seed
  printf 'final class FooUITests: UnitermUITestCase {\n  init() async {}\n}\n' \
    >"$case_root/$UI_TESTS/FooUITests.swift"
  expect "a UI test file with an async init" reject "UITests/FooUITests.swift: holds an async method"

  seed
  printf 'final class FooTests: XCTestCase {\n  let text = "never closed\n}\n' >"$foo"
  expect "a file that ends inside a string" reject "FooTests.swift: ends inside an unclosed string"

  seed
  printf 'func testA() {}\n' >"$foo"
  printf 'func testB() {}\n' >"$case_root/$UI_TESTS/FooUITests.swift"
  expect_each_scan_checked "$scratch" "find sort perl" "$BASH" "${BASH_SOURCE[0]}" "$case_root" ||
    failures=1

  seed
  ln -s nobody@nowhere.1:1 "$case_root/$UI_TESTS/.#A.swift"
  expect "an editor's lock file" accept

  seed
  mkdir "$case_root/$PACKAGE_TESTS/X.swift"
  expect "a folder named like a source file" accept

  seed
  rm -rf "$case_root/$UI_TESTS"
  expect "a test folder that is gone" reject "failed"

  return "$failures"
}

if [ "${1:-}" = "--self-test" ]; then
  self_test
  exit $?
fi

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

if check_root "$ROOT"; then
  echo "No test file sets continueAfterFailure = false beside an async method."
else
  exit 1
fi
