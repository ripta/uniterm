#!/usr/bin/env bash
#
# Runs the UI tests, given as an xcodebuild command: run-ui-tests.sh xcodebuild ... test
#
# UI tests drive the app through Launch Services and the Accessibility API. Without a GUI session
# the run cannot start. Without Accessibility permission it fails while enabling automation. This
# script names those causes instead of leaving a bare xcodebuild failure.
#
# The script owns the end of the run it starts. UNITERM_UI_DEADLINE names a time, in seconds since
# 1970, at which the run is ended and fails. A CI step sets it under its own timeout. That timeout
# ends only the step's shell, and the tests would run on under the steps that keep the log and the
# results. A SIGINT or a SIGTERM to this script ends the run the same way. With no deadline named,
# only a signal ends a run early.
#
# A build takes the same end: run-ui-tests.sh --build-only xcodebuild ... build-for-testing. A build
# drives nothing, so that mode takes no screen lock, needs no GUI session, and lists no reaches. It only
# ends the build at the deadline, or on a signal.
#
# The mode is an argument and not a variable, so nothing in the environment takes the lock and the list
# of reaches away from a test run.

set -euo pipefail

build_only=""
what="run"

if [[ "${1:-}" == --build-only ]]; then
  build_only=1
  what="build"
  shift
fi

# UI tests drive the one screen and keyboard. Two runs at once, from two sessions or worktrees, steal
# each other's focus and keys, so a run waits for the screen. The lock is per user, outside every
# checkout, so every worktree shares it.
lock="${UNITERM_UI_LOCK_FILE:-/tmp/uniterm-ui-tests-$(id -u).lock}"
holder="$lock.holder"

if [[ -z "$build_only" && -z "${UNITERM_UI_LOCK_HELD:-}" ]]; then
  if ! lockf -ks -t 0 "$lock" true; then
    echo "Another UI test run holds the screen: $(cat "$holder" 2>/dev/null || echo "unknown run")." >&2
    echo "Waiting for it to finish." >&2
  fi

  UNITERM_UI_LOCK_HELD=1 exec lockf -k "$lock" "$0" "$@"
fi

deadline="${UNITERM_UI_DEADLINE:-}"
if [[ -n "$deadline" && ! "$deadline" =~ ^[1-9][0-9]*$ ]]; then
  echo "error: UNITERM_UI_DEADLINE is \"$deadline\", and must be a time in seconds since 1970." >&2
  exit 64
fi

# How long a test command may outlive the signal that ends it.
grace="${UNITERM_UI_RUN_GRACE:-20}"

if [[ -z "$build_only" ]]; then
  printf 'pid %s, started %s, in %s\n' "$$" "$(date '+%H:%M:%S')" "$PWD" >"$holder"

  if ! swift -e 'import CoreGraphics; exit(CGSessionCopyCurrentDictionary() == nil ? 1 : 0)' 2>/dev/null; then
    echo "error: UI tests need a logged-in GUI session, and this shell has none." >&2
    echo "Run make test-app from Terminal on the desktop." >&2
    exit 1
  fi

  # The after-run list and the record of reached apps both tell the build's own processes by this path.
  if [[ -z "${UNITERM_UI_PRODUCTS:-}" ]]; then
    echo "error: UNITERM_UI_PRODUCTS does not name the build products, so this run's reaches would be unknown." >&2
    echo "Run the UI tests through make, which sets it." >&2
    rm -f "$holder"
    exit 1
  fi

  # Record the start time for log collection. The timestamp is taken after the lock, so another
  # run's lines never fall in the window.
  start_time=$(date +%s)

  # The record of apps outside the build that runs reached, per user and shared by every worktree,
  # like the screen lock. It lives outside /tmp, which the system purges nightly. make test-ci points
  # it at a scratch folder.
  record="${UNITERM_UI_RECORD_DIR:-$HOME/.local/state/uniterm/ui-run-record}"
  record_script="$(dirname "$0")/ui-run-record.py"

  # The start warns about each app an earlier daemon reached that still runs, since this run could
  # crash it as the run ends. The run goes on. The start also records the reaches of any run that ended
  # before its exit trap could.
  #
  # The record never stops a run or changes its result. When it cannot be used, the run goes on with no
  # marker, and the exit trap records nothing.
  if ! marker="$(python3 "$record_script" start --record "$record" --products "$UNITERM_UI_PRODUCTS" --since "$start_time")"; then
    echo "warning: this run goes on, and the apps it reaches are not recorded." >&2
    marker=""
  fi

  # Write the start time to a file for CI to pick up if the test step times out.
  if [[ -n "${UNITERM_UI_KEPT_LOG:-}" ]]; then
    kept_dir="$(dirname "$UNITERM_UI_KEPT_LOG")"
    start_time_file="$kept_dir/ui-test-start-time.txt"
    mkdir -p "$kept_dir"
    echo "$start_time" >"$start_time_file"

    # An earlier run's list must never pass for this run's, when this run's list cannot be read.
    rm -f "$kept_dir/ui-run-reaches.json"
  fi
