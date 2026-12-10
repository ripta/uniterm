#!/usr/bin/env bash
#
# Generates the browser's starter list from the pinned EasyList snapshot.
#
# Usage:
#   scripts/fetch-starter-list.sh             fetch, verify, convert, and check the output against the pin
#   scripts/fetch-starter-list.sh --record    the same, then write the output's hashes into starter-list.pin
#
# Every input is downloaded into a fresh folder and checked by the sha256 in starter-list.pin before
# the converter reads it. The licence text that the CC BY-SA terms need is checked the same way. The
# converter runs the way make test-package runs Swift. Its output must match OUTPUT_SHA256, so the
# same pin always gives the same bytes.
#
# The script writes these files. The snapshot itself stays in a cache folder and is not checked in.
#   Packages/UnitermKit/Sources/BrowserApplet/Resources/starter-list.json       the list
#   Packages/UnitermKit/Sources/BrowserApplet/Resources/starter-list-meta.json  what the app reads
#                                                                               at launch to find the
#                                                                               compiled list
#   ThirdParty/easylist/LICENSE                                                 the licence terms
#   ThirdParty/easylist/CONVERSION-REPORT.txt                                   what the list covers
#
# ThirdParty/easylist/NOTICE is written by hand. Run make licenses after this script.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PIN_FILE="${STARTER_LIST_PIN_FILE:-$ROOT/starter-list.pin}"
CACHE="${STARTER_LIST_CACHE_DIR:-$ROOT/.cache/starter-list}"
RESOURCES="${STARTER_LIST_RESOURCES_DIR:-$ROOT/Packages/UnitermKit/Sources/BrowserApplet/Resources}"
NOTICES="${STARTER_LIST_NOTICES_DIR:-$ROOT/ThirdParty/easylist}"
SCRATCH="${SWIFTPM_SCRATCH:-$ROOT/.build/swiftpm}"
MODE="${1:-fetch}"

die() {
  echo "error: $*" >&2
  exit 1
}

sha256() {
  shasum -a 256 "$1" | cut -d' ' -f1
}

# Reads one value from the pin. The file is not sourced, since a value may hold a semicolon.
pin() {
  sed -n "s/^$1=//p" "$PIN_FILE" | head -n 1
}

[ "$MODE" = "fetch" ] || [ "$MODE" = "--record" ] || die "usage: $0 [--record]"

commit="$(pin EASYLIST_COMMIT)"
raw_url="$(pin EASYLIST_RAW_URL)"
count="$(pin INPUT_COUNT)"

[ -n "$commit" ] && [ -n "$raw_url" ] && [ -n "$count" ] || die "starter-list.pin is incomplete."

work="$CACHE/$commit"
rm -rf "$work"
mkdir -p "$work/inputs" "$RESOURCES" "$NOTICES"

inputs=()

for ((index = 1; index <= count; index++)); do
  number="$(printf '%02d' "$index")"
  path="$(pin "INPUT_${number}_PATH")"
  expected="$(pin "INPUT_${number}_SHA256")"

  [ -n "$path" ] && [ -n "$expected" ] || die "starter-list.pin has no input $number."

  target="$work/inputs/$number-$(basename "$path")"

  curl --fail --silent --show-error --location --output "$target" "$raw_url/$commit/$path"

  actual="$(sha256 "$target")"
  [ "$actual" = "$expected" ] || die "$path is $actual, and the pin says $expected."

  inputs+=("$target")
done

# The repository holds no licence file. The terms are the ones the licence page states. They are
# written out here with the CC BY-SA 3.0 text they refer to, so the notice ships whole.
legalcode="$work/cc-by-sa-3.0.txt"

curl --fail --silent --show-error --location --output "$legalcode" "$(pin CC_BY_SA_URL)"

actual="$(sha256 "$legalcode")"
[ "$actual" = "$(pin CC_BY_SA_SHA256)" ] || die "the CC BY-SA text is $actual, and the pin says $(pin CC_BY_SA_SHA256)."

license="$work/LICENSE"

