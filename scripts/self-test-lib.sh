# shellcheck shell=bash
#
# Shared by the self-tests of the checks. It is sourced, never run.

# Fails unless the command fails, and says a scan failed, when any one call of a scan tool does.
#
# It runs the command once for each call of each tool, with that call exiting 2, until a run never
# reaches it. A stand-in that failed every call would stop at the first one, and so prove nothing
# about the calls after it.
#
# A check must not pipe one scan tool into itself. The two calls would start at once and take their
# numbers in either order, so one run of the loop could fail one call twice and the other never. Each
# call still takes its number by creating a file that must not exist yet, so two calls never share one.
#
# Arguments: a scratch folder, the tools as one list of words, then the command.
expect_each_scan_checked() {
  local scratch="$1" tools="$2"
  shift 2

  local tool real stubs call calls got output missed=0

  for tool in $tools; do
    real="$(command -v "$tool")"
    stubs="$scratch/broken-call-$tool"
    mkdir -p "$stubs"

    cat >"$stubs/$tool" <<SH
#!/bin/sh
set -C
n=1
while ! (: >"\$CALLS/\$n") 2>/dev/null; do n=\$((n + 1)); done
set +C
if [ "\$n" = "\$BROKEN_CALL" ]; then
  : >"$scratch/broke"
  exit 2
fi
exec "$real" "\$@"
SH
    chmod +x "$stubs/$tool"

    call=1
    while :; do
      calls="$stubs/run-$call"
      mkdir -p "$calls"
      rm -f "$scratch/broke"

      got=0
      output="$(CALLS="$calls" BROKEN_CALL="$call" PATH="$stubs:$PATH" "$@" 2>&1)" || got=$?

      [ -f "$scratch/broke" ] || break

      if [ "$got" = "0" ]; then
        echo "self-test: call $call of $tool failed, and the check passed" >&2
        missed=1
      elif [[ "$output" != *failed* ]]; then
        echo "self-test: call $call of $tool failed, and the check did not say so: $output" >&2
        missed=1
      fi

      call=$((call + 1))
    done

    if [ "$call" = "1" ]; then
      echo "self-test: the check never called $tool" >&2
      missed=1
    fi
  done

  return "$missed"
}

# Writes into a folder a grep that answers for a binary file as GNU grep 3.5 and later does.
#
# GNU grep takes a file with a NUL byte, or one that is not valid UTF-8, for binary. It then prints
# nothing on stdout for its lines, says "binary file matches" on stderr, and keeps its exit status.
# macOS's grep prints such lines, so a scan that reads what grep prints needs this stand-in to show
# it holds on CI's Linux runners. -a, -l, -L, -c, and -q answer as they do anyway.
#
# Arguments: the folder. Put it first on PATH.
gnu_like_grep() {
  local folder="$1"
  mkdir -p "$folder"

  printf '#!/bin/sh\nexec perl "%s" "%s" "$@"\n' "$folder/grep.pl" "$(command -v grep)" >"$folder/grep"
  chmod +x "$folder/grep"

  cat >"$folder/grep.pl" <<'PL'
use strict;
use warnings;
use Encode ();
use File::Find ();

my $real = shift;

for (@ARGV) {
  last if $_ eq "--";
  exec $real, @ARGV if /^-[^-]*[aclqL]/;
}

sub binary {
  my ($data) = @_;
  return 1 if $data =~ /\0/;
  return !eval { Encode::decode("UTF-8", $data, Encode::FB_CROAK()); 1 };
}

sub slurp {
  my ($handle) = @_;
  local $/;
  return <$handle> // "";
}

my @paths = grep { -e } @ARGV;
my ($input, $found) = ("", 0);

if (@paths) {
  File::Find::find({ no_chdir => 1, wanted => sub {
    return unless -f;
    open(my $handle, "<:raw", $_) or return;
    $found ||= binary(slurp($handle));
  } }, @paths);
} else {
  binmode STDIN;
  $input = slurp(\*STDIN);
  $found = binary($input);
}

open(STDOUT, ">", "/dev/null") if $found;

my $status;
if (@paths) {
  $status = system($real, @ARGV) >> 8;
} else {
  open(my $pipe, "|-", $real, @ARGV) or die "cannot run $real\n";
  print {$pipe} $input;
  close $pipe;
  $status = $? >> 8;
}

print STDERR "grep: binary file matches\n" if $found && $status == 0;
exit $status;
PL
}
