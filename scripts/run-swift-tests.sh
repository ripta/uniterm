#!/usr/bin/env bash
#
# Runs a `swift test` command with a time limit on each test.
#
# Usage:
#   scripts/run-swift-tests.sh SECONDS command [argument ...]
#
# XCTest's standard output is block-buffered when it goes to a pipe, so a run that is cut short
# loses its last lines, and the log names the wrong test. NSUnbufferedIO makes it write each line
# as it goes.
#
# The script passes standard output through and notes which test is running. A test that runs past
# SECONDS is named, its evidence is captured and printed, and each test process is then aborted.
# The command then fails with the abort's signal. A command that is still running after the abort
# is ended too, so a stuck run always ends in bounded time. Standard error is left alone.
#
# The abort reaches the test process alone. Every process that was under it at the abort is ended
# once the command is gone, so a hung test's helpers do not outlive the run.
#
# The evidence is a sample of each test process, its dispatch thread counts through the run, the
# load, the display and session state, the processes that could contend with the run, every process,
# and the animation objects each test process holds. RUN_SWIFT_TESTS_KEEP names a folder that keeps
# it as hang-DATE-TIME-PID.txt, with only the newest RUN_SWIFT_TESTS_KEEP_COUNT files. With no
# folder named, the evidence is only printed.
#
# No capture step can change how the run ends. A step that fails or runs long is noted in the
# evidence, and the abort follows either way.
#
# The limit should stay above the longest wait a failing test makes, so a failing test still
# reports its own assertion.

set -euo pipefail

usage() {
  echo "usage: $0 SECONDS command [argument ...]" >&2
  exit 64
}

[[ $# -ge 2 && "$1" =~ ^[1-9][0-9]*$ ]] || usage

limit="$1"
shift

command_line="$*"

# How often the watcher looks, and how long a command may outlive the abort.
poll="${RUN_SWIFT_TESTS_POLL:-5}"
grace="${RUN_SWIFT_TESTS_GRACE:-30}"

keep="${RUN_SWIFT_TESTS_KEEP:-}"
keep_count="${RUN_SWIFT_TESTS_KEEP_COUNT:-10}"

scratch="$(mktemp -d "${TMPDIR:-/tmp}/run-swift-tests.XXXXXX")"

# Only the script's own process removes the scratch folder. bash 3.2 runs this EXIT trap in a
# background job that is signaled before it has finished starting, and the watcher is signaled that
# early when the command ends at once. The job's $$ is still the script's pid, but the parent of a
# process it execs is the job itself. bash 3.2 has no $BASHPID.
remove_scratch() {
  [[ "$(exec /bin/sh -c 'echo "$PPID"')" == "$$" ]] || return 0
  rm -rf "$scratch"
}
trap remove_scratch EXIT

state="$scratch/running"
pipe="$scratch/output"
threads="$scratch/threads"
kept="$scratch/kept"
family="$scratch/family"
capture="$scratch/capture.txt"
mkfifo "$pipe"
: >"$state"
: >"$threads"
: >"$family"

note() {
  echo "run-swift-tests: $*" >&2
}

descendants() {
  local child

  for child in $(pgrep -P "$1" 2>/dev/null); do
    echo "$child"
    descendants "$child"
  done
}

test_processes() {
  local pid

  for pid in $(descendants "$runner"); do
    case "$(ps -o comm= -p "$pid" 2>/dev/null)" in
      *xctest*) echo "$pid" ;;
    esac
  done
}

# Prints when a process started, with its spacing evened out.
started_at() {
  local started

  started="$(ps -o lstart= -p "$1" 2>/dev/null)" || return 0
  # shellcheck disable=SC2086
  echo $started
}

# The abort signals the test process alone, so a helper the hung test started would outlive it with
# launchd as its parent. Each process that was under an aborted test process is ended here. Its start
# time must still match, so a later process that took the pid is left alone.
end_family() {
  local child started

  while read -r child started; do
    [[ -n "$started" && "$(started_at "$child")" == "$started" ]] || continue

    note "ending process $child, which the aborted test process left behind"
    kill -KILL "$child" 2>/dev/null || true
  done <"$family"
}

# A test process whose dispatch threads all block cannot run the next test's work, and the test that
# stalls is rarely the one that blocked them. One line per poll shows which tests the count rose in.
log_threads() {
  local name="$1" pid counts

  for pid in $(test_processes); do
    counts="$(ps -o wq=,wqb=,wqr=,wql= -p "$pid" 2>/dev/null)" || continue
    echo "$(date +%H:%M:%S) $pid $counts ${name:-none}" >>"$threads"
  done
}

# Runs one capture step into the evidence, for at most the given seconds.
record() {
  local title="$1" seconds="$2" step ticks=0
  shift 2

  printf '\n== %s\n' "$title" >>"$capture"

  "$@" >>"$capture" 2>&1 &
  step=$!

  while kill -0 "$step" 2>/dev/null && ((ticks < seconds * 5)); do
    sleep 0.2
    ticks=$((ticks + 1))
  done

  if kill -0 "$step" 2>/dev/null; then
    {
      kill -KILL "$step" || true
      wait "$step" || true
    } 2>/dev/null

    echo "(this step was stopped after $seconds s)" >>"$capture"
    return 0
  fi

  wait "$step" 2>/dev/null || echo "(this step failed with status $?)" >>"$capture"
}

sample_process() {
  /usr/bin/sample "$1" 3 -file "$scratch/sample-$1.txt" || true
  cat "$scratch/sample-$1.txt"
}

thread_log() {
  echo "time pid threads blocked running limit test"
  cat "$threads"
}

load() {
  uptime || true
  echo "processors: $(sysctl -n hw.ncpu)"
  memory_pressure -Q || true
}

# `pmset -g systemstate` lists Graphics among the capabilities while the display has power. The
# console's lock state is two keys of the registry's root entry, which prints about 90 KB whole.
display_and_session() {
  local line

  pmset -g systemstate || true
  pmset -g assertions || true

  /usr/sbin/ioreg -n Root -d 1 -w 0 | while IFS= read -r line; do
    case "$line" in
      *IOConsoleLocked*) echo "${line#"${line%%[![:space:]]*}"}" ;;
    esac

    case "$line" in
      *CGSSessionScreenIsLocked*) echo "CGSSessionScreenIsLocked is set" ;;
    esac
  done
}

