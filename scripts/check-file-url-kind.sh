#!/usr/bin/env bash
#
# Fails when a viewer, WindowKit, or SourceAccess builds a file URL from a path without saying
# whether it names a folder.
#
# URL(fileURLWithPath:) and URL(filePath:) ask the file system when they are not told. That blocks
# the calling thread for as long as the path's drive takes to answer. Pass isDirectory: or
# directoryHint: instead.
#
# The check reads text and does not parse Swift. It misses a URL built through a type alias, and
# appendingPathComponent, which asks the file system in the same way.
#
# Usage: scripts/check-file-url-kind.sh [root]
#        scripts/check-file-url-kind.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

SOURCES="Packages/UnitermKit/Sources"
MODULES="DataViewerApplet ImageViewerApplet ImageViewerModel MapViewerApplet TextViewerApplet
  TextViewerModel WindowKit SourceAccess"

# Prints the line of each call in a file that says no kind. Comments go and strings are emptied of
# their text first, so neither hides a call nor passes for one. An interpolation is code, so it
# stays.
scan() {
  perl -0777 -e '
    my ($file) = @ARGV;
    open(my $fh, "<", $file) or die "cannot read $file\n";
    local $/;
    my $text = <$fh>;

    my $token = qr{
        (?<string>
            (?<long> \#++ )?+ """
              (?: \\ (?(<long>) \k<long> ) (?<interp> \( (?: [^()"]++ | (?&interp) | (?&string) )*+ \) )
                | (?! """ (?(<long>) \k<long> ) ) . )*+
            """ (?(<long>) \k<long> )
          | (?<raw> \#++ )
              " (?: \\ \k<raw> (?&interp) | (?! " \k<raw> ) [^\n] )*+ " \k<raw>
          | " (?: \\ (?&interp) | \\ . | [^"\\\n] )*+ " )
      | (?<comment>
            // [^\n]*
          | (?<block> /\* (?: (?&block) | (?! /\* | \*/ ) . )*+ \*/ ) )
    }sx;

    # What is left of a string: its newlines, and the code of each interpolation.
    sub emptied {
      my ($string, $token) = @_;
      my ($hashes) = $string =~ /^(#*)/;
      my $kept = q("");

      while ($string =~ /(\n) | \\ \Q$hashes\E (?= \( ) | \\ . /gsx) {
        if (defined $1) { $kept .= "\n"; next; }
        next if substr($&, 1) ne $hashes;

        my ($depth, $from) = (0, pos($string));
        while (pos($string) < length($string)) {
          if ($string =~ /\G $token /gcx) { next; }
          $string =~ /\G (.) /gcsx;
          $depth++ if $1 eq "(";
          $depth-- if $1 eq ")";
          last if $depth == 0;
        }

        my $code = substr($string, $from, pos($string) - $from);
        $kept .= " " . stripped($code, $token);
      }

      return $kept;
    }

    sub stripped {
      my ($code, $token) = @_;

      $code =~ s{$token}{
        my ($whole, $string) = ($&, $+{string});
        defined $string ? emptied($string, $token) : " " . ("\n" x ($whole =~ tr/\n//))
      }ge;

      return $code;
    }

    $text = stripped($text, $token);

    while ($text =~ /(?: \bfileURLWithPath | (?: \bURL | \.init ) \s* \( \s* filePath ) \s* : /gx) {
      my ($start, $end) = ($-[0], $+[0]);
      my ($depth, $i) = (1, $end);
      my $own = "";

      # Only the call own labels count, not those of a call nested in an argument.
      while ($depth > 0 && $i < length($text)) {
        my $c = substr($text, $i, 1);
        $depth++ if $c eq "(";
        $depth-- if $c eq ")";
        $own .= $c if $depth == 1;
        $i++;
      }

      next if $own =~ /\b (?: isDirectory | directoryHint ) \s* : /x;

      print 1 + (substr($text, 0, $start) =~ tr/\n//), "\n";
    }
  ' "$1"
}

check_root() {
  local root="$1"
  local status=0
  local module file files line lines

  for module in $MODULES; do
    if [ ! -d "$root/$SOURCES/$module" ]; then
      echo "error: $SOURCES/$module is missing. Update the modules this check reads." >&2
      status=1
      continue
    fi

    if ! files="$(find "$root/$SOURCES/$module" -type f -name '*.swift')"; then
      echo "error: the scan of $SOURCES/$module failed." >&2
      status=1
      continue
    fi

    while IFS= read -r file; do
      [ -n "$file" ] || continue

      if ! lines="$(scan "$file")"; then
        echo "error: the scan of ${file#"$root"/} failed." >&2
        status=1
        continue
      fi

      while IFS= read -r line; do
        [ -n "$line" ] || continue
        echo "error: ${file#"$root"/}:$line: a file URL from a path says no isDirectory:." >&2
        status=1
      done <<<"$lines"
    done <<<"$files"
  done

  return "$status"
}

self_test() {
  # Sourced before the RETURN trap is set, since the end of a sourced file fires that trap too.
  # shellcheck source=scripts/self-test-lib.sh
  . "$(dirname "${BASH_SOURCE[0]}")/self-test-lib.sh"

  local scratch
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-file-url-kind.XXXXXX")"
  trap 'rm -rf "$scratch"' RETURN

  local failures=0
  local module

  for module in $MODULES; do
    mkdir -p "$scratch/$SOURCES/$module"
  done

  expect() {
    local name="$1" want="$2" code="$3" got=0

    printf '%b' "$code" >"$scratch/$SOURCES/WindowKit/Case.swift"
    check_root "$scratch" >/dev/null 2>&1 || got=$?

    if [ "$want" = "reject" ] && [ "$got" = "0" ]; then
      echo "self-test: $name was accepted" >&2
      failures=1
    elif [ "$want" = "accept" ] && [ "$got" != "0" ]; then
      echo "self-test: $name was rejected" >&2
      failures=1
    fi
  }

  expect "a call with no kind" reject 'let a = URL(fileURLWithPath: path)\n'
  expect "a call with a kind" accept 'let a = URL(fileURLWithPath: path, isDirectory: false)\n'
  expect "a kind on the next line" accept 'let a = URL(\n  fileURLWithPath: p(x),\n  isDirectory: true)\n'
  expect "a kind of a nested call only" reject \
    'let a = URL(fileURLWithPath: URL(fileURLWithPath: p, isDirectory: true).path)\n'
  expect "a relative call with no kind" reject 'let a = URL(fileURLWithPath: p, relativeTo: base)\n'
  expect "the newer spelling with no kind" reject 'let a = URL(filePath: path)\n'
  expect "the newer spelling with a hint" accept \
    'let a = URL(filePath: path, directoryHint: .notDirectory)\n'
  expect "an init with no kind" reject 'let a: URL = .init(fileURLWithPath: path)\n'
  expect "a call in a comment" accept '// URL(fileURLWithPath: path)\n'
  expect "a call in a string" accept 'let a = "URL(fileURLWithPath: path)"\n'
  expect "a call inside an interpolation" reject 'let a = "at \\(URL(fileURLWithPath: path).path)"\n'
  expect "a call with a string inside an interpolation" reject \
    'let a = "\\(URL(fileURLWithPath: at("x")).path)"\n'
  expect "a call inside a raw string's interpolation" reject \
    'let a = #"\\#(URL(fileURLWithPath: path).path)"#\n'
  expect "a kind inside an interpolation" accept \
    'let a = "\\(URL(fileURLWithPath: path, isDirectory: false).path)"\n'
  expect "a call a raw string only spells" accept \
    'let a = #"\\(URL(fileURLWithPath: path))"#\n'
  expect "another filePath label" accept 'XCTFail("x", filePath: file)\n'

  printf 'let a = 1\n' >"$scratch/$SOURCES/WindowKit/Case.swift"
  expect_each_scan_checked "$scratch" "find perl" "$BASH" "${BASH_SOURCE[0]}" "$scratch" || failures=1

  ln -s nobody@nowhere.1:1 "$scratch/$SOURCES/WindowKit/.#A.swift"
  expect "a lock file an editor leaves" accept 'let a = 1\n'
  unlink "$scratch/$SOURCES/WindowKit/.#A.swift"

  mkdir "$scratch/$SOURCES/WindowKit/X.swift"
  expect "a folder named like a source file" accept 'let a = 1\n'
  rmdir "$scratch/$SOURCES/WindowKit/X.swift"

  rmdir "$scratch/$SOURCES/TextViewerModel"
  expect "a module that is gone" reject 'let a = 1\n'
  mkdir "$scratch/$SOURCES/TextViewerModel"

  # macOS's bash 3.2 keeps a descriptor open for each process substitution in a loop, and past its
  # limit the scans stop without a word. So a violation at the end of a large tree is scanned under
  # that bash. How far the leak gets depends on the descriptor limit, so the case sets macOS's usual
  # 256.
  if [ -x /bin/bash ]; then

    local i output got=0
    for i in $(seq 1 600); do
      printf 'let x = 1\n' >"$scratch/$SOURCES/WindowKit/F$i.swift"
    done
    printf 'let a = URL(fileURLWithPath: path)\n' >"$scratch/$SOURCES/WindowKit/Zz.swift"

    output="$(ulimit -n 256 && /bin/bash "${BASH_SOURCE[0]}" "$scratch" 2>&1)" || got=$?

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
  echo "Every file URL from a path says whether it names a folder."
else
  exit 1
fi
