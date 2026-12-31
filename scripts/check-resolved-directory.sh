#!/usr/bin/env bash
#
# Fails when a raw path could reach a terminal session start.
#
# A terminal launch carries two `ResolvedDirectory` values: the working directory and the fallback
# directory that libghostty starts the shell in when it cannot enter the first. Only the app's
# directory resolver makes one. The type holds that promise while it has no initializer outside its
# own file, no `Codable`, and no literal conformance. The resolver itself is built in one place in
# the app, so no resolver checks directories on its own.
#
# The checks:
#   1. TerminalLaunch.workingDirectory and TerminalLaunch.fallbackDirectory are ResolvedDirectory.
#   2. ResolvedDirectory has only a fileprivate initializer.
#   3. No type conforms ResolvedDirectory to Codable, Decodable, Encodable, or a literal protocol.
#   4. DirectoryResolver is constructed only in the app delegate and its debug hook, and in the
#      resolver's own module.
#   5. The app delegate makes its one resolver once, as `directories`, and builds one only inside
#      `makeDirectoryResolver`.
#
# The checks read text and do not parse Swift, so they miss what only types or values show:
#   - A construction with an inferred type, such as `.init()`, or through a type alias.
#   - A construction inside a string interpolation. A string nested in an interpolation,
#     or a regex literal that holds a quote or `//`, can also hide the code after it.
#
# Usage: scripts/check-resolved-directory.sh [root]
#        scripts/check-resolved-directory.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

RESOLVER="Packages/UnitermKit/Sources/DirectoryResolution/DirectoryResolver.swift"
LAUNCH="Packages/UnitermKit/Sources/TerminalSurface/TerminalSession.swift"