contenders() {
  local line

  ps -axo pid,ppid,user,etime,%cpu,state,command | while IFS= read -r line; do
    case "$line" in
      *PID*PPID* | *xctest* | *swift-test* | *swift-build* | *swift-package* | *swift-frontend* | *xcodebuild* | \
        *XCTRunner* | *testmanagerd* | *uniterm* | *com.apple.WebKit* | *run-swift-tests* | *run-ui-tests* | \
        *caffeinate* | *lockf* | *WindowServer*)
        echo "${line:0:300}"
        ;;
    esac
  done
}

every_process() {
  ps -axo pid,ppid,pgid,stat,etime,command
}

# A dispatch thread that runs an animation names only NSAnimation in a sample. The class of the
# animation objects on the heap names what started them.
#
# The first lines of heap's output pass through, so a heap that could not read the process says so.
animation_objects() {
  local line count=0 found=0

  while IFS= read -r line; do
    count=$((count + 1))

    case "$line" in
      *Animation* | *DisplayLink*)
        echo "$line"
        found=1
        ;;
      *)
        ((count > 12)) || echo "$line"
        ;;
    esac
  done < <(/usr/bin/heap "$1" 2>&1)

  [[ $found == 1 ]] || echo "(heap listed no class named Animation or DisplayLink among $count lines)"
}

open_capture() {
  local wanted

  [[ -n "$keep" ]] || return 0

  wanted="$keep/hang-$(date +%Y%m%d-%H%M%S)-$$.txt"

  if mkdir -p "$keep" 2>/dev/null && : 2>/dev/null >"$wanted"; then
    capture="$wanted"
    echo "$capture" >"$kept"
    prune_captures || true
  else
    note "the evidence cannot be kept in $keep, so it is only printed"
  fi
}