{
  cat <<EOF
EasyList licence terms

The starter list that uniterm bundles is generated from the EasyList filter lists at
$(pin EASYLIST_REPOSITORY), commit $commit.

The licence page, $(pin LICENCE_PAGE_URL), states these terms. It was read on $(pin LICENCE_VERIFIED):

  Unless otherwise noted, the contents of the EasyList repository ( https://github.com/easylist )
  is dual licensed under the GNU General Public License version 3 of the License, or (at your
  option) any later version, and Creative Commons Attribution-ShareAlike 3.0 Unported, or (at your
  option) any later version. You may use and/or modify the files as permitted by either licence;
  if required, "The EasyList authors ( https://easylist.to/ )" should be attributed as the source
  of the material. All relevant licence files are included in the repository. Please be aware
  that files hosted externally and referenced in the repository, including but not limited to
  subscriptions other than EasyList, EasyPrivacy, EasyList Germany and EasyList Italy, may be
  available under other conditions; permission must be granted by the respective copyright
  holders to authorise the use of their material.

uniterm uses the Creative Commons Attribution-ShareAlike 3.0 Unported licence. The generated list
is an adaptation of EasyList and carries the same licence. It ships as a data file of its own,
apart from uniterm's source and its MIT licence. See NOTICE for the attribution and for what
was changed.

The text of the licence follows, as published at $(pin CC_BY_SA_URL).

----------------------------------------------------------------------------------------------

EOF
  cat "$legalcode"
} >"$license"

license_sha="$(sha256 "$license")"

if [ "$MODE" = "fetch" ]; then
  [ "$license_sha" = "$(pin LICENSE_SHA256)" ] || die "the licence file is $license_sha, and the pin says $(pin LICENSE_SHA256)."
fi

options="$(pin CONVERTER_OPTIONS)"

[ -n "$(pin CONVERTER_VERSION)" ] || die "starter-list.pin has no CONVERTER_VERSION."

output="$work/starter-list.json"
report="$work/report.txt"

# The tool is built and run the way make test-package runs Swift. The inputs are read in the pinned
# order.
(
  cd "$ROOT/Packages/UnitermKit"
  swift run --scratch-path "$SCRATCH" EasyListTool \
    --options "$options" --output "$output" --report "$report" "${inputs[@]}"
) | tee "$work/tool.txt"

version="$(sed -n 's/^converter \([0-9][0-9]*\)$/\1/p' "$work/tool.txt")"
[ "$version" = "$(pin CONVERTER_VERSION)" ] || die "the converter is version $version, and the pin says $(pin CONVERTER_VERSION)."

out_sha="$(sha256 "$output")"
out_bytes="$(wc -c <"$output" | tr -d ' ')"
out_rules="$(sed -n 's/^rules \([0-9][0-9]*\)$/\1/p' "$work/tool.txt")"

if [ "$MODE" = "--record" ]; then
  python3 -I - "$PIN_FILE" "$out_sha" "$out_bytes" "$out_rules" "$license_sha" <<'PY'
import sys

path, sha, size, rules, license_sha = sys.argv[1:6]
values = {"OUTPUT_SHA256": sha, "OUTPUT_BYTES": size, "OUTPUT_RULES": rules, "LICENSE_SHA256": license_sha}

with open(path) as handle:
    lines = handle.read().split("\n")

for index, line in enumerate(lines):
    key = line.split("=", 1)[0]
    if key in values:
        lines[index] = "%s=%s" % (key, values[key])

with open(path, "w") as handle:
    handle.write("\n".join(lines))
PY
else
  [ "$out_sha" = "$(pin OUTPUT_SHA256)" ] || die "the output is $out_sha, and the pin says $(pin OUTPUT_SHA256)."
  [ "$out_bytes" = "$(pin OUTPUT_BYTES)" ] || die "the output is $out_bytes bytes, and the pin says $(pin OUTPUT_BYTES)."
  [ "$out_rules" = "$(pin OUTPUT_RULES)" ] || die "the output has $out_rules rules, and the pin says $(pin OUTPUT_RULES)."
fi

# The sidecar lets a relaunch find the compiled list without reading the asset. Its keys come in
# one fixed order.
printf '{"sha256":"%s","bytes":%s,"rules":%s,"snapshot":"%s","converter":%s}\n' \
  "$out_sha" "$out_bytes" "$out_rules" "$commit" "$(pin CONVERTER_VERSION)" >"$work/meta.json"

cp "$output" "$RESOURCES/starter-list.json"
cp "$work/meta.json" "$RESOURCES/starter-list-meta.json"
cp "$license" "$NOTICES/LICENSE"
cp "$report" "$NOTICES/CONVERSION-REPORT.txt"

echo "Starter list written to $RESOURCES and $NOTICES"
