#!/usr/bin/env bash
#
# Fails when the pane command folder of a built app is not what a pane's PATH relies on.
#
# Usage: check-pane-command-folder.sh path/to/uniterm.app
#
# Every pane's PATH ends with Contents/Resources/ghostty-bin, so whatever that folder holds is a
# command in every shell. It must hold the ghostty stub and the link to the uniterm command, and
# nothing else, so the other helpers in Contents/Helpers stay out of every shell. The link must
# resolve to the command inside this bundle. The signature must still verify with the link in
# place, since a link that points outside the sealed bundle can break it.

set -euo pipefail

app="${1:-}"

fail() {
  echo "error: $*" >&2
  exit 1
}

[[ -d "$app" ]] || fail "usage: $0 path/to/uniterm.app"

folder="$app/Contents/Resources/ghostty-bin"
command="$app/Contents/Helpers/uniterm"

[[ -d "$folder" ]] || fail "the pane command folder is missing: $folder"

shopt -s dotglob nullglob

names=()
for entry in "$folder"/*; do
  names+=("${entry##*/}")
done

# An empty array expands as unbound under set -u on bash 3.2, so an empty folder is handled first.
if [[ ${#names[@]} -eq 0 ]]; then
  fail "the pane command folder holds '', not 'ghostty uniterm'"
fi

listed="$(printf '%s\n' "${names[@]}" | sort | tr '\n' ' ')"

[[ "$listed" == "ghostty uniterm " ]] \
  || fail "the pane command folder holds '${listed% }', not 'ghostty uniterm'"

[[ -L "$folder/uniterm" ]] || fail "$folder/uniterm is not a link"

target="$(readlink "$folder/uniterm")"

[[ "$target" == "../../Helpers/uniterm" ]] \
  || fail "$folder/uniterm points at '$target', not '../../Helpers/uniterm'"

[[ -x "$command" ]] || fail "the command is missing or not executable: $command"

[[ "$folder/uniterm" -ef "$command" ]] || fail "$folder/uniterm does not resolve to $command"

codesign --verify --strict --verbose=2 "$app" || fail "codesign does not verify $app"

echo "the pane command folder holds the ghostty stub and the uniterm link, and the signature verifies"
