#!/usr/bin/env bash
set -euo pipefail

# Gives a UI test an unlocked desktop on a GetMac machine. The machine is thrown away after its job,
# so nothing here is undone. Never run this on a machine you keep.
if [[ "${RUNNER_ENVIRONMENT:-}" != self-hosted || "$(id -un)" != admin ]]; then
  echo "This changes the login settings of a GetMac machine, and this is not one." >&2
  exit 1
fi

# GetMac's image locks the screen at each automatic login. Clearing that and starting a new login
# session gives an unlocked desktop. The password is the one GetMac publishes for every machine.
locked() { grep -q '"CGSSessionScreenIsLocked"=Yes' <<<"$(ioreg -n Root -d1)"; }

sudo -n defaults write /Library/Preferences/com.apple.loginwindow autoLoginUserScreenLocked -bool false
sysadminctl -screenLock off -password admin

# A new login opens Setup Assistant, which takes the front from the app under test. These mark
# its first-login pages as seen.
for key in DidSeeCloudSetup DidSeePrivacy DidSeeSiriSetup DidSeeAppearanceSetup DidSeeTouchIDSetup \
  DidSeeScreenTime DidSeeAccessibility DidSeeTrueTonePrivacy DidSeeAppStore SkipFirstLoginOptimization; do
  defaults write com.apple.SetupAssistant "$key" -bool true
done
for key in LastSeenCloudProductVersion LastSeenBuddyProductVersion LastPreLoginTasksPerformedVersion; do
  defaults write com.apple.SetupAssistant "$key" "$(sw_vers -productVersion)"
done
for key in LastSeenBuddyBuildVersion LastPreLoginTasksPerformedBuild; do
  defaults write com.apple.SetupAssistant "$key" "$(sw_vers -buildVersion)"
done

xcrun clang -o "$RUNNER_TEMP/flags" "$(dirname "$0")/getmac-lock-flags.c"
flags=(com.apple.sessionagent.shieldWindowIsShowing com.apple.sessionagent.screenLockUIIsShowing)
sudo -n killall loginwindow
sleep 10
for _ in $(seq 1 20); do
  if ! locked && [[ "$(stat -f %Su /dev/console)" == admin ]] && pgrep -xq Dock; then break; fi
  sleep 2
done
if locked; then echo "The screen is still locked." >&2; exit 1; fi
security unlock-keychain -p admin login.keychain-db

# AppKit hides every window from XCTest while these flags are set. The lock screen sets them,
# and ending loginwindow while the screen is locked can leave them set.
"$RUNNER_TEMP/flags" "${flags[@]}"
echo "The desktop is unlocked."

sudo -n automationmodetool enable-automationmode-without-authentication </dev/null
automationmodetool