fi

log="$(mktemp "${TMPDIR:-/tmp}/uniterm-ui-tests.XXXXXX")"
pipe="$log.pipe"
family="$log.family"
run=""
reader=""

# After every run, passing, failing, or interrupted, list each process outside the build that the
# run opened an automation session into. Under a later testmanagerd, the next run that reaches such a
# process crashes it as that run ends. See CLAUDE.md "UI Runs and Other Apps".
#
# The list goes to stderr, since a caller may capture stdout, as test-app-shard does for its class
# list. A list that cannot be read fails the run, even one whose tests passed, so a silent step never
# passes for an empty list.
list_reaches() {
  local args=(--products "$UNITERM_UI_PRODUCTS" --since "$start_time")
  if [[ -n "${kept_dir:-}" ]]; then
    args+=(--json "$kept_dir/ui-run-reaches.json")
  fi

  python3 "$(dirname "$0")/ui-run-reaches.py" "${args[@]}" >&2
}

on_exit() {
  local status=$?

  # A second Ctrl-C during the list must not skip the cleanup below.
  trap - EXIT
  trap '' INT TERM

  if [[ -z "$build_only" ]]; then
    if ! list_reaches; then
      echo "error: the after-run list of reached processes failed, so this run fails." >&2
      if [[ "$status" -eq 0 ]]; then
        status=1
      fi
    fi

    # A run whose reaches are not recorded leaves its marker, and the next run's start reads its window.
    if [[ -n "$marker" ]] && ! python3 "$record_script" finish --record "$record" --products "$UNITERM_UI_PRODUCTS" \
      --since "$start_time" --marker "$marker" >&2; then
      echo "warning: this run's reaches could not be written to the record of reached apps." >&2
    fi

    rm -f "$holder"
  fi

  # A stop leaves before the reader has seen the pipe's end, and a process that still holds the pipe
  # would keep the reader for good.
  if [[ -n "$reader" ]]; then
    kill "$reader" 2>/dev/null || true
  fi

  rm -f "$log" "$pipe" "$family"
  exit "$status"
}

descendants() {
  local child

  for child in $(pgrep -P "$1" 2>/dev/null); do
    echo "$child"
    descendants "$child"
  done
}

# Prints when a process started, with its spacing evened out. The fixtures replace `ps` on the path
# with the record's process table, so this names the system's own.
started_at() {
  local started

  started="$(/bin/ps -o lstart= -p "$1" 2>/dev/null)" || return 0
  # shellcheck disable=SC2086
  echo $started
}

# Ends the test command, and every process that was under it. A process the command started can
# outlive it with launchd as its parent, and would go on driving the screen. Its start time must
# still match, so a later process that took the pid is left alone.
end_run() {
  local child started waited=0

  [[ -n "$run" ]] && kill -0 "$run" 2>/dev/null || return 0

  : >"$family"
  for child in $(descendants "$run"); do
    echo "$child $(started_at "$child")" >>"$family"
  done

  echo "run-ui-tests: ending the test $what, pid $run" >&2
  kill -TERM "$run" 2>/dev/null || true

  while kill -0 "$run" 2>/dev/null && ((waited < grace * 5)); do
    sleep 0.2
    waited=$((waited + 1))
  done

  if kill -0 "$run" 2>/dev/null; then
    echo "run-ui-tests: the test $what outlived the signal by $grace s, so it is killed" >&2
    kill -KILL "$run" 2>/dev/null || true
  fi

  while read -r child started; do
    [[ -n "$started" && "$(started_at "$child")" == "$started" ]] || continue

    echo "run-ui-tests: ending process $child, which the test $what left behind" >&2
    kill -KILL "$child" 2>/dev/null || true
  done <"$family"

  # A build starts nothing from the products folder, and is given no such folder.
  if [[ -z "$build_only" ]]; then
    end_build_processes
  fi
}

