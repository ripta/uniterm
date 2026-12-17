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
# Comments are skipped, so a name that is only mentioned passes. String literals are not skipped.
#
# Usage: scripts/check-async-continue-after-failure.sh [root]
#        scripts/check-async-continue-after-failure.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

PACKAGE_TESTS="Packages/UnitermKit/Tests"
UI_TESTS="UITests"

# Prints "assigns" when the file assigns false to continueAfterFailure, and "async" when it holds
# the async keyword, both outside comments.
scan_file() {
  perl -0777 -e '
    my $file = shift;
    open(my $fh, "<", $file) or exit 0;
    local $/;
    my $src = <$fh>;

    my $depth = 0;
    my $code = "";
    my $i = 0;
    my $n = length $src;

    while ($i < $n) {
      my $two = substr($src, $i, 2);

      if ($depth == 0 && $two eq "//") {
        my $end = index($src, "\n", $i);
        $i = $end < 0 ? $n : $end;
        next;
      }

      if ($two eq "/*") {
        $depth++;
        $i += 2;
        next;
      }

      if ($depth > 0 && $two eq "*/") {
        $depth--;
        $i += 2;
        next;
      }

      $code .= substr($src, $i, 1) if $depth == 0;
      $i++;
    }

    print "assigns\n" if $code =~ /\bcontinueAfterFailure\s*=\s*false\b/;
    print "async\n" if $code =~ /\basync\b/;
  ' "$1"
}

check_root() {
  local root="$1"
  local status=0

  local file relative found assigns async
  while IFS= read -r file; do
    relative="${file#"$root"/}"
    found="$(scan_file "$file")"

    assigns=0
    async=0
    [[ "$found" == *assigns* ]] && assigns=1
    [[ "$found" == *async* ]] && async=1

    if [ "$assigns" = 1 ] && [ "$async" = 1 ]; then
      echo "error: $relative: sets continueAfterFailure = false and holds an async method. A failed assertion would end the whole test run. Remove the setting, or make the method sync." >&2
      status=1
    fi
  done < <(find "$root/$PACKAGE_TESTS" -type f -name '*.swift' -not -path '*/.build/*' 2>/dev/null | sort)

  while IFS= read -r file; do
    relative="${file#"$root"/}"
    found="$(scan_file "$file")"

    if [[ "$found" == *async* ]]; then
      echo "error: $relative: holds an async method, and every UI test class sets continueAfterFailure = false through UnitermUITestCase. A failed assertion would end the whole test run. Make the method sync." >&2
      status=1
    fi
  done < <(find "$root/$UI_TESTS" -type f -name '*.swift' 2>/dev/null | sort)

  return "$status"
}

self_test() {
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
