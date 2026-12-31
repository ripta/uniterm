#!/usr/bin/env bash
#
# Fails when Swift code splits or tests text at a slash by characters.
#
# The kernel ends a name at the slash byte. Swift compares and splits a String by characters, and a
# combining mark after a slash makes one character with it. Such a test passes over a slash that the
# kernel sees. Code that reads a string as a file path calls the PathNames module instead.
#
# What it scans: every Swift file under App/, Helpers/, and the package's Sources/, apart from
# PathNames itself. Comments and the text of multi-line strings are skipped. Code inside a string's
# interpolation is read. A literal read as bytes, after `ascii:` or before `.utf8`, passes. A file
# that ends inside a string, an interpolation, or a block comment fails, since the scanner must have
# misread it and skipped the code after.
#
# What it flags. A literal with a slash at its edge is one whose text starts or ends with a slash.
#   - split(separator:) and components(separatedBy:) with a literal that holds a slash
#   - hasPrefix, hasSuffix, contains, starts(with:), firstIndex(of:), lastIndex(of:), range(of:),
#     firstRange(of:), and trimmingPrefix whose argument holds a literal that holds a slash
#   - .first or .last compared with "/", forced or optional too
#   - a closure's argument, numbered or named, or a member of it, compared with "/"
#   - `+` or appending(_:) with a literal that ends in a slash, when no further `+` follows it
#   - a literal that ends in an interpolation and a slash
#   - a literal with a slash at its edge bound to any name: after `=`, as a default argument, as a
#     fallback or a branch of a bound value, or as an element of an array, set, or dictionary
#     literal. One that a `+` follows is a join and passes. So does one compared whole, and one that
#     is asked whether it contains a character.
#
# A scan of text cannot tell a path from any other string, and it cannot see:
#   - a comparison outside a closure of a character held in a name, such as `character == "/"`,
#     `case "/"`, or `where c == "/"`
#   - a slash reached through a constant another file declares, or computed by a call
#   - a test through an exempted constant, even in the same file, as `contains { path.hasPrefix($0) }`
#   - a literal that a property or function returns, or that a call is handed, outside the tests
#     above
#   - a slash added with append(_:), which also adds one element to a list
#   - a literal with a slash in its middle only, unless one of the tests above is handed it directly
#   - NSString and URL path calls, such as pathComponents and lastPathComponent
#   - a slash that a set of characters is asked about, as in `"/?#".contains($0)`, which misses a slash
#     joined to a mark
#   - tests, C sources, and UI test code, which it does not scan
#
# Each exemption names one file, one expression, how many times the file holds it, and why the
# expression splits or tests no path by characters. No form exempts a whole file or a whole list. An
# exemption whose file no longer holds exactly that many fails, so a stale one cannot linger.
#
# Usage: scripts/check-path-names.sh [root]
#        scripts/check-path-names.sh --no-exemptions root
#        scripts/check-path-names.sh --self-test
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

PACKAGE="Packages/UnitermKit"
SOURCES="$PACKAGE/Sources"
WORKBOOK="$SOURCES/TableData/Spreadsheet"
CONVERTER="$SOURCES/EasyListConversion/EasyListConverter.swift"
CLASSIFIER="$SOURCES/BrowserModel/AddressClassifier.swift"
EVENTS="$SOURCES/BrowserApplet/BrowserEvents.swift"
INSPECTOR="$SOURCES/BrowserInspector/InspectorNetwork.swift"
INSTALLER="$SOURCES/ScriptHost/ScriptCommandInstaller.swift"
NOTES="$SOURCES/WindowKit/LinkedFolderNotes.swift"

