#!/usr/bin/env bash
set -euo pipefail

# Runs a command inside the desktop session and exits with its status. GetMac's runner works outside
# that session, and xcodebuild crashes there when it launches the test app. A launch agent in the gui
# domain runs inside it.
if [[ $# -eq 0 ]]; then
  echo "usage: run-in-desktop-session.sh command [argument ...]" >&2
  exit 2
fi

job="$(mktemp -d)"
export -p >"$job/env.sh"
printf '%q ' "$@" >"$job/command.sh"
printf '%q' "$PWD" >"$job/folder"

cat >"$job/run.sh" <<'EOF'
#!/bin/bash
job="$(cd "$(dirname "$0")" && pwd)"
source "$job/env.sh"
eval "cd $(cat "$job/folder")"

# A new login can open Setup Assistant, which takes the front from the app under test. It can come
# back once after it is closed, so it must stay gone for 10 s.
quiet=0
for _ in $(seq 1 30); do
  if pgrep -xq "Setup Assistant"; then
    quiet=0
    killall "Setup Assistant" || true
  else
    quiet=$((quiet + 1))
  fi
  if [[ $quiet -ge 5 ]]; then break; fi
  sleep 2
done

# macOS's accessibility helper often holds the front after a new login. It has no window, and the app
# under test takes the front from it.
front="$(lsappinfo info -only bundleid "$(lsappinfo front)")"
if [[ $quiet -lt 5 || ("$front" != *com.apple.finder* && "$front" != *com.apple.AccessibilityUIServer*) ]]; then
  echo "Something covers the desktop, so no UI test can pass. In front: $front" >&2
  echo 1 >"$job/status"
  exit 1
fi

source "$job/command.sh"
echo $? >"$job/status"
EOF
chmod +x "$job/run.sh"

cat >"$job/agent.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>uniterm.desktop-session</string>
  <key>ProgramArguments</key><array><string>/bin/bash</string><string>$job/run.sh</string></array>
  <key>RunAtLoad</key><true/>
  <key>ProcessType</key><string>Interactive</string>
  <key>StandardOutPath</key><string>$job/log</string>
  <key>StandardErrorPath</key><string>$job/log</string>
</dict></plist>
EOF

touch "$job/log"
tail -n +1 -F "$job/log" &
tailer=$!
trap 'kill "$tailer" 2>/dev/null || true' EXIT

launchctl bootstrap "gui/$(id -u)" "$job/agent.plist" ||
  sudo -n launchctl bootstrap "gui/$(id -u)" "$job/agent.plist"

while [[ ! -f "$job/status" ]]; do
  sleep 3
  if [[ ! -f "$job/status" ]] && ! pgrep -f "$job/run.sh" >/dev/null; then
    sleep 3
    if [[ ! -f "$job/status" ]]; then
      echo "The desktop session's agent ended with no status." >&2
      exit 1
    fi
  fi
done

sleep 2
exit "$(cat "$job/status")"
