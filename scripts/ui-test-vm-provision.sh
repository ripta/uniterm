#!/usr/bin/env bash
#
# Runs once inside a new UI test VM, from the folder ui-test-setup.sh shares. It installs the pinned
# Xcode and the tools the UI test targets use.
#
# Usage: ui-test-vm-provision.sh <expected Xcode build>

set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
expected_build="$1"
archive="/Volumes/My Shared Files/setup/Xcode.xip"
unpacked="$HOME/xcode-unpacked"

# The first xip run on a new VM can report success and leave no app, so check for it and try again.
for _ in 1 2 3; do
  rm -rf "$unpacked"
  mkdir -p "$unpacked"
  cd "$unpacked"
  xip --expand "$archive" </dev/null
  if [[ -d "$unpacked/Xcode.app" ]]; then
    break
  fi
done
cd "$HOME"
[[ -d "$unpacked/Xcode.app" ]] || { echo "error: the Xcode archive unpacked to nothing, three times" >&2; exit 1; }

sudo rm -rf /Applications/Xcode.app
sudo mv "$unpacked/Xcode.app" /Applications/Xcode.app
rmdir "$unpacked"
sudo xcode-select --switch /Applications/Xcode.app
sudo xcodebuild -license accept </dev/null
sudo xcodebuild -runFirstLaunch </dev/null

installed="$(xcodebuild -version | awk '/^Build version/ { print $3 }')"
if [[ "$installed" != "$expected_build" ]]; then
  echo "error: the archive holds Xcode build $installed, but ghostty.pin names $expected_build" >&2
  exit 1
fi

xcodebuild -downloadComponent MetalToolchain </dev/null

# The terminal tests drive each shell whose integration uniterm patches. macOS brings zsh.
brew install bash jq fish elvish </dev/null

# The VM tooling shows a banner at the top right that never leaves and takes clicks meant for the app
# under test. Terminal would reopen at each login for the same reason.
defaults write com.apple.loginwindow TALLogoutSavesState -bool false
defaults write com.apple.loginwindow LoginwindowLaunchesRelaunchApps -bool false
launchctl disable "gui/$(id -u)/com.apple.notificationcenterui.agent"
killall NotificationCenter 2>/dev/null || true
sync
