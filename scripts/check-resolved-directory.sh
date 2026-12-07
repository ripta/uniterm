#!/usr/bin/env bash
#
# Fails when a raw path could reach a terminal session start.
#
# A terminal launch carries two `ResolvedDirectory` values: the working directory and the fallback
# directory that libghostty starts the shell in when it cannot enter the first. Only the app's
# directory resolver makes one. The type holds that promise while it has no initializer outside its
# own file, no `Codable`, and no literal conformance. The resolver itself is built in one place in
# the app, so no second resolver checks directories on its own.
#
# The checks:
#   1. TerminalLaunch.workingDirectory and TerminalLaunch.fallbackDirectory are ResolvedDirectory.
#   2. ResolvedDirectory has only a fileprivate initializer.
#   3. No type conforms ResolvedDirectory to Codable, Decodable, Encodable, or a literal protocol.
#   4. DirectoryResolver is constructed only in the app delegate and its debug hook, and in the
#      resolver's own module.
#
# Usage: scripts/check-resolved-directory.sh [root]
#        scripts/check-resolved-directory.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

RESOLVER="Packages/UnitermKit/Sources/DirectoryResolution/DirectoryResolver.swift"
LAUNCH="Packages/UnitermKit/Sources/TerminalSurface/TerminalSession.swift"

# Prints one finding per line for the ResolvedDirectory declarations in a file. The second argument
# is "own" for the resolver's file and "other" for any other.
scan_declarations() {
  perl -0777 -e '
    my ($file, $where) = @ARGV;
    open(my $fh, "<", $file) or exit 0;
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

check_root() {
  local root="$1"
  local status=0
  local file

  fail() {
    echo "error: $*" >&2
    status=1
  }

  if ! grep -Eq 'public var workingDirectory: ResolvedDirectory$' "$root/$LAUNCH"; then
    fail "$LAUNCH: TerminalLaunch.workingDirectory is not a ResolvedDirectory."
  fi

  if ! grep -Eq 'public var fallbackDirectory: ResolvedDirectory$' "$root/$LAUNCH"; then
    fail "$LAUNCH: TerminalLaunch.fallbackDirectory is not a ResolvedDirectory."
  fi

  if ! grep -Eq '^public struct ResolvedDirectory' "$root/$RESOLVER"; then
    fail "$RESOLVER: ResolvedDirectory is missing."
  fi

  # Every declaration of the type, in every file of the package and the app. The scan reads whole
  # files, so a header that spans lines, or an extension in another file, is seen. A declaration
  # that conforms to Codable or a literal protocol is refused. An initializer is refused unless it
  # is private to the resolver's own file, and an extension elsewhere may declare none.
  local finding
  while IFS= read -r file; do
    while IFS= read -r finding; do
      [ -n "$finding" ] && fail "${file#"$root"/}: $finding"
    done < <(scan_declarations "$file" "$([ "${file#"$root"/}" = "$RESOLVER" ] && echo own || echo other)")
  done < <(find "$root/Packages" "$root/App" -name '*.swift' -not -path '*/.build/*' 2>/dev/null)

  while IFS= read -r file; do
    local relative="${file#"$root"/}"

    case "$relative" in
      App/AppDelegate.swift | App/StalledDirectoryTestHook.swift) continue ;;
      Packages/UnitermKit/Sources/DirectoryResolution/*) continue ;;
      Packages/UnitermKit/Tests/*) continue ;;
    esac

    if grep -Eq 'DirectoryResolver[[:space:]]*\(' "$file"; then
      fail "$relative: constructs a DirectoryResolver. The app builds the one resolver."
    fi
  done < <(find "$root/Packages/UnitermKit/Sources" "$root/App" -name '*.swift' 2>/dev/null)

  return "$status"
}

self_test() {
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
    printf 'let directories = DirectoryResolver()\n' >"$scratch/case/App/AppDelegate.swift"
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

  return "$failures"
}

if [ "${1:-}" = "--self-test" ]; then
  self_test
  exit $?
fi

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

if check_root "$ROOT"; then
  echo "A terminal launch takes only a resolved directory, and the app builds one resolver."
else
  exit 1
fi
