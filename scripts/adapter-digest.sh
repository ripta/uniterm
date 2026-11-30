#!/usr/bin/env bash
#
# Prints the digest of the BrowserInspector module's Swift sources, or writes it to the file the
# adapter revision reads.
#
# The compatibility record names the adapter by a revision, and the revision folds in this digest.
# An edit to any source file in the module moves the digest, so it moves the revision and the record
# stops matching until `make test-webkit-smoke` has run again. The digest covers the module's own
# .swift files, by relative path and content. It leaves out the Resources folder, which holds the
# digest and the record themselves.
#
# The digest is the SHA-256 of the lines `shasum -a 256` prints for each file, listed in byte order
# of their `./` paths. A unit test computes it a second way and compares.
#
# Usage: scripts/adapter-digest.sh           print the digest
#        scripts/adapter-digest.sh --write   write it to the digest file

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
MODULE="$ROOT/Packages/UnitermKit/Sources/BrowserInspector"
FILE="$MODULE/Resources/adapter-source-digest.txt"

digest="$(
  cd "$MODULE"
  find . -name '*.swift' -type f | LC_ALL=C sort | xargs shasum -a 256 | shasum -a 256 | cut -d' ' -f1
)"

if [ "${1:-}" = "--write" ]; then
  printf '%s\n' "$digest" >"$FILE"
else
  printf '%s\n' "$digest"
fi
