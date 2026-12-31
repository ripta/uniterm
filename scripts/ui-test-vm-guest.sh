#!/usr/bin/env bash
#
# Runs inside the UI test VM, from the folder run-ui-tests-in-vm.sh shares. It brings the guest's
# checkout in line with the host's, runs the make target, and leaves the results in the shared folder.
#
# Usage: ui-test-vm-guest.sh <make target> [VARIABLE=value...]

set -euo pipefail

export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin" LANG=en_US.UTF-8
shared="/Volumes/My Shared Files"
checkout="$HOME/ui"
incoming="$HOME/ui-incoming"

rm -rf "$incoming"
mkdir -p "$incoming" "$checkout"
tar -C "$incoming" -xf "$shared/in/source.tar"

# The build finds its Ghostty cache through git, so the checkout needs a repository of its own.
if [[ ! -d "$checkout/.git" ]]; then
  git init --quiet "$checkout"
fi

# Comparing contents, and leaving times alone, means only a changed file looks changed to the build.
# The excluded paths are what the build makes here.
rsync -rlp --checksum --delete \
  --exclude=/.git --exclude=/.cache --exclude=/.build --exclude=.swiftpm --exclude=xcuserdata \
  --exclude=/Packages/UnitermKit/Frameworks \
  "$incoming/" "$checkout/"
rm -rf "$incoming"
cd "$checkout"

pinned="$(sed -n 's/^XCODE_BUILD=//p' ghostty.pin)"
installed="$(xcodebuild -version | awk '/^Build version/ { print $3 }')"
if [[ "$installed" != "$pinned" ]]; then
  echo "error: the VM has Xcode build $installed, but ghostty.pin names $pinned. Replace the VM: delete it with" >&2
  echo "tart delete, then run make ui-test-setup UI_TEST_RUNNER=vm." >&2
  touch "$shared/out/finished"
  exit 1
fi

# macOS's symbolication cache reached 40 GB in this VM within a day of being created. It is only a cache,
# so macOS makes a new one when it is gone. The daemon holds the file open, so the space comes back only once
# the daemon ends. A cleanup that fails never fails the run.
symbols="/System/Library/Caches/com.apple.coresymbolicationd/data"
symbols_limit=5000000000
symbols_size="$(sudo -n stat -f %z "$symbols" 2>/dev/null || echo 0)"
if [[ "$symbols_size" -gt "$symbols_limit" ]]; then
  echo "Deleting the VM's symbolication cache, which holds $((symbols_size / 1000000000)) GB."
  if sudo -n rm -f "$symbols"; then
    sudo -n killall coresymbolicationd 2>/dev/null || true
  else
    echo "warning: could not delete $symbols in the VM, so its disk stays large." >&2
  fi
fi

# A cleanup that fails never fails the run.
/bin/bash scripts/ui-test-vm-clean-builds.sh "$checkout" "$@" ||
  echo "warning: could not clean up old build folders in the VM, so its disk may stay large." >&2

# login(1) prints the time of the last login at the top of each terminal, so every review screenshot of a
# terminal would differ from the one before it.
touch "$HOME/.hushlogin"

# The agent that runs this answers before the desktop is up, and UI tests need the desktop.
for _ in $(seq 1 60); do
  if pgrep -x Dock >/dev/null; then
    break
  fi
  sleep 1
done

marker="$(mktemp)"
status=0
make "$@" </dev/null || status=$?

derived=".build/DerivedData-test"
mkdir -p "$shared/out/derived-data" "$shared/out/results"
for file in "$derived"/ui-test-kept-log*.txt.gz "$derived/ui-run-reaches.json" "$derived/ui-test-start-time.txt"; do
  if [[ -f "$file" && "$file" -nt "$marker" ]]; then
    cp "$file" "$shared/out/derived-data/"
  fi
done

# Only this run's bundle goes back, and none stays, so the VM's disk does not grow with every run.
if [[ -d "$derived/Logs/Test" ]]; then
  find "$derived/Logs/Test" -maxdepth 1 -name '*.xcresult' -newer "$marker" -exec cp -R {} "$shared/out/results/" \;
  find "$derived/Logs/Test" -maxdepth 1 -name '*.xcresult' -exec rm -rf {} +
fi

reports="$HOME/Library/Logs/DiagnosticReports"
if [[ -d "$reports" ]]; then
  # A report lands a few seconds after its crash.
  sleep 5
  find "$reports" -type f -name '*.ips' -newer "$marker" | while IFS= read -r report; do
    mkdir -p "$shared/out/results/crash-reports"
    cp "$report" "$shared/out/results/crash-reports/"
  done
fi

rm -f "$marker"
touch "$shared/out/finished"
exit "$status"
