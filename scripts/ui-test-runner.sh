#!/usr/bin/env bash
#
# Runs a UI test target where this machine's saved choice says: in a VM, or directly on the machine.
#
# Usage: ui-test-runner.sh <make target> [VARIABLE=value...]
#
# The choice is one word, vm or host, in a file per user and machine. UI_TEST_RUNNER overrides it for
# one run. CI and a VM guest run directly and never ask, since neither has a user's screen to protect.
#
# The system bash 3.2 runs this script, since a machine that tests in the VM needs no newer one.

set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
choice_file="${UNITERM_UI_RUNNER_FILE:-$HOME/.local/state/uniterm/ui-test-runner}"

target="$1"
shift

choice="${UI_TEST_RUNNER:-}"
source="UI_TEST_RUNNER"

if [[ -z "$choice" ]] &&
  { [[ "${CI:-}" == true ]] || [[ "$(sysctl -n kern.hv_vmm_present 2>/dev/null || true)" == 1 ]]; }; then
  choice=host
fi

if [[ -z "$choice" ]]; then
  source="$choice_file"

  if [[ ! -e "$choice_file" ]]; then
    if [[ ! -t 0 || ! -t 1 ]]; then
      cat >&2 <<'EOF'
error: this machine has no saved choice for where UI tests run, so none ran. Ask the user to choose:
  make ui-test-setup UI_TEST_RUNNER=vm     run them in a Tart VM, which leaves the screen free
  make ui-test-setup UI_TEST_RUNNER=host   run them on this machine, which takes over its screen
EOF
      exit 2
    fi

    "$root/scripts/ui-test-setup.sh"
  fi

  choice="$(cat "$choice_file")"
fi

case "$choice" in
  host)
    exec make -C "$root" "$target-here" "$@"
    ;;
  vm)
    exec "$root/scripts/run-ui-tests-in-vm.sh" "$target-here" "$@"
    ;;
  *)
    echo "error: $source says '$choice', but it must be vm or host. Run make ui-test-setup to choose." >&2
    exit 2
    ;;
esac
