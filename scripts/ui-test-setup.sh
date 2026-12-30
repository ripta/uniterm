#!/usr/bin/env bash
#
# Chooses where this machine runs the UI tests, sets that up, and saves the choice.
#
# Usage: ui-test-setup.sh [vm|host]
#
# With no argument it asks, so it needs a terminal. For vm it installs Tart when it is missing, with
# Homebrew, or from the release tart.pin names when Homebrew will not install it. It then gets a VM
# from the first of these that works:
#   1. the VM that is already here
#   2. a clone of a uniterm-ci VM in any account on this machine, which shares its disk blocks
#   3. a new VM, from a plain macOS image and an Xcode archive from Apple
#
# The third downloads tens of gigabytes, so it asks first. Without a terminal it stops, unless
# UI_TEST_VM_DOWNLOAD=1 says the user agreed. UI_TEST_XIP names the Xcode archive when it is not in
# ~/Downloads or /Users/Shared.
#
# UI_TEST_VMS says how many VMs UI tests may use at once, 1 or 2. Without it, the saved list stays as
# it is. The second VM is a clone of the first. macOS runs two macOS VMs at most, so there is no third.

set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
choice_file="${UNITERM_UI_RUNNER_FILE:-$HOME/.local/state/uniterm/ui-test-runner}"
tart_home="${TART_HOME:-$HOME/.tart}"
base_image="ghcr.io/cirruslabs/macos-tahoe-base:latest"
needed_gb=80
xcode_version="$(sed -n 's/^XCODE_VERSION=//p' "$root/ghostty.pin")"
xcode_build="$(sed -n 's/^XCODE_BUILD=//p' "$root/ghostty.pin")"
# UNITERM_HOMEBREW_BIN lets a check name another folder, so a Tart installed on the machine stays out of it.
export PATH="$PATH:${UNITERM_HOMEBREW_BIN:-/opt/homebrew/bin}"

# shellcheck source=scripts/ui-test-vm-pool.sh
source "$root/scripts/ui-test-vm-pool.sh"
export PATH="$PATH:$ui_test_tart_dir/bin"
tart_pin="${UNITERM_TART_PIN:-$root/tart.pin}"
vm="$ui_test_first_vm"
building="$vm-setup"

die() {
  echo "error: $*" >&2
  exit 1
}

interactive() {
  [[ -t 0 && -t 1 ]]
}

save() {
  mkdir -p "$(dirname "$choice_file")"
  printf '%s\n' "$1" >"$choice_file.new"
  mv "$choice_file.new" "$choice_file"
  echo "Saved: UI tests on this machine run with '$1'. Change it with make ui-test-setup."
}

ask() {
  interactive || die "say where UI tests run: make ui-test-setup UI_TEST_RUNNER=vm, or UI_TEST_RUNNER=host."

  cat <<'EOF'
Where should UI tests run on this machine?

  1) In a VM (recommended). Your screen, mouse, and keyboard stay free. Installs Tart if it is
     missing, and sets up one VM that every run reuses.
  2) Directly on this machine. The tests take over the screen, mouse, and keyboard while they run.

EOF
  local answer
  while true; do
    read -r -p "Choose 1 or 2: " answer || die "nothing was chosen."
    case "$answer" in
      1) choice=vm; return ;;
      2) choice=host; return ;;
    esac
  done
}

set_up_host() {
  local installed
  installed="$(xcodebuild -version 2>/dev/null | awk '/^Build version/ { print $3 }' || true)"
  if [[ "$installed" != "$xcode_build" ]]; then
    echo "warning: the build needs Xcode $xcode_version ($xcode_build), and this machine has ${installed:-no Xcode selected}." >&2
    echo "UI tests fail here until that Xcode is selected with xcode-select." >&2
  fi

  if [[ "$(bash -c 'echo "${BASH_VERSINFO[0]}"')" -lt 4 ]]; then
    echo "warning: the build needs bash 4 or later, first on PATH. Install it with brew install bash." >&2
  fi
}

install_tart() {
  [[ "$(uname -m)" == arm64 ]] || die "a macOS VM needs a Mac with Apple silicon. Choose host on this machine."
  if command -v tart >/dev/null; then
    return
  fi

  command -v brew >/dev/null || die "Tart is installed with Homebrew, which is missing. Install it from https://brew.sh first."
  echo "Installing Tart with Homebrew."

  # Homebrew trusts only the formula a command names, and Tart depends on softnet from the same tap.
  # A Homebrew from before tap trust has no trust command, and needs none.
  if brew help trust >/dev/null 2>&1; then
    brew trust --formula openai/tools/softnet
  fi

  if brew install openai/tools/tart; then
    return
  fi

  echo "Homebrew could not install Tart. Its message is above. Installing the Tart release from tart.pin instead."
  download_tart
}

