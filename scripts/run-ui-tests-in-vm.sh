#!/usr/bin/env bash
#
# Runs a UI test target in this machine's Tart VM, on the checkout as it is now, uncommitted changes
# included.
#
# Usage: run-ui-tests-in-vm.sh <make target> [VARIABLE=value...]
#
# The one VM is kept and reused, so its build stays warm and no run makes another image. It is started
# for the run and shut down after it. A failure to start never falls back to the user's screen.
#
# The kept log and the list of reached processes land where a direct run leaves them, in
# .build/DerivedData-test. The result bundle and any crash reports land in .build/ui-test-vm, which
# each run replaces.

set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
vm="${UNITERM_UI_VM:-uniterm-ui}"
results="$root/.build/ui-test-vm"
export PATH="$PATH:/opt/homebrew/bin"

die() {
  echo "error: $*" >&2
  exit 1
}

command -v tart >/dev/null || die "UI tests are set to run in a VM, but Tart is not installed. Run make ui-test-setup."
tart get "$vm" >/dev/null 2>&1 || die "UI tests are set to run in a VM, but there is no VM named $vm. Run make ui-test-setup."

# Every checkout and worktree shares the one VM, so a second run waits for the first.
lock="/tmp/uniterm-ui-vm-$(id -u).lock"
if [[ -z "${UNITERM_UI_VM_LOCK_HELD:-}" ]]; then
  if ! lockf -ks -t 0 "$lock" true; then
    echo "Another UI test run is using the VM. Waiting for it to finish." >&2
  fi

  UNITERM_UI_VM_LOCK_HELD=1 exec lockf -k "$lock" "$0" "$@"
fi

if tart list --source local | grep -E "[[:space:]]$vm[[:space:]]" | grep -q running; then
  die "the VM $vm is already running, outside a test run. Shut it down, then run again."
fi

share="$(mktemp -d "${TMPDIR:-/tmp}/uniterm-ui-vm.XXXXXX")"
mkdir "$share/in" "$share/out"
vm_pid=""

shut_down() {
  local status=$?
  trap - EXIT
  trap '' INT TERM

  if [[ -n "$vm_pid" ]] && kill -0 "$vm_pid" 2>/dev/null; then
    tart exec "$vm" sudo /sbin/shutdown -h now >/dev/null 2>&1 || true

    local waited=0
    while kill -0 "$vm_pid" 2>/dev/null && [[ "$waited" -lt 60 ]]; do
      sleep 1
      waited=$((waited + 1))
    done

    if kill -0 "$vm_pid" 2>/dev/null; then
      tart stop "$vm" >/dev/null 2>&1 || true
    fi
  fi

  rm -rf "$share"
  exit "$status"
}

trap shut_down EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

# Reports the guest copied out are newer than this file.
run_marker="$share/run-start"
: >"$run_marker"

# Tracked files and new files that git does not ignore. A deleted file is still listed, so skip it.
git -C "$root" ls-files -coz --exclude-standard | while IFS= read -r -d '' path; do
  if [[ -e "$root/$path" || -L "$root/$path" ]]; then
    printf '%s\0' "$path"
  fi
done >"$share/files"
COPYFILE_DISABLE=1 tar -C "$root" --no-xattrs -cf "$share/in/source.tar" --null -T "$share/files"
cp "$root/scripts/ui-test-vm-guest.sh" "$share/in/guest.sh"

echo "Starting the UI test VM $vm. Your screen stays free."
tart run "$vm" --no-graphics --no-audio --no-clipboard \
  --dir="in:$share/in:ro" --dir="out:$share/out" >"$share/vm.log" 2>&1 &
vm_pid=$!

guest_share="/Volumes/My Shared Files"
started=""
for _ in $(seq 1 90); do
  if ! kill -0 "$vm_pid" 2>/dev/null; then
    cat "$share/vm.log" >&2
    die "the VM $vm did not start. macOS runs two macOS VMs at most, so check whether two others are running."
  fi

  if tart exec "$vm" test -f "$guest_share/in/guest.sh" >/dev/null 2>&1; then
    started=1
    break
  fi

  sleep 2
done
[[ -n "$started" ]] || die "the VM $vm started, but did not answer within about 3 minutes."

# A shell holds a signal until its foreground command ends. Waiting on a background one lets Ctrl-C or
# a timeout shut the VM down at once.
status=0
tart exec "$vm" /bin/bash "$guest_share/in/guest.sh" "$@" &
wait "$!" || status=$?

rm -rf "$results"
mkdir -p "$results" "$root/.build/DerivedData-test"
if [[ -d "$share/out/derived-data" ]]; then
  cp -R "$share/out/derived-data/." "$root/.build/DerivedData-test/"
fi
if [[ -d "$share/out/results" ]]; then
  cp -R "$share/out/results/." "$results/"
fi

# The guest writes this last, so its absence means the results above may be incomplete.
if [[ ! -f "$share/out/finished" ]]; then
  echo "error: the run in the VM ended before it reported a result." >&2
  [[ "$status" -ne 0 ]] || status=1
fi

echo "This run was in the VM $vm. Any process it lists as reached is in the VM, not on this machine."
echo "Results: $results"
if [[ -d "$results/crash-reports" ]]; then
  echo "Crash reports from the VM, newer than the run's start:" >&2
  ls "$results/crash-reports" >&2

  # A crash of uniterm itself fails the run, whatever its tests said. A helper's crash is only listed.
  app_crash=0
  python3 -I "$root/scripts/report-crash-reports.py" "$run_marker" "$results/crash-summary" \
    --products "$root/.build/DerivedData-test/Build/Products" \
    --reports-dir "$results/crash-reports" --fail-on-app-crash >&2 || app_crash=$?
  if [[ "$app_crash" -eq 3 ]]; then
    echo "error: the run in the VM left a crash report for uniterm itself, so the run fails." >&2
    [[ "$status" -ne 0 ]] || status=1
  elif [[ "$app_crash" -ne 0 ]]; then
    echo "error: could not read the crash reports (exit $app_crash), so the run fails." >&2
    [[ "$status" -ne 0 ]] || status=1
  fi
fi

exit "$status"
