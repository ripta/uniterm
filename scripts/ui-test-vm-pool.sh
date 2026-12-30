#!/usr/bin/env bash
#
# Names the VMs that UI tests on this machine may use. Other scripts source it.
#
# ui-test-setup.sh writes the list, one name per line, and run-ui-tests-in-vm.sh reads it. Both find
# Tart through the folder named here. A machine
# with no list has one VM. The names are listed rather than matched by prefix, since a VM such as
# uniterm-ui-27 may exist for another macOS version.
#
# The system bash 3.2 runs this, so it avoids newer features.

ui_test_first_vm=uniterm-ui
ui_test_vm_list="${UNITERM_UI_VM_LIST:-$HOME/.local/state/uniterm/ui-test-vms}"

# Where ui-test-setup.sh puts the Tart it installs itself. Its bin folder holds the tart command, and
# goes on PATH after Homebrew's, so a Tart from Homebrew wins.
ui_test_tart_dir="${UNITERM_TART_DIR:-$HOME/.local/share/uniterm/tart}"

ui_test_vm_names() {
  if [[ -s "$ui_test_vm_list" ]]; then
    awk 'NF && !seen[$1]++ { print $1 }' "$ui_test_vm_list"
  else
    echo "$ui_test_first_vm"
  fi
}

# The first VM keeps the name its lock had when it was the only one, so a worktree with an older copy
# of the run script still takes turns with this one.
ui_test_vm_lock() {
  local base
  base="${UNITERM_UI_VM_LOCK_DIR:-/tmp}/uniterm-ui-vm-$(id -u)"
  if [[ "$1" == "$ui_test_first_vm" ]]; then
    echo "$base.lock"
  else
    echo "$base-$1.lock"
  fi
}

ui_test_vm_exists() {
  tart get "$1" >/dev/null 2>&1
}

ui_test_vm_running() {
  tart list --source local | awk -v vm="$1" '$2 == vm && $NF == "running" { found = 1 } END { exit !found }'
}