# Each exemption is a path, an expression, how many times, and a reason, separated by `|`.
EXEMPTIONS=(
  "$WORKBOOK/WorkbookPackage.swift|name.hasPrefix(\"/\")|1|a workbook part name"
  "$WORKBOOK/WorkbookPackage.swift|target.hasPrefix(\"/\")|1|a workbook part name"
  "$WORKBOOK/WorkbookPackage.swift|part.split(separator: \"/\"|2|a workbook part name"
  "$WORKBOOK/WorkbookPackage.swift|target.split(separator: \"/\"|1|a workbook part name"
  "$WORKBOOK/WorkbookParts.swift|.split(separator: \"/\"|1|a relationship type URI"
  "$SOURCES/BrowserApplet/CookieRules.swift|path.hasPrefix(\"/\")|1|a cookie path"
  "$EVENTS|mime.hasPrefix(\"image/\")|1|a MIME type"
  "$EVENTS|mime.hasPrefix(\"audio/\")|1|a MIME type"
  "$EVENTS|mime.hasPrefix(\"video/\")|1|a MIME type"
  "$INSPECTOR|binaryPrefixes = [\"image/\"]|1|a MIME type"
  "$INSPECTOR|binaryPrefixes = [\"audio/\"]|1|a MIME type"
  "$INSPECTOR|binaryPrefixes = [\"video/\"]|1|a MIME type"
  "$INSPECTOR|binaryPrefixes = [\"font/\"]|1|a MIME type"
  "$CLASSIFIER|text.hasSuffix(\"/\")|1|a typed address"
  "$CLASSIFIER|rest.hasPrefix(\"//\")|1|a typed address"
  "$CLASSIFIER|...].hasPrefix(\"//\")|1|a typed address"
  "$SOURCES/BrowserModel/LocalHostClassifier.swift|\$0 == \"/\"|1|an address, read by scalars"
  "$SOURCES/BrowserModel/ContentBlocking/ContentBlockingSubscription.swift|tag.hasPrefix(\"W/\")|1|a weak ETag"
  "$CONVERTER|pattern.hasPrefix(\"/\")|1|a block-list rule"
  "$CONVERTER|pattern.hasSuffix(\"/\")|1|a block-list rule"
  "$CONVERTER|lowered.hasPrefix(\"://\")|1|a block-list rule"
  "$CONVERTER|pattern.hasPrefix(\"://\")|2|a block-list rule"
  "$CONVERTER|prefix = \"^[^:]+://\"|1|a block-list rule"
  "$CONVERTER|pattern.dropFirst().range(of: \"://\")|1|a block-list rule"
  "$CONVERTER|+ \"://\"|1|a block-list rule"
  "$CONVERTER|host + \"/\"|1|a block-list rule"
  "$SOURCES/EasyListConversion/SelectorCheck.swift|outside.contains(\"/*\")|1|a CSS comment opener"
  "$SOURCES/ScriptRuntime/ScriptLint.swift|value.text + \"/\"|1|a Janet module prefix"
  "$SOURCES/GeoData/GeoJSONPatcher+Scope.swift|prefix + \"/\"|1|a pin ID scope, matched by bytes"
  "$CONVERTER|"'expression.hasPrefix("^[^:]+://([^/]+\\.)?")|1|a block-list rule'
  "$SOURCES/ScriptRuntime/ScriptLint.swift|names.contains(\"uniterm/browser\")|1|a Janet module name"
  "$SOURCES/ScriptRuntime/ScriptLint.swift|names.contains(\"uniterm/canvas\")|1|a Janet module name"
  "$SOURCES/TableData/Spreadsheet/SpreadsheetDates.swift|rest.hasPrefix(\"AM/PM\")|1|a date format code"
  "$SOURCES/TableData/Spreadsheet/SpreadsheetDates.swift|rest.hasPrefix(\"A/P\")|1|a date format code"
  "$SOURCES/AppletKit/KeyChord.swift|shiftedSymbols = [\"/\"]|1|the symbol a key types"
  "$SOURCES/ControllerPackage/ControllerKey.swift|shiftedSymbols = [\"/\"]|1|the symbol a key types"
  "$SOURCES/BrowserModel/DownloadName.swift|reserved = [\"/\"]|1|a character a file name may not hold"
  "$SOURCES/EasyListConversion/URLFilter.swift|hostEnd = [\"/\"]|1|a character that ends a host in a rule"

  # Real paths, each used whole. No test or split here reads one by characters.
  "$SOURCES/SourceAccess/DescriptorPath.swift|roots = [\"/tmp\"]|1|a path that is split by PathNames"
  "$SOURCES/SourceAccess/DescriptorPath.swift|roots = [\"/var\"]|1|a path that is split by PathNames"
  "$SOURCES/SourceAccess/DescriptorPath.swift|roots = [\"/etc\"]|1|a path that is split by PathNames"
  "$SOURCES/ControllerPackage/MachOLoadCheck.swift|systemFolders = [\"/usr/lib\"]|1|a path that is split by PathNames"
  "$SOURCES/ControllerPackage/MachOLoadCheck.swift|systemFolders = [\"/System/Library\"]|1|a path that is split by PathNames"
  "$NOTES|[\"/tmp\"]|1|a path that is compared whole"
  "$NOTES|[\"/var\"]|1|a path that is compared whole"
  "$NOTES|[\"/etc\"]|1|a path that is compared whole"
  "$INSTALLER|[\"/usr/local/bin\"]|1|a path that is compared whole"
  "$INSTALLER|[\"/opt/homebrew/bin\"]|1|a path that is compared whole"
  "$INSTALLER|[\"/opt/local/bin\"]|1|a path that is compared whole"
  "$INSTALLER|[\"/usr/bin\"]|1|a path that is compared whole"
  "$INSTALLER|[\"/bin\"]|1|a path that is compared whole"
  "$SOURCES/ScriptRuntime/ScriptOpenCommand.swift|root = ... \"/\"|1|a path that is compared whole and joined"
  "$SOURCES/ExecDriver/ExecEnvironment.swift|path = \"/usr/bin:/bin:/usr/sbin:/sbin\"|1|a search path handed on whole"
  "$SOURCES/TerminalSurface/GhosttyTerminalEngine.swift|defaultPath = \"/usr/bin:/bin:/usr/sbin:/sbin\"|1|a search path handed on whole"
  "$SOURCES/TerminalSurface/ShellPick.swift|fallback = \"/bin/sh\"|1|a path that is used whole"
  "$SOURCES/DocumentDecoding/SandboxProbe.swift|path = ... \"/etc/hosts\"|1|a path that is opened whole"
  "$SOURCES/ImageDecoding/SandboxProbe.swift|path = ... \"/etc/hosts\"|1|a path that is opened whole"
  "$SOURCES/ListConverting/SandboxProbe.swift|path = ... \"/etc/hosts\"|1|a path that is opened whole"
)