# Homebrew refuses Tart on a Mac whose Xcode is older than it accepts, and the build pins its Xcode. So
# this installs the release tart.pin names under the user's home, and checks its hash first.
download_tart() {
  local version url expected actual scratch release
  version="$(sed -n 's/^TART_VERSION=//p' "$tart_pin")"
  url="$(sed -n 's/^TART_URL=//p' "$tart_pin")"
  expected="$(sed -n 's/^TART_SHA256=//p' "$tart_pin")"
  [[ -n "$version" && -n "$url" && -n "$expected" ]] || die "$tart_pin does not name a Tart version, URL, and hash."

  scratch="$(mktemp -d)"
  if ! curl --fail --silent --show-error --location --output "$scratch/tart.tar.gz" "$url"; then
    rm -rf "$scratch"
    die "could not download Tart $version from $url."
  fi

  actual="$(shasum -a 256 "$scratch/tart.tar.gz" | awk '{ print $1 }')"
  if [[ "$actual" != "$expected" ]]; then
    rm -rf "$scratch"
    die "the Tart $version download hashes to $actual, but tart.pin expects $expected. Nothing was installed."
  fi

  mkdir -p "$scratch/release"
  tar -xzf "$scratch/tart.tar.gz" -C "$scratch/release"
  if [[ ! -x "$scratch/release/tart.app/Contents/MacOS/tart" ]]; then
    rm -rf "$scratch"
    die "the Tart $version archive holds no tart.app."
  fi

  release="$ui_test_tart_dir/$version"
  mkdir -p "$ui_test_tart_dir/bin"
  rm -rf "$release"
  mv "$scratch/release" "$release"
  rm -rf "$scratch"

  printf '#!/bin/bash\nexec "%s" "$@"\n' "$release/tart.app/Contents/MacOS/tart" >"$ui_test_tart_dir/bin/tart.new"
  chmod +x "$ui_test_tart_dir/bin/tart.new"
  mv "$ui_test_tart_dir/bin/tart.new" "$ui_test_tart_dir/bin/tart"
  echo "Installed Tart $version in $ui_test_tart_dir."
}

