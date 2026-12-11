#!/usr/bin/env bash
#
# Keeps a local UI run from crashing the user's other apps.
#
#   ui-run-daemon-guard.sh check            before a run: exits 3 and names the apps at risk
#   ui-run-daemon-guard.sh record [start]   after a run that began at epoch `start`
#
# Apple's XCTAutomationSupport gives an app one automation session for each testmanagerd that
# reaches it. Each session registers a handler for automation mode changes and never removes it.
# A second session frees the first, and the first one's handler then crashes the app when the
# run ends. So an app crashes when a run reaches it under a daemon other than the one that gave it
# its session. See spec/bugs/20261209-ui-test-run-crashed-finder-and-the-frontmost-app.md and
# spec/reports/20261210-ui-run-app-crash-cause.md.
#
# Two kinds of app are at risk:
#
# - When the next run will start a new daemon, every app already running at the last run's end.
# - Under any daemon, every app launched before the record's stale time. Such an app may hold a
#   session from a daemon that is gone, and no later run has reached it. A run that accepted the
#   risk, or the first guarded run on a machine, leaves such apps behind.
#
# The check names those apps, and the run starts only once they are reopened, or UI_NEW_DAEMON_OK=1
# accepts the risk. CI skips the guard. Every runner starts with a new daemon and new apps.
#
# Tests replace the machine's state with these variables:
#   UNITERM_UI_GUARD_STATE    the record file
#   UNITERM_UI_GUARD_DAEMONS  a file of running daemons, one "pid<TAB>start" per line
#   UNITERM_UI_GUARD_APPS     a file of running apps, one "launch-epoch<TAB>pid<TAB>name" per line
#   UNITERM_UI_GUARD_BOOT     the boot time, in epoch seconds
#   UNITERM_UI_GUARD_NOW      the current time, in epoch seconds

set -euo pipefail

state="${UNITERM_UI_GUARD_STATE:-$HOME/Library/Caches/dev.uniterm/ui-run-daemon}"

daemons() {
  if [[ -n "${UNITERM_UI_GUARD_DAEMONS:-}" ]]; then
    cat "$UNITERM_UI_GUARD_DAEMONS"
    return
  fi

  local pid
  for pid in $(pgrep -x testmanagerd || true); do
    printf '%s\t%s\n' "$pid" "$(ps -o lstart= -p "$pid" 2>/dev/null | sed 's/^ *//; s/ *$//')"
  done
}

# Regular apps, the kind with a Dock icon, and the menu bar agents a test drives by bundle ID.
# MenuBarUITests drives Control Center. NSWorkspace reads Launch Services, so it starts no automation
# session of its own.
apps() {
  if [[ -n "${UNITERM_UI_GUARD_APPS:-}" ]]; then
    cat "$UNITERM_UI_GUARD_APPS"
    return
  fi

  swift -e '
    import AppKit
    let driven: Set<String> = ["com.apple.controlcenter"]
    for app in NSWorkspace.shared.runningApplications
    where app.activationPolicy == .regular || driven.contains(app.bundleIdentifier ?? "") {
      // The start time the kernel keeps. An app launchd started at login, such as Control Center,
      // has no launch date. A process the kernel cannot read counts as older than any record.
      var info = kinfo_proc()
      var size = MemoryLayout<kinfo_proc>.stride
      var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, app.processIdentifier]
      let started = sysctl(&mib, 4, &info, &size, nil, 0) == 0 ? Int(info.kp_proc.p_starttime.tv_sec) : 0
      print("\(started)\t\(app.processIdentifier)\t\(app.localizedName ?? "?")")
    }
  '
}

boot_time() {
  if [[ -n "${UNITERM_UI_GUARD_BOOT:-}" ]]; then
    echo "$UNITERM_UI_GUARD_BOOT"
    return
  fi

  sysctl -n kern.boottime | sed -E 's/^\{ sec = ([0-9]+),.*/\1/'
}

now() {
  echo "${UNITERM_UI_GUARD_NOW:-$(date +%s)}"
}

