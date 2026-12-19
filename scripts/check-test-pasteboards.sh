#!/usr/bin/env bash
#
# Fails when Swift code makes a pasteboard with NSPasteboard.withUniqueName().
#
# Its names are not unique across processes made at the same moment. 60 processes that each made
# 20 such pasteboards at once shared 3 names. `swift test --parallel` runs every test in its own
# process, so two tests could share one "private" pasteboard: one test's clear or image then lands
# in the other's. Name the pasteboard with a UUID instead, and release it when done.
#
# Usage: scripts/check-test-pasteboards.sh [root]
# The optional root lets a test point the check at a scratch copy of the tree.

set -euo pipefail

ROOT="${1:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)}"
status=0

while IFS= read -r match; do
  relative="${match#"$ROOT"/}"
  file="${relative%%:*}"
  rest="${relative#*:}"
  line="${rest%%:*}"

  echo "error: $file:$line calls NSPasteboard.withUniqueName(), whose names can repeat across processes." \
    'Use NSPasteboard(name: NSPasteboard.Name("uniterm-test-\(UUID().uuidString)")).' >&2
  status=1
done < <(grep -rn "withUniqueName" "$ROOT/App" "$ROOT/Packages/UnitermKit" "$ROOT/UITests" \
  "$ROOT/UITestFixtures" \
  --include='*.swift' --exclude-dir=.build 2>/dev/null || true)

if [ "$status" = "0" ]; then
  echo "No Swift code makes a pasteboard with a name that can repeat across processes."
fi

exit "$status"
