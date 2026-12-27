#!/usr/bin/env bash
#
# Runs a UI test target in one of this machine's Tart VMs, on the checkout as it is now, uncommitted
# changes included.
#
# Usage: run-ui-tests-in-vm.sh <make target> [VARIABLE=value...]
#
# The VMs are kept and reused, so their builds stay warm and no run makes another image. A run takes
# a free VM from the list in ui-test-vm-pool.sh, preferring the one this checkout used last, and waits
# when all are busy. It starts the VM and shuts it down after. A failure to start never falls back to
# the user's screen.
#
# UNITERM_UI_VM names one VM to use, listed or not. UNITERM_UI_VM_LOCK_HELD=1 says the caller already
# holds that VM's lock.
#
# Everything a run leaves lands in .build/ui-test-vm/<VM>, which the next run in that VM replaces. Two
# runs of one checkout can overlap, so each VM has its own folder. The kept log and the list of reached
# processes are also copied to .build/DerivedData-test, where a direct run leaves them. That copy is
# from whichever run ended last.

set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export PATH="$PATH:/opt/homebrew/bin"

# shellcheck source=scripts/ui-test-vm-pool.sh
source "$root/scripts/ui-test-vm-pool.sh"

die() {
  echo "error: $*" >&2
  exit 1
}

command -v tart >/dev/null || die "UI tests are set to run in a VM, but Tart is not installed. Run make ui-test-setup."

last_vm_file="$root/.build/ui-test-vm-last"
vm=""

# Sets candidates to the VMs this run may use, in the order it tries them.
find_candidates() {
  local name last=""

  candidates=()
  if [[ -n "${UNITERM_UI_VM:-}" ]]; then
    ui_test_vm_exists "$UNITERM_UI_VM" || die "there is no VM named $UNITERM_UI_VM, which UNITERM_UI_VM names."
    candidates=("$UNITERM_UI_VM")
    return
  fi

  if [[ -r "$last_vm_file" ]]; then
    last="$(cat "$last_vm_file")"
  fi

  for name in $(ui_test_vm_names); do
    if ! ui_test_vm_exists "$name"; then
      echo "warning: $ui_test_vm_list names the VM $name, which does not exist. Skipping it." >&2
    elif [[ "$name" == "$last" ]]; then
      candidates=("$name" ${candidates[@]+"${candidates[@]}"})
    else
      candidates+=("$name")
    fi
  done

  [[ "${#candidates[@]}" -gt 0 ]] ||
    die "UI tests are set to run in a VM, but this machine has none of the VMs it lists. Run make ui-test-setup."
}

# Takes the lock of the first free VM and sets vm to its name. The lock stays held on descriptor 9
# until this script exits.
#
# The wait has no limit, because it waits for another run's turn to end, and a full suite takes about
# an hour. Each look is cheap, and the wait ends with this process.
take_vm() {
  local name busy waiting=""

  while true; do
    busy=""

    for name in "${candidates[@]}"; do
      exec 9>>"$(ui_test_vm_lock "$name")"
      if ! lockf -s -t 0 9; then
        busy=1
      elif ! ui_test_vm_running "$name"; then
        vm="$name"
        return
      fi
      exec 9>&-
    done

    [[ -n "$busy" ]] ||
      die "already running, outside a test run: ${candidates[*]}. Shut one down, then run again."

    if [[ -z "$waiting" ]]; then
      echo "Other UI test runs are using every VM (${candidates[*]}). Waiting for one to finish." >&2
      waiting=1
    fi
    sleep "${UNITERM_UI_VM_POLL:-5}"
  done
}

if [[ -n "${UNITERM_UI_VM_LOCK_HELD:-}" ]]; then
  vm="${UNITERM_UI_VM:-$ui_test_first_vm}"
  ui_test_vm_exists "$vm" || die "there is no VM named $vm. Run make ui-test-setup."
  if ui_test_vm_running "$vm"; then
    die "the VM $vm is already running, outside a test run. Shut it down, then run again."
  fi
else
  find_candidates
  take_vm
fi

mkdir -p "$root/.build"
printf '%s\n' "$vm" >"$last_vm_file"
results="$root/.build/ui-test-vm/$vm"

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
  --dir="in:$share/in:ro" --dir="out:$share/out" >"$share/vm.log" 2>&1 9>&- &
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
tart exec "$vm" /bin/bash "$guest_share/in/guest.sh" "$@" 9>&- &
wait "$!" || status=$?

rm -rf "$results"
mkdir -p "$results" "$root/.build/DerivedData-test"
if [[ -d "$share/out/derived-data" ]]; then
  cp -R "$share/out/derived-data" "$results/"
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