# Prints the folder of a stopped uniterm-ci VM this user can read, on the same volume as this user's
# VMs. A clone across volumes would be a full copy, and a clone of a running VM could be corrupt.
find_image() {
  local disk folder
  for disk in "$tart_home/vms/uniterm-ci/disk.img" /Users/*/.tart/vms/uniterm-ci/disk.img; do
    folder="$(dirname "$disk")"
    if [[ ! -r "$disk" || ! -r "$folder/config.json" || ! -r "$folder/nvram.bin" ]]; then
      continue
    fi
    if [[ "$(stat -f %d "$disk")" != "$(stat -f %d "$tart_home")" ]]; then
      continue
    fi
    if pgrep -f 'tart run .*uniterm-ci( |$)' >/dev/null; then
      echo "Skipping $folder, since a uniterm-ci VM is running." >&2
      continue
    fi

    echo "$folder"
    return
  done
}

# The copy is finished aside and then renamed, so a half-made VM never has the real name.
clone_image() {
  local folder="$1" name="$2" file partial
  echo "Cloning $folder. The clone shares its disk blocks, so it takes almost no space."
  mkdir -p "$tart_home/vms" "$tart_home/tmp"
  partial="$(mktemp -d "$tart_home/tmp/$name.XXXXXX")"
  for file in config.json disk.img nvram.bin; do
    cp -c "$folder/$file" "$partial/$file"
  done
  chmod 755 "$partial"
  mv "$partial" "$tart_home/vms/$name"
  tart set "$name" --random-mac
}

find_xip() {
  local file
  if [[ -n "${UI_TEST_XIP:-}" ]]; then
    [[ -r "$UI_TEST_XIP" ]] || die "UI_TEST_XIP names $UI_TEST_XIP, which cannot be read."
    echo "$UI_TEST_XIP"
    return
  fi

  for file in "$HOME/Downloads/Xcode_$xcode_version"*.xip "/Users/Shared/Xcode_$xcode_version"*.xip; do
    if [[ -r "$file" ]]; then
      echo "$file"
      return
    fi
  done
}

build_image() {
  local xip free_gb answer had_base="" share vm_pid up=""

  xip="$(find_xip)"
  if [[ -z "$xip" ]]; then
    die "no Xcode $xcode_version archive in ~/Downloads or /Users/Shared. Download it with your Apple ID, leave the .xip
packed, and run this again: https://developer.apple.com/download/all/?q=Xcode%20$xcode_version"
  fi

  mkdir -p "$tart_home"
  free_gb="$(df -g "$tart_home" | awk 'NR == 2 { print $4 }')"
  echo "No uniterm image is on this machine. A new VM needs a 27 GB download and up to $needed_gb GB of disk while it is"
  echo "built. This machine has $free_gb GB free. The Xcode archive is $xip."
  [[ "$free_gb" -ge "$needed_gb" ]] || die "free up disk space, then run this again."

  if interactive; then
    read -r -p "Download and build it? [y/N] " answer || answer=""
    case "$answer" in
      y | Y | yes) ;;
      *) die "stopped before downloading. Nothing was saved." ;;
    esac
  elif [[ "${UI_TEST_VM_DOWNLOAD:-}" != 1 ]]; then
    die "stopped before downloading. Once the user agrees, add UI_TEST_VM_DOWNLOAD=1."
  fi

  if tart get "$building" >/dev/null 2>&1; then
    die "$building is left from a setup that did not finish. Delete it with tart delete $building, then run this again."
  fi

  if tart get "$base_image" >/dev/null 2>&1; then
    had_base=1
  fi
  tart clone "$base_image" "$building"
  tart set "$building" --cpu 6 --memory 8192 --disk-size 120

  share="$(mktemp -d "${TMPDIR:-/tmp}/uniterm-ui-setup.XXXXXX")"
  cp -c "$xip" "$share/Xcode.xip"
  cp "$root/scripts/ui-test-vm-provision.sh" "$share/provision.sh"

  tart run "$building" --no-graphics --no-audio --no-clipboard --dir="setup:$share:ro" >"$share/vm.log" 2>&1 &
  vm_pid=$!
  # shellcheck disable=SC2064 # the folder's name is fixed now, and the function's locals are gone by the exit
  trap "tart stop '$building' >/dev/null 2>&1 || true; rm -rf '$share'" EXIT

  for _ in $(seq 1 90); do
    kill -0 "$vm_pid" 2>/dev/null || { cat "$share/vm.log" >&2; die "the new VM did not start."; }
    if tart exec "$building" test -f "/Volumes/My Shared Files/setup/provision.sh" >/dev/null 2>&1; then
      up=1
      break
    fi
    sleep 2
  done
  [[ -n "$up" ]] || die "the new VM started, but did not answer within about 3 minutes."

  tart exec "$building" /bin/bash "/Volumes/My Shared Files/setup/provision.sh" "$xcode_build"
  tart exec "$building" sudo /sbin/shutdown -h now >/dev/null 2>&1 || true
  wait "$vm_pid" || true
  trap - EXIT
  rm -rf "$share"

  tart rename "$building" "$vm"
  if [[ -z "$had_base" ]]; then
    tart delete "$base_image" || echo "warning: the downloaded base image is still cached. tart prune can remove it." >&2
  fi
}

set_up_vm() {
  install_tart
  if tart get "$vm" >/dev/null 2>&1; then
    echo "The VM $vm is already here."
    return
  fi

  mkdir -p "$tart_home"
  local image
  image="$(find_image)"
  if [[ -n "$image" ]]; then
    clone_image "$image" "$vm"
  else
    build_image
  fi
}

# A clone of a VM that is running could be corrupt, so this holds the first VM's lock while it copies.
add_second_vm() {
  local second="$1"
  if ui_test_vm_exists "$second"; then
    echo "The VM $second is already here."
    return
  fi

  exec 9>>"$(ui_test_vm_lock "$vm")"
  lockf -s -t 0 9 || die "a UI test run is using $vm, so it cannot be cloned now. Run this again once it finishes."
  if ui_test_vm_running "$vm"; then
    die "$vm is running, so it cannot be cloned. Shut it down, then run this again."
  fi
  clone_image "$tart_home/vms/$vm" "$second"
  exec 9>&-
}

save_vm_list() {
  mkdir -p "$(dirname "$ui_test_vm_list")"
  printf '%s\n' "$@" >"$ui_test_vm_list.new"
  mv "$ui_test_vm_list.new" "$ui_test_vm_list"
  echo "Saved: UI tests may use these VMs: $*."
}

set_vm_count() {
  local second="${vm}2"
  case "${UI_TEST_VMS:-}" in
    "") ;;
    1)
      save_vm_list "$vm"
      if ui_test_vm_exists "$second"; then
        echo "The VM $second is still on disk. To remove it, run tart delete $second."
      fi
      ;;
    2)
      add_second_vm "$second"
      save_vm_list "$vm" "$second"
      ;;
  esac
}

case "${UI_TEST_VMS:-}" in
  "" | 1 | 2) ;;
  *) die "UI_TEST_VMS is '$UI_TEST_VMS', but it must be 1 or 2. macOS runs two macOS VMs at most." ;;
esac

choice="${1:-}"
if [[ -z "$choice" ]]; then
  ask
fi

case "$choice" in
  vm)
    set_up_vm
    set_vm_count
    ;;
  host) set_up_host ;;
  *) die "'$choice' is not a choice. Use vm or host." ;;
esac
save "$choice"