# Reads the files named on standard input, relative to the root, and the exemptions from the
# environment. It prints one line for each problem and fails when it printed any.
read -r -d '' SCANNER <<'PERL' || true
use strict;
use warnings;

my $root = shift;

# Returns the code of one file, with each one-line literal replaced by a numbered mark, the
# literals, and what the file ended inside.
sub blank {
  my ($src) = @_;
  my $n = length $src;
  my $text = "";
  my @literals;
  my $open;

  # Each frame is a string being read, or an interpolation being read as code.
  my @stack;
  my $i = 0;

  while ($i < $n) {
    my $top = @stack ? $stack[-1] : undef;

    if ($top && $top->{kind} eq "string") {
      if (substr($src, $i, length $top->{close}) eq $top->{close}) {
        my $body = substr($src, $top->{body}, $i - $top->{body});
        $i += length $top->{close};
        pop @stack;

        next if $top->{multi};

        my $bytes = substr($text, 0) =~ /\bascii:\s*\z/ || substr($src, $i, 5) eq ".utf8";

        push @literals, {
          source => substr($src, $top->{start}, $i - $top->{start}),
          holds => !$bytes && index($body, "/") >= 0,
          edge => !$bytes && $body =~ m{\A/|/\z} ? 1 : 0,
          starts => 0,
          ends => !$bytes && $body =~ m{/\z} ? 1 : 0,
          alone => !$bytes && $body eq "/",
          joined => !$bytes && $top->{interpolated} && $body =~ m{\)/\z} ? 1 : 0,
        };
        $text .= "\x01$#literals\x02";
      } elsif (substr($src, $i, length $top->{interp}) eq $top->{interp}) {
        $i += length $top->{interp};
        $top->{interpolated} = 1;
        $text .= " ";
        push @stack, { kind => "interp", depth => 0 };
      } elsif (substr($src, $i, length $top->{escape}) eq $top->{escape}) {
        $i += length $top->{escape};
        $text .= "\n" if substr($src, $i, 1) eq "\n";
        $i++;
      } else {
        $text .= "\n" if substr($src, $i, 1) eq "\n";
        $i++;
      }
      next;
    }

    if (substr($src, $i, 2) eq "//") {
      my $end = index($src, "\n", $i);
      $i = $end < 0 ? $n : $end;
      next;
    }

    if (substr($src, $i, 2) eq "/*") {
      my $depth = 0;
      while ($i < $n) {
        if (substr($src, $i, 2) eq "/*") { $depth++; $i += 2; next; }
        if (substr($src, $i, 2) eq "*/") { $depth--; $i += 2; last if $depth == 0; next; }
        $text .= "\n" if substr($src, $i, 1) eq "\n";
        $i++;
      }
      $open = "block comment" if $depth > 0;
      next;
    }

    # Swift reads """ as a multi-line opener only when nothing but whitespace follows it on its
    # line. Otherwise it is one quote that opens a one-line string, such as #""""#.
    pos($src) = $i;
    if ($src =~ /\G(#*)("""(?=[ \t]*\r?\n)|")/gc) {
      my ($hashes, $quote) = ($1, $2);
      my $start = $i;
      $i += length($hashes) + length($quote);
      push @stack, {
        kind => "string", close => $quote . $hashes, multi => length($quote) == 3,
        interp => "\\" . $hashes . "(", escape => "\\" . $hashes,
        start => $start, body => $i, interpolated => 0,
      };
      next;
    }

    my $c = substr($src, $i, 1);

    if ($top) {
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

  $open = $stack[-1]{kind} eq "interp" ? "interpolation" : "string" if @stack;

  return ($text, \@literals, $open);
}

# Returns [offset, end, expression] for each hit, in file order. The expression is nil where the
# hit is the text from offset to end.
sub find_hits {
  my ($text, $literals) = @_;

  my $lit = qr/\x01\d+\x02/;
  my $receiver = qr/(?:[\w\$]+[?!]?(?:\([^()\n]*\))?(?:\[[^\]\n]*\])?\s*\.\s*)*/;
  my $parens = qr/(\((?:[^()]++|(?-1))*+\))/;
  my $braces = qr/(\{(?:[^{}]++|(?-1))*+\})/;
  my $wrapped = qr/(?:(?:Character|\.init)\s*\(\s*)?/;
  my $member = qr/(?:[?!]?\.\w+)*[?!]?/;
  my %found;

  my $any = sub {
    my ($chunk, $flag) = @_;
    while ($chunk =~ /\x01(\d+)\x02/g) {
      return 1 if $literals->[$1]{$flag};
    }
    return 0;
  };

  # Two patterns that reach the same end are one hit.
  my $add = sub {
    my ($from, $to, $expression) = @_;
    $found{$to} //= [$from, $to, $expression];
  };

  while ($text =~ /($receiver\b(?:split\s*\(\s*separator|components\s*\(\s*separatedBy)\s*:\s*$wrapped($lit))/g) {
    my ($from, $to, $literal) = ($-[1], $+[1], $2);
    $add->($from, $to) if $any->($literal, "holds");
  }

  while ($text =~ /\b(hasPrefix|hasSuffix|contains|starts|firstIndex|lastIndex|range|firstRange|trimmingPrefix)\s*(?=\()/g) {
    my ($name, $from, $after) = ($1, $-[0], $+[0]);
    my $rest = substr($text, $after);
    next unless $rest =~ /\A$parens/;
    my $arguments = $1;
    my $to = $after + length $arguments;

    next if $name eq "starts" && $arguments !~ /\A\(\s*with\s*:/;
    next if $name =~ /Index|ange/ && $arguments !~ /\A\(\s*of\s*:/;

    # A closure's own tests are matched by themselves.
    (my $plain = $arguments) =~ s/$braces//g;
    next unless $any->($plain, "holds");

    if (substr($text, 0, $from) =~ /($receiver)\z/) { $from -= length $1; }
    $add->($from, $to);
  }

  while ($text =~ /($receiver\bappending\s*\(\s*$wrapped($lit)\s*\)+)/g) {
    my ($from, $to, $literal) = ($-[1], $+[1], $2);
    $add->($from, $to) if $any->($literal, "ends");
  }

  while ($text =~ /($receiver(?:first|last)\b[?!]?\s*[=!]=\s*$wrapped($lit))/g) {
    my ($from, $to, $literal) = ($-[1], $+[1], $2);
    $add->($from, $to) if $any->($literal, "alone");
  }
  while ($text =~ /(($lit)\s*[=!]=\s*$receiver(?:first|last)\b[?!]?)/g) {
    my ($from, $to, $literal) = ($-[1], $+[1], $2);
    $add->($from, $to) if $any->($literal, "alone");
  }

  # A closure's numbered arguments, or the ones it names, compared with a slash.
  my $compares = sub {
    my ($chunk, $offset, $argument) = @_;

    while ($chunk =~ /((?<![\w.\$])$argument$member\s*[=!]=\s*$wrapped($lit))/g) {
      my ($from, $to, $literal) = ($-[1], $+[1], $2);
      $add->($offset + $from, $offset + $to) if $any->($literal, "alone");
    }
    while ($chunk =~ /(($lit)\s*[=!]=\s*$argument(?![\w])$member)/g) {
      my ($from, $to, $literal) = ($-[1], $+[1], $2);
      $add->($offset + $from, $offset + $to) if $any->($literal, "alone");
    }
  };

  $compares->($text, 0, qr/\$\d/);

  my @openings;
  push @openings, $-[0] while $text =~ /\{/g;

  for my $open (@openings) {
    pos($text) = $open;
    next unless $text =~ /\G\{\s*(?:\[[^\[\]]*\]\s*)?(?:\(((?:[^()]|\([^()]*\))*)\)(?:\s*(?:async|throws)\b)*(?:\s*->\s*[^{}\n]+?)?|([A-Za-z_]\w*(?:\s*,\s*[A-Za-z_]\w*)*)(?:\s*->\s*[^{}\n]+?)?)\s+in\b/gc;

    my $list = $1 // $2;
    pos($text) = $open;
    next unless $text =~ /\G$braces/gc;
    my $body = $1;

    for my $parameter (split /,/, $list) {
      $parameter =~ s/:.*//s;
      my ($name) = $parameter =~ /(\w+)\s*\z/;

      $compares->($body, $open, qr/\Q$name\E/) if defined $name && $name ne "_";
    }
  }

  # The searches above moved it, and the ones below start at the top.
  pos($text) = 0;

  while ($text =~ /((?:$receiver[\w\$\)\]]+[ \t]*)?\+=?\s*($lit))(?!\s*\+)/g) {
    my ($from, $to, $literal) = ($-[1], $+[1], $2);
    $add->($from, $to) if $any->($literal, "ends");
  }

  # A literal with a slash at its edge that is bound to a name, or listed in a collection.
  my $binding = qr/(?<![=!<>+\-*\/&|^%])=(?!=)/;
  my $named = qr/([\w\$]+(?:\.[\w\$]+)*)[?!]?(?:\s*:(?!:)\s*[^=\n{}()]+?)?\s*$binding\s*/;
  my @brackets;

  while ($text =~ /([\[\](){}])|\x01(\d+)\x02/g) {
    my ($bracket, $index, $from, $to) = ($1, $2, $-[0], $+[0]);

    if (defined $bracket) {
      if ($bracket =~ /[\[({]/) {
        push @brackets, [$bracket, $from];
      } else {
        pop @brackets;
      }
      next;
    }

    next unless $literals->[$index]{edge};

    my $before = substr($text, 0, $from);
    next if $before =~ /[=!]=\s*\z/;
    next if substr($text, $to, 40) =~ /\A\s*(?:\+|[=!]=|\.\s*contains\b)/;

    my $top = @brackets ? $brackets[-1] : undef;

    # A bracket after a name or a closing bracket is a subscript, not a collection.
    if ($top && $top->[0] eq "[" && $before =~ /[\[,:]\s*\z/
        && substr($text, 0, $top->[1]) !~ /(?:(?<!\breturn)(?<!\bin)[\w\$]|[)\]?!])\z/) {
      my $name = substr($text, 0, $top->[1]) =~ /$named\z/ ? "$1 = " : "";

      $add->($from, $to, "$name\[\x01$index\x02]");
    } elsif ($before =~ /$named\z/) {
      $add->($from, $to, "$1 = \x01$index\x02");
    } elsif ($before =~ /$binding\s*\z/) {
      $add->($from, $to, "= \x01$index\x02");
    } elsif ($before =~ /(?:\?\?|[\s)][?:])\s*\z/) {
      # A fallback or a branch of a value that the line binds.
      my ($line) = $before =~ /([^\n]*)\z/;

      $add->($from, $to, "$1 = ... \x01$index\x02") if $line =~ /$named(?!.*$named)/;
    }
  }

  while ($text =~ /($lit)/g) {
    my ($from, $to, $literal) = ($-[1], $+[1], $1);
    $add->($from, $to) if $any->($literal, "joined");
  }

  return map { $found{$_} } sort { $a <=> $b } keys %found;
}

# True when the expression holds the needle where no name or dot runs into it, so an exemption of
# `path.hasPrefix` does not cover `url.path.hasPrefix`.
sub holds {
  my ($expression, $needle) = @_;
  my $at = -1;

  while (($at = index($expression, $needle, $at + 1)) >= 0) {
    return 1 if $at == 0 || substr($expression, $at - 1, 1) !~ /[\w.]/;
  }

  return 0;
}

my @exemptions;
my $failed = 0;

sub fail {
  print "error: @_\n";
  $failed = 1;
}

for my $line (grep { length } split /\n/, $ENV{EXEMPTIONS_TEXT} // "") {
  my ($path, $needle, $count, $reason) = split /\|/, $line, 4;

  if (!defined $reason || $reason !~ /\S/) {
    fail("the exemption of $needle in $path gives no reason");
    next;
  }
  if ($needle !~ m{"[^"]*/|/[^"]*"}) {
    fail("the exemption of $needle in $path names no expression with a slash");
    next;
  }
  push @exemptions, { path => $path, needle => $needle, count => $count, found => 0 };
}

while (my $relative = <STDIN>) {
  chomp $relative;
  next unless length $relative;
  open(my $in, "<", "$root/$relative") or die "the scan failed: cannot read $relative: $!\n";
  local $/;
  my $src = <$in>;
  close $in;
  local $/ = "\n";

  my ($text, $literals, $open) = blank($src);

  if (defined $open) {
    fail("$relative: ends inside an unclosed $open, so the rest of it was not scanned. The scanner "
        . "in scripts/check-path-names.sh misread it; fix the scanner, not the file.");
    next;
  }

  HIT: for my $hit (find_hits($text, $literals)) {
    my ($from, $to, $expression) = @$hit;

    if (!defined $expression) {
      $expression = substr($text, $from, $to - $from);

      # A receiver the pattern could not read still leaves its dot, so no needle takes it for bare.
      $expression = ".$expression" if substr($text, 0, $from) =~ /\.\s*\z/;
    }

    $expression =~ s/\x01(\d+)\x02/$literals->[$1]{source}/g;
    $expression =~ s/\s*\n\s*/ /g;

    for my $exemption (@exemptions) {
      next unless $exemption->{path} eq $relative;
      next unless holds($expression, $exemption->{needle});

      # A needle that two exemptions hold goes to the first one with a use left.
      next if $exemption->{found} >= $exemption->{count}
        && grep { $_ != $exemption && $_->{path} eq $relative
          && holds($expression, $_->{needle}) && $_->{found} < $_->{count} } @exemptions;

      $exemption->{found}++;
      next HIT;
    }

    my $line = 1 + (substr($text, 0, $from) =~ tr/\n//);
    fail("$relative:$line: $expression reads a slash by characters. Call PathNames for a path, or "
        . "exempt the expression in scripts/check-path-names.sh and say why it is not one.");
  }
}

for my $exemption (@exemptions) {
  next if $exemption->{found} == $exemption->{count};

  fail("$exemption->{path}: exempts $exemption->{count} of $exemption->{needle}, and found "
      . "$exemption->{found}. Update the exemption in scripts/check-path-names.sh.");
}

exit $failed;
PERL

check_root() {
  local root="$1" dir found files="" got=0

  for dir in App Helpers "$SOURCES"; do
    # find fails on a folder that is not there.
    if ! found="$(cd "$root" && find "$dir" -type f -name '*.swift' \
      -not -path "$SOURCES/PathNames/*" -not -path '*/.build/*' | sort)"; then
      echo "error: the scan of $dir failed." >&2
      return 1
    fi

    files+="$found"$'\n'
  done

  EXEMPTIONS_TEXT="$(printf '%s\n' ${EXEMPTIONS[@]+"${EXEMPTIONS[@]}"})" \
    perl -e "$SCANNER" "$root" <<<"${files%$'\n'}" >&2 || got=$?

  # The scanner exits 1 when it has reported what it found.
  if [ "$got" -gt 1 ]; then
    echo "error: the scan of the Swift files failed: perl exited $got" >&2
  fi

  return "$got"
}

# Each case writes a scratch tree, runs the check on it, and compares the outcome.
scratch=""

self_test() {
  scratch="$(mktemp -d "${TMPDIR:-/tmp}/check-path-names.XXXXXX")"
  trap 'rm -rf "$scratch"' EXIT

  local failures=0 case_dir="$scratch/case"
  local file="$SOURCES/Other/A.swift"
  # shellcheck source=scripts/self-test-lib.sh
  . "$(dirname "${BASH_SOURCE[0]}")/self-test-lib.sh"

  reset() {
    rm -rf "$case_dir"
    mkdir -p "$case_dir/App" "$case_dir/Helpers/Tool" "$case_dir/$SOURCES/Other" \
      "$case_dir/$SOURCES/PathNames" "$case_dir/$PACKAGE/Tests/OtherTests"
    printf 'let x = 1\n' >"$case_dir/$file"
    EXEMPTIONS=()
  }

  # expect NAME accept|reject [TEXT]. A reject must also report that text.
  expect() {
    local name="$1" want="$2" where="${3:-}" got=0 output

    output="$(check_root "$case_dir" 2>&1)" || got=$?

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

  local name code
  while IFS='^' read -r name code; do
    reset
    printf '%s\n' "$code" >"$case_dir/$file"
    expect "$name" reject "$file:1:"
  done <<'EOF'
a split^let a = path.split(separator: "/")
a split that keeps empty names^let a = path.split(separator: "/", omittingEmptySubsequences: false)
a split into components^let a = path.components(separatedBy: "/")
a prefix test^let a = path.hasPrefix("/")
a suffix test^let a = path.hasSuffix("/")
a contains test^let a = path.contains("/")
a starts test^let a = path.starts(with: "/")
a prefix with a slash in its middle^let a = path.hasPrefix("Library/Caches")
a contains test with a slash in its middle^let a = path.contains("a/b")
a first index^let a = path.firstIndex(of: "/")
a last index^let a = path.lastIndex(of: "/")
a range^let a = path.range(of: "/")
a trimmed prefix^let a = path.trimmingPrefix("/")
a literal that holds a slash at its edges^let a = path.hasPrefix("/dev/")
a joined argument^let a = path.hasPrefix(alias + "/")
an interpolated prefix in a test^let a = path.hasPrefix("\(folder)/")
an end read by character^let a = path.last == "/"
a start read by character^if path.first != "/" {}
a prefix put in a variable^let prefix = folder + "/"
a prefix built from a literal^let folderPrefix = "/usr/"
a prefix list^static let suffixes = ["/", "x"]
a join that ends in a slash^let start = folder + "/"
an appended slash^path += "/"
an interpolated folder^let start = "\(folder)/"
a closure that compares^let a = path.split { $0 == "/" }
a closure written the other way^let a = path.contains { "/" != $0 }
a test inside an interpolation^let a = "\(path.hasPrefix("/"))"
a closure with a named argument^let a = path.contains { c in c == "/" }
a closure with a long named argument^let a = path.split(whereSeparator: { character in character == "/" })
a closure with a typed argument^let a = path.filter { (ch: Character) -> Bool in ch != "/" }
a member of a numbered argument^let a = names.filter { $0.element == "/" }
a member of a named argument^let a = names.filter { pair in "/" == pair.element }
a second argument^let a = zip(x, y).filter { left, right in right == "/" }
a forced end^let a = path.last! == "/"
an optional start^let a = path.first? == "/"
a prefix under any name^let root = "/dev/"
a variable prefix^var base: String = "/usr/"
an assignment^root = "/dev/"
a default argument^func f(root: String = "/dev/") {}
an array element^let roots = ["a", "/dev/"]
a set element^let roots: Set<String> = ["/tmp"]
a dictionary value^let roots = ["a": "/tmp"]
a fallback^let root = base ?? "/dev/"
a branch^let root = flag ? "/dev/" : "x"
a built split separator^let a = path.split(separator: .init("/"))
an appended folder^let a = folder.appending("/")
EOF

  reset
  printf 'let a = path == "/" || path != "/dev/"\nlet b = names.contains { n in n == other }\nlet c = f(path: "/x/")\n' \
    >"$case_dir/$file"
  expect "whole-string equality and a closure that compares no slash" accept

  reset
  printf 'let a = path.hasPrefix(\n  "/")\n' >"$case_dir/$file"
  expect "a test split across lines" reject "$file:1:"

  reset
  printf 'let a = #"x"#; let b = path.hasPrefix(#"/"#)\n' >"$case_dir/$file"
  expect "a raw literal" reject "$file:1:"

  reset
  printf 'let a = path.hasPrefix("/")\n' >"$case_dir/App/Hook.swift"
  expect "the app" reject "App/Hook.swift:1:"

  reset
  printf 'let a = path.hasPrefix("/")\n' >"$case_dir/Helpers/Tool/main.swift"
  expect "a helper" reject "Helpers/Tool/main.swift:1:"

  reset
  cat >"$case_dir/$file" <<'EOF'
let a = path == "/" || path != "/dev"
let b = folder + "/" + name
let c = "/" + names.joined(separator: "/")
let d = "\(folder)/\(name)"
let e = bytes.split(separator: UInt8(ascii: "/"))
let f = path.utf8.starts(with: "/dev/".utf8)
let g = bytes.first == UInt8(ascii: "/")
let h = "/?#".contains($0)
let i = formats.contains(format)
// path.hasPrefix("/") and folder + "/"
/* path.split(separator: "/") */
let script = """
  if (path.startsWith("/")) { return folder + "/" }
  """
let prefix = "uniterm-"
prefix += prefix.isEmpty ? name : "/" + name
let j = "/" + name
let k = [folder + "/" + name, "/" + names.joined(separator: "/")]
let l = ["\(folder)/\(name)", "a/b"]
let m = table["/x/"]
let n = [UInt8(ascii: "/"): "/".utf8]
EOF
  expect "equality, joins, byte forms, comments, and multi-line strings" accept

  reset
  printf 'let a = path.hasPrefix("/")\n' >"$case_dir/$SOURCES/PathNames/PathNames.swift"
  printf 'let a = path.hasPrefix("/")\n' >"$case_dir/$PACKAGE/Tests/OtherTests/T.swift"
  expect "the helper and the tests" accept

  reset
  printf 'let open = "abc\nlet a = 1\n' >"$case_dir/$file"
  expect "a file that ends inside a string" reject "ends inside an unclosed string"

  reset
  printf '/* open\n' >"$case_dir/$file"
  expect "a file that ends inside a block comment" reject "ends inside an unclosed block comment"

  reset
  printf 'let a = cookie.hasPrefix("/")\n' >"$case_dir/$file"
  EXEMPTIONS=("$file|cookie.hasPrefix(\"/\")|1|a cookie path")
  expect "an exempt expression" accept

  reset
  printf 'let a = cookie.hasPrefix("/")\nlet b = path.hasPrefix("/")\n' >"$case_dir/$file"
  EXEMPTIONS=("$file|cookie.hasPrefix(\"/\")|1|a cookie path")
  expect "a path test beside an exempt one" reject "$file:2:"

  reset
  EXEMPTIONS=("$file|cookie.hasPrefix(\"/\")|1|a cookie path")
  expect "an exemption that matches nothing" reject "and found 0"

  reset
  printf 'let a = cookie.hasPrefix("/")\nlet b = cookie.hasPrefix("/")\n' >"$case_dir/$file"
  EXEMPTIONS=("$file|cookie.hasPrefix(\"/\")|1|a cookie path")
  expect "a second use beyond the count" reject "and found 2"

  reset
  printf 'let a = url.path.hasPrefix("/")\n' >"$case_dir/$file"
  EXEMPTIONS=("$file|path.hasPrefix(\"/\")|1|a cookie path")
  expect "a longer receiver than the exempt one" reject "$file:1:"

  reset
  printf 'let types = ["image/", "audio/"]\n' >"$case_dir/$file"
  EXEMPTIONS=("$file|types = [\"image/\"]|1|a MIME type" "$file|types = [\"audio/\"]|1|a MIME type")
  expect "each element of a list exempt" accept

  reset
  printf 'let types = ["image/", "audio/", "/etc/"]\n' >"$case_dir/$file"
  EXEMPTIONS=("$file|types = [\"image/\"]|1|a MIME type" "$file|types = [\"audio/\"]|1|a MIME type")
  expect "an element added to an exempt list" reject 'types = ["/etc/"]'

  reset
  rm "$case_dir/$file"
  local empty
  empty="$(check_root "$case_dir" 2>&1)" || empty="failed: $empty"

  if [ -n "$empty" ]; then
    echo "self-test: a tree with no Swift file printed: $empty" >&2
    failures=1
  fi

  reset
  printf 'let a = cookie.hasPrefix("/")\n' >"$case_dir/$file"
  EXEMPTIONS=("$file|cookie.hasPrefix(\"/\")|1|")
  expect "an exemption with no reason" reject "gives no reason"

  reset
  EXEMPTIONS=("$file|cookie|1|a cookie path")
  expect "an exemption that names no expression" reject "names no expression"

  reset
  expect_each_scan_checked "$scratch" "find sort perl" "$BASH" "${BASH_SOURCE[0]}" --no-exemptions \
    "$case_dir" || failures=1

  reset
  rm -rf "$case_dir/Helpers"
  expect "a source folder that is gone" reject "the scan of Helpers failed"

  # CI's runners have macOS's bash 3.2, so a large tree is scanned under that bash, whichever bash
  # runs the self-test.
  if [ -x /bin/bash ]; then
    reset

    for i in $(seq 1 600); do
      printf 'let x = 1\n' >"$case_dir/App/F$i.swift"
    done

    printf 'let a = path.hasPrefix("/")\n' >"$case_dir/App/Z.swift"

    local output got=0
    output="$(/bin/bash "${BASH_SOURCE[0]}" --no-exemptions "$case_dir" 2>&1)" || got=$?

    if [ "$got" = "0" ] || [[ "$output" != *"App/Z.swift:1:"* ]]; then
      echo "self-test: /bin/bash could not scan a tree of 600 files: $output" >&2
      failures=1
    fi
  fi

  if [ "$failures" = "0" ]; then
    echo "The path name check rejects and accepts the cases it should."
  fi

  return "$failures"
}

if [ "${1:-}" = "--self-test" ]; then
  self_test
  exit $?
fi

if [ "${1:-}" = "--no-exemptions" ]; then
  EXEMPTIONS=()
  shift
fi

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"

if check_root "$ROOT"; then
  echo "Swift code splits and tests paths at the slash byte."
else
  exit 1
fi
