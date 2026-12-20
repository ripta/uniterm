#!/usr/bin/env bash
#
# Runs the UI tests, given as an xcodebuild command: run-ui-tests.sh xcodebuild ... test
#
# UI tests drive the app through Launch Services and the Accessibility API. Without a GUI session
# the run cannot start. Without Accessibility permission it fails while enabling automation. This
# script names those causes instead of leaving a bare xcodebuild failure.

set -euo pipefail

# UI tests drive the one screen and keyboard. Two runs at once, from two sessions or worktrees, steal
# each other's focus and keys, so a run waits for the screen. The lock is per user, outside every
# checkout, so every worktree shares it.
lock="${UNITERM_UI_LOCK_FILE:-/tmp/uniterm-ui-tests-$(id -u).lock}"
holder="$lock.holder"

if [[ -z "${UNITERM_UI_LOCK_HELD:-}" ]]; then
  if ! lockf -ks -t 0 "$lock" true; then
    echo "Another UI test run holds the screen: $(cat "$holder" 2>/dev/null || echo "unknown run")." >&2
    echo "Waiting for it to finish." >&2
  fi

  UNITERM_UI_LOCK_HELD=1 exec lockf -k "$lock" "$0" "$@"
fi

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

log="$(mktemp "${TMPDIR:-/tmp}/uniterm-ui-tests.XXXXXX")"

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

  rm -f "$log" "$holder"
  exit "$status"
}

# Ctrl-C and SIGTERM exit through on_exit too, with the status a shell gives each signal.
trap on_exit EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

if "$@" 2>&1 | tee "$log"; then
  exit 0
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
