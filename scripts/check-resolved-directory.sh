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
# The app builds two. One checks for every terminal, panel, script, and layout. The other is File
# Explorer's alone, with its own queue and bound, so a folder parked on a dead mount there holds back
# no terminal's check.
#
# The checks:
#   1. TerminalLaunch.workingDirectory and TerminalLaunch.fallbackDirectory are ResolvedDirectory.
#   2. ResolvedDirectory has only a fileprivate initializer.
#   3. No type conforms ResolvedDirectory to Codable, Decodable, Encodable, or a literal protocol.
#   4. DirectoryResolver is constructed only in the app delegate and its debug hook, and in the
#      resolver's own module.
#   5. The app delegate makes its two resolvers once each, as `directories` and
#      `explorerDirectories`, and builds one only inside `makeDirectoryResolver`. Every File Explorer
#      call takes `explorerDirectories`, and the delegate names it nowhere else.
#
# The checks read text and do not parse Swift, so they miss what only types or values show:
#   - A construction with an inferred type, such as `.init()`, or through a type alias.
#   - A construction or a use inside a string interpolation. A string nested in an interpolation,
#     or a regex literal that holds a quote or `//`, can also hide the code after it.
#   - The explorer's resolver reaching another caller as a value, such as through a closure that
#     captures `self` or what a function returns.
#
# Usage: scripts/check-resolved-directory.sh [root]
#        scripts/check-resolved-directory.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

RESOLVER="Packages/UnitermKit/Sources/DirectoryResolution/DirectoryResolver.swift"
LAUNCH="Packages/UnitermKit/Sources/TerminalSurface/TerminalSession.swift"

# Prints one finding per line for the resolvers the app delegate makes and where it hands them.
# Comments go and strings are emptied first, so neither hides a line of code nor passes for one.
scan_delegate() {
  perl -0777 -e '
    my ($file) = @ARGV;
    open(my $fh, "<", $file) or exit 0;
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

    # Each resolver is made once, by the maker.
    my %made;
    my $mentions = () = $text =~ /(?<!func )\bmakeDirectoryResolver\b/g;
    $made{$_}++
      for $text =~ /\bself\.(directories|explorerDirectories)\s*=\s*Self\.makeDirectoryResolver\s*\(/g;
    my $kept = ($made{directories} || 0) + ($made{explorerDirectories} || 0);

    if ($mentions != $kept || grep { $_ > 1 } values %made) {
      print "makes a resolver beyond directories and explorerDirectories.\n";
    }

    # Only the body of the maker builds one.
    my $outside = $text;
    $outside =~ s/\bfunc\s+makeDirectoryResolver\b[^{]*(\{(?:[^{}]++|(?1))*\})//;

    if ($outside =~ /(?<![A-Za-z])DirectoryResolver\s*(?:\(|\.\s*init\b)/) {
      print "constructs a DirectoryResolver outside makeDirectoryResolver.\n";
    }

    # File Explorer takes the resolver of its own. Its own argument counts, not one of a nested call.
    my $bare = 0;
    $text =~ s{
      \b FileExplorerApplet (?: \.restoration | \.init )? \s* (?<args> \( (?: [^()]++ | (?&args) )* \) )
    }{
      my $call = $&;
      my $own = substr($+{args}, 1, -1);
      1 while $own =~ s/\([^()]*\)//g;

      $bare++ unless $own =~ /\bdirectories:\s*explorerDirectories\s*(?:,|$)/;
      $call =~ s/\bdirectories:\s*explorerDirectories\b(?!\s*[.?!])/directories: handed/;
      $call;
    }gex;

    if ($bare) {
      print "builds File Explorer without explorerDirectories.\n";
    }

    # Any other mention, such as an alias, could carry it elsewhere.
    $text =~ s/\bprivate\s+let\s+explorerDirectories\s*:\s*DirectoryResolver\b//g;
    $text =~ s/\bself\.explorerDirectories\s*=\s*Self\.makeDirectoryResolver\b//g;
    $text =~ s/\blet\s+explorerDirectories\s*=\s*self\.explorerDirectories\b(?!\s*[.?!])//g;

    if ($text =~ /\bexplorerDirectories\b/) {
      print "hands explorerDirectories to something other than File Explorer.\n";
    }
  ' "$1"
}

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

  while IFS= read -r finding; do
    [ -n "$finding" ] && fail "App/AppDelegate.swift: $finding"
  done < <(scan_delegate "$root/App/AppDelegate.swift")

  while IFS= read -r file; do
    local relative="${file#"$root"/}"

    case "$relative" in
      App/AppDelegate.swift | App/StalledDirectoryTestHook.swift) continue ;;
      Packages/UnitermKit/Sources/DirectoryResolution/*) continue ;;
      Packages/UnitermKit/Tests/*) continue ;;
    esac

    if grep -Eq 'DirectoryResolver[[:space:]]*(\(|\.[[:space:]]*init)' "$file"; then
      fail "$relative: constructs a DirectoryResolver. Only the app delegate builds one."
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
    delegate
  }

  # An app delegate that makes both resolvers, with any extra lines after.
  delegate() {
    {
      printf 'private let directories: DirectoryResolver\n'
      printf 'private let explorerDirectories: DirectoryResolver\n'
      printf 'self.directories = Self.makeDirectoryResolver(environment)\n'
      printf 'self.explorerDirectories = Self.makeDirectoryResolver(environment)\n'
      printf 'func makeDirectoryResolver() -> DirectoryResolver {\n  return DirectoryResolver()\n}\n'
      printf 'let explorerDirectories = self.explorerDirectories\n'
      printf 'FileExplorerApplet.restoration(directories: explorerDirectories)\n'
      printf 'FileExplorerApplet(\n  start: directory, directories: explorerDirectories)\n'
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
  delegate 'let third = Self.makeDirectoryResolver(environment)'
  expect "a third resolver" reject "beyond directories and explorerDirectories"

  seed
  delegate 'self.directories = Self.makeDirectoryResolver(environment)'
  expect "a resolver made again" reject "beyond directories and explorerDirectories"

  seed
  delegate 'let third = DirectoryResolver()'
  expect "a resolver built in place" reject "outside makeDirectoryResolver"

  seed
  delegate 'FileExplorerApplet(start: nil, directories: directories)'
  expect "an explorer on the app's resolver" reject "without explorerDirectories"

  seed
  delegate 'TerminalApplet(directories: explorerDirectories)'
  expect "a terminal on the explorer's resolver" reject "other than File Explorer"

  seed
  delegate 'FileExplorerApplet(start: start(of: pick(1)), directories: explorerDirectories)'
  expect "an argument in parentheses before the resolver" accept

  seed
  delegate 'FileExplorerApplet(start: f(directories: explorerDirectories), directories: directories)'
  expect "the resolver handed to a nested call only" reject "without explorerDirectories"

  seed
  delegate '/* FileExplorerApplet(start: nil) /* nested */ DirectoryResolver() */'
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
  expect "the maker taken as a value" reject "beyond directories and explorerDirectories"

  seed
  delegate 'let shared = explorerDirectories' 'TerminalApplet(directories: shared)'
  expect "an alias of the explorer's resolver" reject "other than File Explorer"

  seed
  printf 'let second = DirectoryResolver.init(home: "/tmp")\n' \
    >"$scratch/case/Packages/UnitermKit/Sources/WindowKit/Second.swift"
  expect "a second resolver built by init" reject "constructs a DirectoryResolver"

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