prune_captures() {
  local files extra

  files=("$keep"/hang-*.txt)
  extra=$((${#files[@]} - keep_count))
  ((extra > 0)) || return 0

  rm "${files[@]:0:extra}" 2>/dev/null || true
}

capture_evidence() {
  local name="$1" seconds="$2" pids="$3" pid

  open_capture

  {
    echo "A package test ran past its time limit."
    echo "test: $name"
    echo "ran: $seconds s, against a limit of $limit s"
    echo "at: $(date '+%Y-%m-%d %H:%M:%S %z')"
    echo "command: $command_line"
    echo "directory: $PWD"
    echo "system: $(uname -srm), macOS $(sw_vers -productVersion 2>/dev/null) $(sw_vers -buildVersion 2>/dev/null)"
    echo "test processes: ${pids:-none}"
  } >>"$capture"

  for pid in $pids; do
    note "sampling test process $pid"
    record "sample of test process $pid" 90 sample_process "$pid"
  done

  record "dispatch threads of each test process, one line per poll of $poll s" 5 thread_log
  record "load" 10 load
  record "display and session" 10 display_and_session
  record "processes that could contend" 10 contenders
  record "every process" 10 every_process

  for pid in $pids; do
    record "animation objects in test process $pid" 60 animation_objects "$pid"
  done
}

# Captures and prints the stuck test's evidence, aborts each test process, and ends the command if
# the abort does not.
abort_run() {
  local name="$1" seconds="$2" pid pids child waited=0

  note "$name has run for $seconds s, past the $limit s limit"

  pids="$(test_processes | tr '\n' ' ')" || pids=""
  capture_evidence "$name" "$seconds" "$pids" || note "the capture stopped early"
  cat "$capture" >&2 || true

  if [[ "$capture" == "$scratch"/* ]]; then
    note "RUN_SWIFT_TESTS_KEEP names no folder that can keep the evidence, so it is only printed above"
  else
    note "the evidence above is kept in $capture"
  fi

  for pid in $pids; do
    for child in $(descendants "$pid"); do
      echo "$child $(started_at "$child")" >>"$family"
    done

    note "aborting test process $pid"
    kill -ABRT "$pid" 2>/dev/null || true
  done

  [[ -n "${pids// /}" ]] || note "found no test process under $runner"

  while kill -0 "$runner" 2>/dev/null && ((waited < grace)); do
    sleep 1
    waited=$((waited + 1))
  done

  if kill -0 "$runner" 2>/dev/null; then
    note "the command outlived the abort by $grace s, so it is ended"
    kill -TERM "$runner" 2>/dev/null || true
    sleep 2
    kill -KILL "$runner" 2>/dev/null || true
  fi
}

watch_tests() {
  local started name now

  while sleep "$poll"; do
    started=""
    name=""
    read -r started name <"$state" || true
    log_threads "$name" 2>/dev/null || true

    [[ -n "$started" ]] || continue
    now="$(date +%s)"

    if ((now - started > limit)); then
      abort_run "$name" "$((now - started))"
      return
    fi
  done
}

# Each started test is written whole to a new file and moved into place, so the watcher never reads
# a line half written.
read_output() {
  local line name

  while IFS= read -r line; do
    printf '%s\n' "$line"

    case "$line" in
      "Test Case '"*"' started.")
        name="${line#"Test Case '"}"
        name="${name%"' started."}"
        printf '%s %s\n' "$(date +%s)" "$name" >"$state.next"
        mv "$state.next" "$state"
        ;;
      "Test Case '"*"' passed ("* | "Test Case '"*"' failed ("* | "Test Case '"*"' skipped ("*)
        : >"$state.next"
        mv "$state.next" "$state"
        ;;
    esac
  done <"$pipe"
}

read_output &
reader=$!

NSUnbufferedIO=YES "$@" >"$pipe" &
runner=$!

watch_tests &
watcher=$!

set +e
wait "$runner"
status=$?
set -e

# bash 3.2 prints a "Terminated" notice when it reaps a killed job before `wait` runs. The notice goes
# to the stream that is open at that moment, so the kill and the wait share one redirection.
{
  kill "$watcher" || true
  wait "$watcher" || true
} 2>/dev/null

end_family

# A process the command left behind can hold the output pipe open. The reader then never sees the
# pipe's end, so it gets a moment to drain and is then ended.
waited=0

while kill -0 "$reader" 2>/dev/null && ((waited < 10)); do
  sleep 1
  waited=$((waited + 1))
done

if kill -0 "$reader" 2>/dev/null; then
  note "a process the command left behind still holds its output, so the rest is dropped"
fi

{
  kill "$reader" || true
  wait "$reader" || true
} 2>/dev/null

if [[ -s "$kept" ]]; then
  note "a test ran past its limit, and its evidence is kept in $(cat "$kept")"
fi

exit "$status"