# The system starts the UI test runner and the app under test, so neither is under the test command.
# Each is told by the products folder its executable runs from, the way the after-run list tells the
# build's own processes. Only a UI run starts anything from that folder.
end_build_processes() {
  local pid executable

  while read -r pid executable; do
    [[ "$executable" == "$UNITERM_UI_PRODUCTS"/* ]] || continue

    echo "run-ui-tests: ending process $pid, which runs from the build's products" >&2
    kill -TERM "$pid" 2>/dev/null || true
  done < <(/bin/ps -axo pid=,comm=)
}

# Ctrl-C and SIGTERM end the run, then exit through on_exit, with the status a shell gives each
# signal.
trap on_exit EXIT
trap 'end_run; exit 130' INT
trap 'end_run; exit 143' TERM

# The command runs in the background, and the script waits on it. A shell holds a signal until its
# foreground command ends, so a command in the foreground would run on after a SIGTERM to this script.
#
# The command's output goes through a named pipe to `tee`, so `$!` is the command itself and not a
# pipeline's last member. The command keeps this script's standard input.
mkfifo "$pipe"
tee "$log" <"$pipe" &
reader=$!

reached_deadline=""

if [[ -n "$deadline" ]] && (($(date +%s) >= deadline)); then
  reached_deadline=1
  : >"$pipe"
  status=1
else
  "$@" <&0 >"$pipe" 2>&1 &
  run=$!

  while kill -0 "$run" 2>/dev/null; do
    if [[ -n "$deadline" ]] && (($(date +%s) >= deadline)); then
      reached_deadline=1
      end_run
      break
    fi

    sleep 0.5
  done

  status=0
  wait "$run" || status=$?
fi

# A process the command left behind can hold the pipe open. The reader then never sees the pipe's
# end, so it gets a moment to drain and is then ended.
waited=0

while kill -0 "$reader" 2>/dev/null && ((waited < 50)); do
  sleep 0.2
  waited=$((waited + 1))
done

# A reader that ended by itself and failed lost some of the output, so a passing run fails. Only a
# reader that is still there is ended here, and its status says nothing.
#
# bash 3.2 prints a "Terminated" notice when it reaps a killed job before `wait` runs. The notice goes
# to the stream that is open at that moment, so the kill and the wait share one redirection.
if kill -0 "$reader" 2>/dev/null; then
  {
    kill "$reader" || true
    wait "$reader" || true
  } 2>/dev/null
elif ! wait "$reader"; then
  echo "error: the run's output could not be written in full, so this run fails." >&2
  if [[ "$status" -eq 0 ]]; then
    status=1
  fi
fi
reader=""

if [[ "$status" -eq 0 && -z "$reached_deadline" ]]; then
  exit 0
fi

if [[ -n "$reached_deadline" ]]; then
  deadline_time="$(date -r "$deadline" '+%H:%M:%S' 2>/dev/null || echo "$deadline")"
  echo "error: the UI test $what reached its deadline, $deadline_time, so it was ended and fails." >&2
fi

# Only a test run has a permission to name and a log to keep.
if [[ -n "$build_only" ]]; then
  exit 1
fi

# A cancel or a timeout comes from the Touch ID prompt for Automation Mode, not from a missing
# permission. Both can also carry the general wording below, so they are checked first.
if grep -qi 'authentication canceled' "$log"; then
  echo "error: the Touch ID prompt was declined, so the UI tests could not start. Run again when the screen" >&2
  echo "is free, and approve the prompt." >&2
elif grep -qi 'timed out while enabling automation mode' "$log"; then
  echo "error: the Touch ID prompt was not answered in time, so the UI tests could not start. Run again, and" >&2
  echo "approve the prompt within 60 seconds." >&2
elif grep -qiE 'automation mode|not authorized|failed to initialize for UI testing|timed out while loading accessibility' "$log"; then
  echo "error: the UI tests could not drive the app. Grant Accessibility permission to Xcode and to the" >&2
  echo "terminal running make, in System Settings > Privacy & Security > Accessibility. Then run again." >&2
fi

# After a failed run, keep the testmanagerd log and the runner's own marks from the run's window.
if [[ -n "${UNITERM_UI_KEPT_LOG:-}" ]]; then
  "$(dirname "$0")/collect-ui-test-log.sh" "$start_time" "$UNITERM_UI_KEPT_LOG"
fi

exit 1