# The record holds four lines: the daemon's pid, its start time, the last run's end, and the stale
# time, all times in epoch seconds. An empty pid means no daemon has served a recorded run. An
# empty stale time means no app may hold an older daemon's session.
read_record() {
  record_pid="" record_start="" record_end="" record_stale=""

  [[ -f "$state" ]] || return 1

  {
    IFS= read -r record_pid || true
    IFS= read -r record_start || true
    IFS= read -r record_end || true
    IFS= read -r record_stale || true
  } <"$state"

  [[ "$record_end" =~ ^[0-9]+$ ]]
}

recorded_daemon_runs() {
  [[ -n "$record_pid" ]] && daemons | grep -qxF "$(printf '%s\t%s' "$record_pid" "$record_start")"
}

check() {
  local bound=""

  if ! read_record; then
    # No record: the first guarded run on this machine. Any app open now may hold a session from a
    # daemon no record names. The first check writes a record whose end and stale time are now, so
    # an app reopened after it passes the next check, and the bound never moves past it.
    bound="$(now)"
    mkdir -p "$(dirname "$state")"
    printf '\n\n%s\n%s\n' "$bound" "$bound" >"$state.tmp"
    mv "$state.tmp" "$state"
  elif ((record_end < $(boot_time))); then
    # The recorded daemon ended with the last boot, and every app running now started after it.
    return 0
  elif recorded_daemon_runs; then
    bound="$record_stale"
  else
    bound="$record_end"
  fi

  if [[ -z "$bound" ]]; then
    return 0
  fi

  local at_risk
  at_risk="$(apps | awk -F '\t' -v bound="$bound" '$1 < bound { print "  " $3 " (pid " $2 ")" }')"

  if [[ -z "$at_risk" ]]; then
    return 0
  fi

  if [[ "${UI_NEW_DAEMON_OK:-}" == 1 ]]; then
    echo "warning: these apps may hold a session from an earlier testmanagerd, and may crash as" >&2
    echo "this UI run ends:" >&2
    echo "$at_risk" >&2
    return 0
  fi

  {
    echo "error: these apps may hold a session from an earlier testmanagerd, and may crash as this"
    echo "UI run ends:"
    echo "$at_risk"
    echo "Each was running during an earlier UI run, under a daemon this run will not use. Quit and"
    echo "reopen each one, or run again with UI_NEW_DAEMON_OK=1 to accept the risk. Finder reopens with"
    echo "killall Finder. See spec/bugs/20261209-ui-test-run-crashed-finder-and-the-frontmost-app.md."
  } >&2

  return 3
}

record() {
  local run_start="${1:-$(now)}" pid="" start="" stale="" line

  line="$(daemons | head -n 1)"

  if [[ -n "$line" ]]; then
    pid="${line%%$'\t'*}"
    start="${line#*$'\t'}"
  fi

  if ! read_record; then
    # Nothing says which daemons reached the apps that ran before this run.
    stale="$run_start"
  elif ((record_end < $(boot_time))); then
    stale=""
  elif [[ -z "$pid" ]]; then
    # No daemon runs now. Either this run never started one, or it ended with the run. Keep the
    # daemon the record names, so the next check sees it gone, and move the end forward to cover
    # every app this run could have reached.
    pid="$record_pid"
    start="$record_start"
    stale="$record_stale"
  elif [[ "$pid" == "$record_pid" && "$start" == "$record_start" ]]; then
    stale="$record_stale"
  else
    # A new daemon served this run. An app from before the last run's end that this run did not
    # reach still holds the earlier daemon's session.
    stale="$record_end"
  fi

  mkdir -p "$(dirname "$state")"
  printf '%s\n%s\n%s\n%s\n' "$pid" "$start" "$(now)" "$stale" >"$state.tmp"
  mv "$state.tmp" "$state"
}

if [[ -n "${CI:-}" || -n "${GITHUB_ACTIONS:-}" ]]; then
  exit 0
fi

case "${1:-}" in
  check) check ;;
  record) record "${2:-}" ;;
  *)
    echo "usage: $0 check|record" >&2
    exit 2
    ;;
esac
