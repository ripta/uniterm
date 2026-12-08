#!/usr/bin/env bash
# Ends test processes that outlived the run that started them.
#
# SwiftPM runs xctest in a process group of its own, so a signal to the `swift test` or make group
# never reaches it. A healthy orphan dies on its next write to the closed pipe. A hung test writes
# nothing, so it stays until someone ends it. The package's test bundle links a guard that exits
# when its runner does, so this is the backstop for a bundle built without it.
#
# Three kinds of process qualify, each only with launchd as its parent:
#
# - xctest running a package test bundle under the given build directories.
# - perl running the exec test fixture under the given build directories. The app starts a driver in
#   a process group of its own, and a test process that dies with no teardown leaves it behind.
# - `login` whose command runs this checkout's app helper as `repl`. A REPL that a UI test left
#   suspended stays stopped, and a stopped `login` cannot act on its pty's hangup. `login` is
#   root-owned, so an ordinary user's signal is refused. The script then prints the pids and the
#   command to run with sudo, and still exits 0.
#
# A live test run in this checkout or any other is never touched. A plain `login` that starts a
# shell does not qualify, since nothing in its command line marks it as a test's.
#
# Usage: clean-test-processes.sh [--dry-run] <build directory>...
set -euo pipefail

# How long a process gets to act on SIGTERM before SIGKILL.
readonly grace_seconds=5

# The command that signals a `login`. A test replaces it to stand in for a refusal.
readonly signal_command="${CLEAN_TEST_PROCESSES_SIGNAL:-kill}"

dry_run=0
if [[ "${1:-}" == "--dry-run" ]]; then
  dry_run=1
  shift
fi

if [[ $# -eq 0 ]]; then
  echo "usage: $0 [--dry-run] <build directory>..." >&2
  exit 2
fi

# The checkout's path as a shell reports it and as the file system spells it. A launched command
# carries whichever spelling Xcode was given.
checkout_root="$(cd "$(dirname "$0")/.." && pwd)"
checkout_physical="$(cd "$(dirname "$0")/.." && pwd -P)"

# pgrep exits 1 when nothing matches, which is the ordinary case. The directories are compared as
# literal strings, since a path is not a safe regular expression and a pattern that went wrong
# would reach other checkouts' processes.
xctest_orphans() {
  local line command directory

  while read -r line; do
    command="${line#* }"

    for directory in "$@"; do
      if [[ "$command" == *" $directory/"*"PackageTests.xctest" ]]; then
        echo "${line%% *}"
        break
      fi
    done
  done < <(pgrep -P 1 -fl '/xctest ' || true)
}

driver_orphans() {
  local line command first directory

  while read -r line; do
    command="${line#* }"
    first="${command%% *}"

    [[ "$first" == perl || "$first" == */perl ]] || continue

    for directory in "$@"; do
      if [[ "$command" == *" $directory/"*"/UnitermKit_ExecTestSupport.bundle/Fixtures/driver.pl"* ]]; then
        echo "${line%% *}"
        break
      fi
    done
  done < <(pgrep -P 1 -fl 'Fixtures/driver\.pl' || true)
}

runs_repl_helper() {
  local command="$1" base prefix suffix

  # Words in a launch are single-quoted, so the helper's path may or may not sit in quotes.
  for base in "$checkout_root" "$checkout_physical"; do
    for prefix in " " "'"; do
      for suffix in "uniterm 'repl'" "uniterm' 'repl'"; do
        if [[ "$command" == *"$prefix$base/"*"/uniterm.app/Contents/Helpers/$suffix"* ]]; then
          return 0
        fi
      done
    done
  done

  return 1
}

repl_logins() {
  local line command first

  while read -r line; do
    command="${line#* }"
    first="${command%% *}"

    [[ "$first" == login || "$first" == */login ]] || continue

    if runs_repl_helper "$command"; then
      echo "${line%% *}"
    fi
  done < <(pgrep -P 1 -fl "Helpers/uniterm'? 'repl'" || true)
}

# The processes an ordinary user can end.
signalable() {
  xctest_orphans "$@"
  driver_orphans "$@"
}

pids="$(signalable "$@")"
logins="$(repl_logins)"

if [[ -z "$pids" && -z "$logins" ]]; then
  echo "no orphaned test processes"
  exit 0
fi

for pid in $pids; do
  echo "orphaned test process: $pid"
done

for pid in $logins; do
  echo "orphaned REPL login: $pid"
done

if [[ "$dry_run" -eq 1 ]]; then
  exit 0
fi

if [[ -n "$pids" ]]; then
  # A stopped process holds SIGTERM pending until it continues, so it continues first.
  #
  # shellcheck disable=SC2086
  kill -CONT $pids 2>/dev/null || true
  # shellcheck disable=SC2086
  kill -TERM $pids 2>/dev/null || true

  for _ in $(seq "$grace_seconds"); do
    sleep 1

    [[ -z "$(signalable "$@")" ]] && break
  done

  remaining="$(signalable "$@")"

  if [[ -n "$remaining" ]]; then
    echo "still running after ${grace_seconds}s, sending SIGKILL: $(echo "$remaining" | tr '\n' ' ')"

    # shellcheck disable=SC2086
    kill -KILL $remaining 2>/dev/null || true
  fi
fi

refused=()

for pid in $logins; do
  if "$signal_command" -CONT "$pid" 2>/dev/null && "$signal_command" -KILL "$pid" 2>/dev/null; then
    echo "ended REPL login: $pid"
  else
    refused+=("$pid")
  fi
done

if [[ ${#refused[@]} -gt 0 ]]; then
  echo "could not signal root-owned REPL login: ${refused[*]}"
  echo "end them with: sudo kill -CONT ${refused[*]} && sudo kill -KILL ${refused[*]}"
fi

echo "ended"
