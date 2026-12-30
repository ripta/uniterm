#!/usr/bin/env bash
#
# Deletes the one-off SwiftPM build folders that earlier runs left in the UI test VM's checkout. Each is
# about 1.5 GB, and the VM's disk image on the host grows with them.
#
# Usage: ui-test-vm-clean-builds.sh <checkout> [VARIABLE=value...]
#
# Only .build/swiftpm-* folders that no build has used for a day go. The folders the Makefile names stay,
# and so does any folder this run's variables name. The caller holds the VM's lock, so no other run is
# building in one.
#
# The VM's system bash 3.2 runs this script.

set -euo pipefail

checkout="$1"
shift
cd "$checkout"

readonly unused_minutes=1440

standard="$(sed -n 's/^[A-Z_]*SCRATCH ?= *//p' Makefile)"
if [[ -z "$standard" ]]; then
  echo "error: found no SwiftPM build folder named in the Makefile, so none was deleted." >&2
  exit 1
fi

is_kept() {
  local folder="$1" word
  shift

  for word in $standard; do
    [[ "$word" != "$folder" ]] || return 0
  done

  for word in "$@"; do
    case "$word" in
      *="$folder" | *="$folder"/* | *=*/"$folder" | *=*/"$folder"/*) return 0 ;;
    esac
  done

  return 1
}

status=0
for folder in .build/swiftpm-*; do
  if [[ ! -d "$folder" || -L "$folder" ]] || is_kept "$folder" "$@"; then
    continue
  fi

  # Every swift build or test rewrites .lock at the top of its folder, even when nothing needs building.
  if ! recent="$(find "$folder" -maxdepth 1 -mmin "-$unused_minutes" -print)"; then
    echo "warning: could not tell when $folder was last used, so it stays." >&2
    status=1
    continue
  fi
  [[ -z "$recent" ]] || continue

  echo "Deleting $folder in the VM, which no build has used for a day."
  if ! rm -rf "$folder"; then
    echo "warning: could not delete all of $folder." >&2
    status=1
  fi
done

exit "$status"