# Prints one finding per line for the resolvers the app delegate makes.
# Comments go and strings are emptied first, so neither hides a line of code nor passes for one.
scan_delegate() {
  perl -0777 -e '
    my ($file) = @ARGV;
    open(my $fh, "<", $file) or die "cannot read $file\n";
    local $/;
    my $text = <$fh>;

    $text =~ s{
        (?<string>
            (?<long> \#* ) """ .*? """ \k<long>
          | (?<raw> \#++ ) " .*? " \k<raw>
          | " (?: \\. | [^"\\\n] )* " )
      | (?<comment>
            // [^\n]*
          | (?<block> /\* (?: (?&block) | (?! /\* | \*/ ) . )*+ \*/ ) )
    }{ defined $+{string} ? q("") : " " }gsex;

    # The resolver is made once, by the maker.
    my $mentions = () = $text =~ /(?<!func )\bmakeDirectoryResolver\b/g;
    my $kept = () = $text =~ /\bself\.directories\s*=\s*Self\.makeDirectoryResolver\s*\(/g;

    if ($mentions != $kept || $kept > 1) {
      print "makes a resolver beyond directories.\n";
    }

    # Only the body of the maker builds one.
    my $outside = $text;
    $outside =~ s/\bfunc\s+makeDirectoryResolver\b[^{]*(\{(?:[^{}]++|(?1))*\})//;

    if ($outside =~ /(?<![A-Za-z])DirectoryResolver\s*(?:\(|\.\s*init\b)/) {
      print "constructs a DirectoryResolver outside makeDirectoryResolver.\n";
    }

  ' "$1"
}

# Prints one finding per line for the ResolvedDirectory declarations in a file. The second argument
# is "own" for the resolver's file and "other" for any other.
scan_declarations() {
  perl -0777 -e '
    my ($file, $where) = @ARGV;
    open(my $fh, "<", $file) or die "cannot read $file\n";
    local $/;
    my $text = <$fh>;
    while ($text =~ /\b(struct|extension|class|enum)\s+ResolvedDirectory\b([^{]*)\{/g) {
      my ($kind, $header) = ($1, $2);
      my $start = pos($text);
      my $depth = 1;
      my $i = $start;
      while ($depth > 0 && $i < length($text)) {
        my $c = substr($text, $i, 1);
        $depth++ if $c eq "{";
        $depth-- if $c eq "}";
        $i++;
      }
      my $block = substr($text, $start, $i - $start);
      if ($header =~ /(Codable|Decodable|Encodable|ExpressibleBy)/) {
        print "ResolvedDirectory conforms to Codable or a literal protocol.\n";
      }
      while ($block =~ /^[ \t]*((?:@\w+[ \t]+)*(?:\w+[ \t]+)*)init\b/mg) {
        my $mods = $1;
        if ($where eq "other") {
          print "an extension of ResolvedDirectory declares an initializer.\n";
        } elsif ($mods !~ /\b(fileprivate|private)\b/) {
          print "ResolvedDirectory has an initializer that is not fileprivate.\n";
        }
      }
    }
  ' "$1" "$2"
}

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

check_root() {
  local root="$1"
  local status=0
  local file files found

  fail() {
    echo "error: $*" >&2
    status=1
  }

  found="$(scan -E 'public var workingDirectory: ResolvedDirectory$' "$root/$LAUNCH")" || return 1
  if [ -z "$found" ]; then
    fail "$LAUNCH: TerminalLaunch.workingDirectory is not a ResolvedDirectory."
  fi

  found="$(scan -E 'public var fallbackDirectory: ResolvedDirectory$' "$root/$LAUNCH")" || return 1
  if [ -z "$found" ]; then
    fail "$LAUNCH: TerminalLaunch.fallbackDirectory is not a ResolvedDirectory."
  fi

  found="$(scan -E '^public struct ResolvedDirectory' "$root/$RESOLVER")" || return 1
  if [ -z "$found" ]; then
    fail "$RESOLVER: ResolvedDirectory is missing."
  fi

  # Every declaration of the type, in every file of the package and the app. The scan reads whole
  # files, so a header that spans lines, or an extension in another file, is seen. A declaration
  # that conforms to Codable or a literal protocol is refused. An initializer is refused unless it
  # is private to the resolver's own file, and an extension elsewhere may declare none.
  local finding findings where
  # -type f leaves out an editor's lock file, which is a link to nowhere. -prune keeps the walk out of
  # .build, where a running build deletes folders.
  if ! files="$(find "$root/Packages" "$root/App" -name .build -prune -o -type f -name '*.swift' -print)"; then
    fail "the scan for Swift files failed."
    return 1
  fi

  while IFS= read -r file; do
    [ -n "$file" ] || continue
    where=other
    [ "${file#"$root"/}" != "$RESOLVER" ] || where=own

    if ! findings="$(scan_declarations "$file" "$where")"; then
      fail "the scan of ${file#"$root"/} failed."
      continue
    fi

    while IFS= read -r finding; do
      [ -z "$finding" ] || fail "${file#"$root"/}: $finding"
    done <<<"$findings"
  done <<<"$files"

  if ! findings="$(scan_delegate "$root/App/AppDelegate.swift")"; then
    fail "the scan of App/AppDelegate.swift failed."
    return 1
  fi

  while IFS= read -r finding; do
    [ -z "$finding" ] || fail "App/AppDelegate.swift: $finding"
  done <<<"$findings"

  if ! files="$(find "$root/Packages/UnitermKit/Sources" "$root/App" -type f -name '*.swift')"; then
    fail "the scan for app and package sources failed."
    return 1
  fi

  while IFS= read -r file; do
    [ -n "$file" ] || continue
    local relative="${file#"$root"/}"

    case "$relative" in
      App/AppDelegate.swift | App/StalledDirectoryTestHook.swift) continue ;;
      Packages/UnitermKit/Sources/DirectoryResolution/*) continue ;;
      Packages/UnitermKit/Tests/*) continue ;;
    esac

    found="$(scan -E 'DirectoryResolver[[:space:]]*(\(|\.[[:space:]]*init)' "$file")" || return 1
    if [ -n "$found" ]; then
      fail "$relative: constructs a DirectoryResolver. Only the app delegate builds one."
    fi
  done <<<"$files"

  return "$status"
}

self_test() {
  # Sourced before the RETURN trap is set, since the end of a sourced file fires that trap too.
  # shellcheck source=scripts/self-test-lib.sh
  . "$(dirname "${BASH_SOURCE[0]}")/self-test-lib.sh"

  local scratch
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-resolved-directory.XXXXXX")"
  trap 'rm -rf "$scratch"' RETURN

  local failures=0

  seed() {
    rm -rf "$scratch/case"
    mkdir -p "$scratch/case/Packages/UnitermKit/Sources/DirectoryResolution" \
      "$scratch/case/Packages/UnitermKit/Sources/TerminalSurface" \
      "$scratch/case/Packages/UnitermKit/Sources/WindowKit" "$scratch/case/App"

    printf 'public struct ResolvedDirectory: Sendable, Hashable {\n  public let path: String\n\n  fileprivate init(path: String) {\n    self.path = path\n  }\n}\n' \
      >"$scratch/case/$RESOLVER"
    printf 'public struct TerminalLaunch {\n  public var workingDirectory: ResolvedDirectory\n  public var fallbackDirectory: ResolvedDirectory\n}\n' \
      >"$scratch/case/$LAUNCH"
    delegate
  }

  # An app delegate that makes its resolver, with any extra lines after.
  delegate() {
    {
      printf 'private let directories: DirectoryResolver\n'
      printf 'self.directories = Self.makeDirectoryResolver(environment)\n'
      printf 'func makeDirectoryResolver() -> DirectoryResolver {\n  return DirectoryResolver()\n}\n'
      printf '%s\n' "$@"
    } >"$scratch/case/App/AppDelegate.swift"
  }

  expect() {
    local name="$1" want="$2" where="${3:-}" got=0 output

    output="$(check_root "$scratch/case" 2>&1)" || got=$?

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
  printf 'public struct TerminalLaunch {\n  public var workingDirectory: String?\n  public var fallbackDirectory: ResolvedDirectory\n}\n' \
    >"$scratch/case/$LAUNCH"
  expect "a raw string in the launch" reject "workingDirectory is not a ResolvedDirectory"

  seed
  printf 'public struct TerminalLaunch {\n  public var workingDirectory: ResolvedDirectory\n  public var fallbackDirectory: String?\n}\n' \
    >"$scratch/case/$LAUNCH"
  expect "a raw string as the fallback" reject "fallbackDirectory is not a ResolvedDirectory"

  seed
  printf 'public struct TerminalLaunch {\n  public var workingDirectory: ResolvedDirectory\n}\n' \
    >"$scratch/case/$LAUNCH"
  expect "a launch with no fallback" reject "fallbackDirectory is not a ResolvedDirectory"

  seed
  printf 'public struct ResolvedDirectory: Sendable {\n  public let path: String\n\n  public init(path: String) {\n    self.path = path\n  }\n}\n' \
    >"$scratch/case/$RESOLVER"
  expect "a public initializer" reject "initializer that is not fileprivate"

  seed
  printf 'extension ResolvedDirectory: Codable {}\n' \
    >"$scratch/case/Packages/UnitermKit/Sources/WindowKit/Forge.swift"
  expect "a Codable extension" reject "Codable or a literal protocol"

  seed
  printf 'extension ResolvedDirectory: ExpressibleByStringLiteral {}\n' \
    >"$scratch/case/Packages/UnitermKit/Sources/WindowKit/Forge.swift"
  expect "a literal extension" reject "Codable or a literal protocol"

  seed
  printf 'public struct ResolvedDirectory: Sendable,\n  Codable\n{\n  public let path: String\n\n  fileprivate init(path: String) {\n    self.path = path\n  }\n}\n' \
    >"$scratch/case/$RESOLVER"
  expect "a conformance on the next line" reject "Codable or a literal protocol"

  seed
  printf 'extension ResolvedDirectory:\n  Sendable,\n  ExpressibleByStringLiteral\n{\n}\n' \
    >"$scratch/case/Packages/UnitermKit/Sources/WindowKit/Forge.swift"
  expect "a multi-line extension conformance" reject "Codable or a literal protocol"

  seed
  printf 'extension ResolvedDirectory {\n  public init(raw: String) {\n    self = .testing(raw)\n  }\n}\n' \
    >"$scratch/case/Packages/UnitermKit/Sources/WindowKit/Forge.swift"
  expect "an initializer in an extension" reject "extension of ResolvedDirectory declares an initializer"

  seed
  printf 'extension ResolvedDirectory {\n  static func testing(_ path: String) -> Int { 1 }\n}\n' \
    >"$scratch/case/Packages/UnitermKit/Sources/WindowKit/Fine.swift"
  expect "an extension with no initializer" accept

  seed
  printf 'let second = DirectoryResolver(home: "/tmp")\n' \
    >"$scratch/case/Packages/UnitermKit/Sources/WindowKit/Second.swift"
  expect "a second resolver" reject "constructs a DirectoryResolver"

  seed
  delegate 'let second = Self.makeDirectoryResolver(environment)'
  expect "a second resolver from the maker" reject "beyond directories"

  seed
  delegate 'self.directories = Self.makeDirectoryResolver(environment)'
  expect "a resolver made again" reject "beyond directories"

  seed
  delegate 'let third = DirectoryResolver()'
  expect "a resolver built in place" reject "outside makeDirectoryResolver"

  seed
  delegate '/* outer /* nested */ DirectoryResolver() */'
  expect "calls in a block comment" accept

  seed
  delegate 'func another() -> DirectoryResolver {' '  return DirectoryResolver()' '}'
  expect "a resolver returned by another function" reject "outside makeDirectoryResolver"

  seed
  delegate 'let third = DirectoryResolver.init()'
  expect "a resolver built by init" reject "outside makeDirectoryResolver"

  seed
  delegate 'let url = "https://example.invalid"; let third = DirectoryResolver()'
  expect "a resolver after a string with slashes" reject "outside makeDirectoryResolver"

  seed
  delegate 'let make = Self.makeDirectoryResolver'
  expect "the maker taken as a value" reject "beyond directories"

  seed
  printf 'let second = DirectoryResolver.init(home: "/tmp")\n' \
    >"$scratch/case/Packages/UnitermKit/Sources/WindowKit/Second.swift"
  expect "a second resolver built by init" reject "constructs a DirectoryResolver"

  # A NUL byte or one that is not UTF-8 makes GNU grep take a file for binary.
  gnu_like_grep "$scratch/gnu"

  local byte
  for byte in '\0000' '\0377'; do
    seed
    printf 'let r = DirectoryResolver() // %b\n' "$byte" >"$scratch/case/App/Zz.swift"
    PATH="$scratch/gnu:$PATH" expect "a resolver on a line with the byte $byte" \
      reject "App/Zz.swift: constructs a DirectoryResolver"
  done

  seed
  ln -s nobody@nowhere.1:1 "$scratch/case/App/.#A.swift"
  expect "an editor's lock file" accept

  seed
  mkdir "$scratch/case/App/X.swift"
  expect "a folder named like a source file" accept

  # A build writes and deletes under .build while the check runs, so the walk stays out of it.
  seed
  mkdir -p "$scratch/case/Packages/UnitermKit/.build/gone"
  chmod 000 "$scratch/case/Packages/UnitermKit/.build/gone"
  expect "a build folder that cannot be read" accept
  chmod 700 "$scratch/case/Packages/UnitermKit/.build/gone"

  seed
  expect_each_scan_checked "$scratch" "grep find perl" "$BASH" "${BASH_SOURCE[0]}" "$scratch/case" ||
    failures=1

  seed
  rm -rf "$scratch/case/Packages"
  expect "a missing package folder" reject "failed"

  seed
  rm "$scratch/case/App/AppDelegate.swift"
  expect "a missing app delegate" reject "failed"

  # macOS's bash 3.2 keeps a descriptor open for each process substitution in a loop, and past its
  # limit the scans stop without a word. So a violation at the end of a large tree is scanned under
  # that bash. How far the leak gets depends on the descriptor limit, so the case sets macOS's usual
  # 256.
  if [ -x /bin/bash ]; then
    seed

    local i output got=0
    for i in $(seq 1 600); do
      printf 'let x = 1\n' >"$scratch/case/App/F$i.swift"
    done
    printf 'let second = DirectoryResolver()\n' >"$scratch/case/App/Zz.swift"

    output="$(ulimit -n 256 && /bin/bash "${BASH_SOURCE[0]}" "$scratch/case" 2>&1)" || got=$?

    if [ "$got" = "0" ] || [[ "$output" != *"Zz.swift"* ]]; then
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
  echo "A terminal launch takes only a resolved directory, and only the app builds resolvers."
else
  exit 1
fi
