#!/usr/bin/env bash
#
# Builds GhosttyKit.xcframework and Ghostty's resources from the commit pinned in ghostty.pin.
#
# Usage:
#   scripts/build-ghostty.sh          build the pinned artifact when it is missing, then link it
#   scripts/build-ghostty.sh verify   check that the linked artifact matches the pin and the toolchain
#   scripts/build-ghostty.sh path     print the directory of the artifact for the current pin
#   scripts/build-ghostty.sh tree-hash  print the source tree hash for GHOSTTY_COMMIT
#   scripts/build-ghostty.sh zig      print the path of the pinned Zig, downloading it when missing
#   scripts/build-ghostty.sh test     run the Zig tests that the patches add, against the patched source
#
# Bumping the pin: set GHOSTTY_TAG and GHOSTTY_COMMIT in ghostty.pin, run `tree-hash` and record its
# output as GHOSTTY_TREE_SHA256, then update the toolchain fields. A build fails when the extracted
# source does not hash to GHOSTTY_TREE_SHA256.
#
# The build.zig.zon of Ghostty's translate_c package names the aro commit and hash. When a bump changes
# them, push that commit from codeberg.org/ziglang/arocc to the mirror, then set ARO_COMMIT and ARO_HASH.
# A stale pair does not fail the build. Zig then fetches aro from Codeberg.
#
# Layout under $GHOSTTY_CACHE_DIR (default .cache/ghostty in the main checkout):
#   dl/<commit>.tar.gz     the Ghostty source for the pinned commit
#   zig/<version>/         the pinned Zig, downloaded from ziglang.org and checked against ZIG_SHA256
#   zig-global/            Zig's global package cache, kept so a cold rebuild needs no network
#   artifacts/<key>/       finished artifacts. A directory appears here only by an atomic rename.
#   tmp/                   scratch space for builds in progress
#   lock/                  held while a build runs, so concurrent builds serialize
#
# The key is the Ghostty commit, the Zig version, the Xcode and SDK versions, the zig build options,
# and the patches.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
PIN_FILE="${GHOSTTY_PIN_FILE:-$ROOT/ghostty.pin}"
# Every worktree of a clone shares the main checkout's cache, so a new worktree neither rebuilds
# Ghostty nor fetches its packages. `git worktree list` names the main checkout first. A copy with
# no git, such as a source tarball, keeps its cache in its own root.
if [[ -n "${GHOSTTY_CACHE_DIR:-}" ]]; then
  CACHE="$GHOSTTY_CACHE_DIR"
elif MAIN_CHECKOUT="$(git -C "$ROOT" worktree list --porcelain 2>/dev/null | sed -n '1s/^worktree //p')" &&
  [[ -n "$MAIN_CHECKOUT" ]]; then
  CACHE="$MAIN_CHECKOUT/.cache/ghostty"
else
  CACHE="$ROOT/.cache/ghostty"
fi
LINK_DIR="${GHOSTTY_LINK_DIR:-$ROOT/Packages/UnitermKit/Frameworks}"
OFFLINE="${GHOSTTY_OFFLINE:-0}"
LOCK_WAIT_SECONDS="${GHOSTTY_LOCK_WAIT_SECONDS:-1800}"

die() {
  echo "error: $*" >&2
  exit 1
}

read_pin() {
  [ -f "$PIN_FILE" ] || die "pin file not found: $PIN_FILE"
  GHOSTTY_TAG="" GHOSTTY_COMMIT="" ZIG_VERSION="" ZIG_SHA256="" XCODE_VERSION="" XCODE_BUILD=""
  SDK_VERSION="" ARO_COMMIT="" ARO_HASH=""
  # shellcheck disable=SC1090
  . "$PIN_FILE"
  for name in GHOSTTY_TAG GHOSTTY_COMMIT ZIG_VERSION ZIG_SHA256 XCODE_VERSION XCODE_BUILD SDK_VERSION \
    ARO_COMMIT ARO_HASH; do
    [ -n "${!name}" ] || die "$PIN_FILE does not set $name"
  done
}

read_toolchain() {
  local xcode_out
  xcode_out="$(xcodebuild -version 2>/dev/null)" || die "xcodebuild -version failed. Select Xcode $XCODE_VERSION."
  INSTALLED_XCODE_VERSION="$(printf '%s\n' "$xcode_out" | awk '/^Xcode/ { print $2 }')"
  INSTALLED_XCODE_BUILD="$(printf '%s\n' "$xcode_out" | awk '/^Build version/ { print $3 }')"
  INSTALLED_SDK_VERSION="$(xcrun -sdk macosx --show-sdk-version 2>/dev/null)" ||
    die "xcrun could not report the macOS SDK version."
}

# Xcode and the SDK must match what the pin was built with.
check_toolchain() {
  if [ "$INSTALLED_XCODE_BUILD" != "$XCODE_BUILD" ] || [ "$INSTALLED_SDK_VERSION" != "$SDK_VERSION" ]; then
    die "ghostty.pin was built with Xcode $XCODE_VERSION ($XCODE_BUILD) and SDK $SDK_VERSION. Installed: Xcode $INSTALLED_XCODE_VERSION ($INSTALLED_XCODE_BUILD), SDK $INSTALLED_SDK_VERSION. Select Xcode $XCODE_VERSION, or bump ghostty.pin together with a Ghostty pin bump."
  fi
}

# Zig is needed only to build. The build uses the Zig that ghostty.pin names, from the cache, and
# never one on PATH. Callers hold the build lock, so two builds never unpack Zig into one place.
ensure_zig() {
  ZIG_HOME="$CACHE/zig/$ZIG_VERSION"
  ZIG="$ZIG_HOME/zig"

  if [ ! -x "$ZIG" ]; then
    [ "$(uname -m)" = "arm64" ] ||
      die "ghostty.pin names the aarch64 macOS build of Zig, and this machine is $(uname -m)."
    [ "$OFFLINE" = "1" ] && die "GHOSTTY_OFFLINE=1, and Zig $ZIG_VERSION is not cached in $CACHE/zig."

    local archive="zig-aarch64-macos-$ZIG_VERSION.tar.xz"
    mkdir -p "$CACHE/zig" "$CACHE/tmp"
    local scratch
    scratch="$(mktemp -d "$CACHE/tmp/zig.XXXXXX")"

    echo "Fetching Zig $ZIG_VERSION."
    if ! curl --fail --silent --show-error --location --output "$scratch/$archive" \
      "https://ziglang.org/download/$ZIG_VERSION/$archive"; then
      rm -rf "$scratch"
      die "could not download Zig $ZIG_VERSION."
    fi

    if ! echo "$ZIG_SHA256  $scratch/$archive" | shasum -a 256 --check --status; then
      rm -rf "$scratch"
      die "the Zig $ZIG_VERSION download does not match ZIG_SHA256 in ghostty.pin."
    fi

    tar -xJf "$scratch/$archive" -C "$scratch" || {
      rm -rf "$scratch"
      die "could not unpack Zig $ZIG_VERSION."
    }

    # The rename is the commit point, so a directory under zig/ is always a complete Zig.
    rm -rf "$ZIG_HOME"
    mv "$scratch/zig-aarch64-macos-$ZIG_VERSION" "$ZIG_HOME"
    rm -rf "$scratch"
  fi

  local version
  version="$("$ZIG" version)" || die "$ZIG does not run."
  [ "$version" = "$ZIG_VERSION" ] ||
    die "$ZIG reports version $version, but ghostty.pin requires $ZIG_VERSION."
}

# The options passed to zig build. They change what the library contains, so the cache key and the
# manifest cover them, and an edit here rebuilds on every machine that has an older artifact.
set_build_options() {
  BUILD_OPTIONS=(
    -Doptimize=ReleaseFast
    -Demit-xcframework=true
    -Dxcframework-target=native
    -Demit-macos-app=false
    -Dversion-string="${GHOSTTY_TAG#v}"
    # Ghostty's crash reporter takes a fault before macOS does and leaves no macOS crash report.
    # With it off, a crash of uniterm lands in ~/Library/Logs/DiagnosticReports like any other.
    -Dsentry=false
  )
}

compute_key() {
  set_build_options
  local options_digest
  options_digest="$(printf '%s\n' "${BUILD_OPTIONS[@]}" | shasum -a 256 | awk '{ print substr($1, 1, 8) }')"
  local patch_digest=""
  if [ -d "$ROOT/ThirdParty/ghostty-patches" ]; then
    local patches=()
    while IFS= read -r -d '' patch; do
      patches+=("$patch")
    done < <(find "$ROOT/ThirdParty/ghostty-patches" -type f -name '*.patch' -print0 | LC_ALL=C sort -z)
    if [ ${#patches[@]} -gt 0 ]; then
      patch_digest="-$(
        (
          cd "$ROOT/ThirdParty/ghostty-patches"
          for patch in "${patches[@]}"; do
            printf '%s\n' "$(basename "$patch")"
            shasum -a 256 < "$patch"
          done
        ) | shasum -a 256 | awk '{ print substr($1, 1, 8) }'
      )"
    fi
  fi
  KEY="${GHOSTTY_COMMIT:0:12}-zig${ZIG_VERSION}-xcode${XCODE_BUILD}-sdk${SDK_VERSION}-opts${options_digest}${patch_digest}"
  ARTIFACT="$CACHE/artifacts/$KEY"
}

manifest_value() {
  sed -n "s/^$2=//p" "$1" | head -n 1
}

# The manifest must agree with the pin and with the installed toolchain.
check_manifest() {
  local manifest="$ARTIFACT/manifest"
  [ -f "$manifest" ] || die "artifact $KEY has no manifest. Run make build."

  local expected_pairs=(
    "GHOSTTY_COMMIT=$GHOSTTY_COMMIT"
    "ZIG_VERSION=$ZIG_VERSION"
    "XCODE_VERSION=$XCODE_VERSION"
    "XCODE_BUILD=$XCODE_BUILD"
    "SDK_VERSION=$SDK_VERSION"
    "BUILD_OPTIONS=${BUILD_OPTIONS[*]}"
  )
  local pair name want got
  for pair in "${expected_pairs[@]}"; do
    name="${pair%%=*}"
    want="${pair#*=}"
    got="$(manifest_value "$manifest" "$name")"
    if [ "$got" != "$want" ]; then
      die "libghostty manifest records $name=$got, but the pin and toolchain say $want. The artifact was built with Xcode $(manifest_value "$manifest" XCODE_VERSION) ($(manifest_value "$manifest" XCODE_BUILD)). Run make build."
    fi
  done

  [ -d "$ARTIFACT/GhosttyKit.xcframework" ] || die "artifact $KEY has no GhosttyKit.xcframework. Run make build."
  [ -d "$ARTIFACT/share/ghostty" ] || die "artifact $KEY has no shell-integration resources. Run make build."
  [ -d "$ARTIFACT/share/terminfo" ] || die "artifact $KEY has no terminfo. Run make build."
}

link_artifact() {
  mkdir -p "$LINK_DIR"
  ln -sfn "$ARTIFACT/GhosttyKit.xcframework" "$LINK_DIR/GhosttyKit.xcframework"
  ln -sfn "$ARTIFACT/share" "$LINK_DIR/GhosttyResources"
}

# The lock is a flock on an open file descriptor. The kernel drops it when the last process holding
# the descriptor exits, even after kill -9, so there is no stale lock to take over. Build children
# inherit the descriptor, which keeps the lock while any of them still runs.
acquire_lock() {
  mkdir -p "$CACHE"
  exec 9>"$CACHE/build.lock"
  python3 -c '
import fcntl, sys, time
deadline = time.monotonic() + float(sys.argv[1])
announced = False
while True:
    try:
        fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)
        break
    except BlockingIOError:
        if time.monotonic() >= deadline:
            print("error: timed out waiting for another Ghostty build to finish.", file=sys.stderr)
            sys.exit(1)
        if not announced:
            print("Waiting for another Ghostty build to finish.")
            announced = True
        time.sleep(1)
' "$LOCK_WAIT_SECONDS"
}

WORK=""

cleanup() {
  if [ -n "$WORK" ] && [ -d "$WORK" ]; then
    rm -rf "$WORK"
  fi
}

# Leftovers from builds that were killed. Only called while holding the build lock, so no live
# build owns them.
remove_stale_work() {
  local stale
  for stale in "$CACHE"/tmp/build.* "$CACHE"/tmp/zig.*; do
    [ -d "$stale" ] || continue
    echo "Removing leftover build directory $(basename "$stale")."
    rm -rf "$stale"
  done
}

FETCHED=0

fetch_source() {
  local tarball="$CACHE/dl/$GHOSTTY_COMMIT.tar.gz"
  [ -f "$tarball" ] && return 0
  [ "$OFFLINE" = "1" ] && die "GHOSTTY_OFFLINE=1, and the Ghostty source for $GHOSTTY_COMMIT is not cached."

  mkdir -p "$CACHE/dl"
  local partial="$tarball.$$.partial"
  echo "Fetching Ghostty $GHOSTTY_TAG ($GHOSTTY_COMMIT)."
  curl --fail --silent --show-error --location \
    --output "$partial" \
    "https://codeload.github.com/ghostty-org/ghostty/tar.gz/$GHOSTTY_COMMIT"
  mv "$partial" "$tarball"
  FETCHED=1
}

# One hash over the extracted tree: every file's sha256 and every symlink's target, sorted. It
# does not depend on how the archive was compressed or ordered, so it holds if codeload
# regenerates the tarball bytes.
tree_hash() {
  (
    cd "$1"
    {
      find . -type f -exec shasum -a 256 {} +
      find . -type l -exec sh -c 'for link; do printf "link %s %s\n" "$link" "$(readlink "$link")"; done' sh {} +
    } | LC_ALL=C sort | shasum -a 256 | awk '{ print $1 }'
  )
}

# Source files that begin with .git are skipped, since Ghostty's build never reads them. The tree
# hash covers the tree without them.
extract_source() {
  mkdir -p "$1"
  tar -xzf "$CACHE/dl/$GHOSTTY_COMMIT.tar.gz" -C "$1" --strip-components=1 \
    --exclude='.gitmodules' --exclude='.gitattributes' --exclude='.gitignore' --exclude='.git'
}

verify_source() {
  local actual
  actual="$(tree_hash "$1")"
  if [ "$actual" != "${GHOSTTY_TREE_SHA256:-}" ]; then
    if [ "$FETCHED" = "1" ]; then
      rm -f "$CACHE/dl/$GHOSTTY_COMMIT.tar.gz"
    fi
    die "the Ghostty source for $GHOSTTY_COMMIT hashes to $actual, but ghostty.pin expects ${GHOSTTY_TREE_SHA256:-nothing}. The cached source is not what the pin names."
  fi
}

# Prints the tree hash for the pinned commit. Run it after bumping GHOSTTY_COMMIT, and record the
# result as GHOSTTY_TREE_SHA256 in ghostty.pin.
print_tree_hash() {
  fetch_source
  mkdir -p "$CACHE/tmp"
  WORK="$(mktemp -d "$CACHE/tmp/hash.XXXXXX")"
  extract_source "$WORK/src"
  tree_hash "$WORK/src"
}

# Puts aro in Zig's package cache from the mirror. Zig looks a package up there by its hash before it
# uses the package's URL, so the build then never contacts Codeberg for it.
#
# A failure here is not fatal, since Zig can still fetch aro from Codeberg.
fetch_aro() {
  [ "$OFFLINE" = "1" ] && return 0
  [ -f "$CACHE/zig-global/p/$ARO_HASH.tar.gz" ] && return 0

  echo "Fetching aro from its mirror."
  local fetched
  if ! fetched="$(ZIG_GLOBAL_CACHE_DIR="$CACHE/zig-global" "$ZIG" fetch \
    "git+https://github.com/space-armada/arocc#$ARO_COMMIT")"; then
    echo "warning: could not fetch aro from its mirror. The build will try Codeberg." >&2
  elif [ "$fetched" != "$ARO_HASH" ]; then
    echo "warning: aro at $ARO_COMMIT hashes to $fetched, but ghostty.pin says $ARO_HASH. The build will try Codeberg." >&2
  fi
}

# Makes the scratch space for a build, with the verified and patched source in $WORK/src. The caller
# holds the build lock.
prepare_source() {
  fetch_source

  mkdir -p "$CACHE/tmp" "$CACHE/zig-global" "$CACHE/artifacts"
  remove_stale_work
  fetch_aro
  WORK="$(mktemp -d "$CACHE/tmp/build.XXXXXX")"

  extract_source "$WORK/src"
  verify_source "$WORK/src"

  if [ -d "$ROOT/ThirdParty/ghostty-patches" ]; then
    echo "Applying Ghostty patches."
    for patch in "$ROOT/ThirdParty/ghostty-patches"/*.patch; do
      [ -f "$patch" ] || continue
      echo "Applying $(basename "$patch")."
      (cd "$WORK/src" && patch -p1 -i "$patch") || die "patch $(basename "$patch") failed."
    done
  fi
}

# Runs every test that a patch adds, and Ghostty's own tests that its C header agrees with its Zig
# types, which a patch can break. Ghostty's other tests are its own to pass. One of them fails in the
# plain pinned source too.
#
# A filter that matches nothing passes, so each name is then looked up in the list that the test
# program prints as it runs them.
test_patches() {
  local header_test="ghostty.h"
  local names=() name
  while IFS= read -r name; do
    names+=("$name")
  done < <(sed -n 's/^+test "\(.*\)" {$/\1/p' "$ROOT/ThirdParty/ghostty-patches"/*.patch)
  [ ${#names[@]} -gt 0 ] || die "no patch in ThirdParty/ghostty-patches adds a test."

  local filters=("-Dtest-filter=$header_test")
  for name in "${names[@]}"; do filters+=("-Dtest-filter=$name"); done

  prepare_source

  echo "Running the ${#names[@]} tests that the patches add. This takes a few minutes."
  (
    cd "$WORK/src"
    ZIG_GLOBAL_CACHE_DIR="$CACHE/zig-global" "$ZIG" build test \
      --cache-dir "$WORK/zig-cache" \
      --prefix "$WORK/prefix" \
      -Demit-test-exe=true \
      -Demit-macos-app=false \
      -Dversion-string="${GHOSTTY_TAG#v}" \
      -Dsentry=false \
      "${filters[@]}"
  ) || die "a test of the Ghostty patches failed."

  local ran="$WORK/ran"
  (cd "$WORK/src" && "$WORK/prefix/bin/ghostty-test") >"$ran" 2>&1 || {
    cat "$ran" >&2
    die "a test of the Ghostty patches failed."
  }
  for name in "${names[@]}"; do
    grep -qF ".test.$name..." "$ran" || die "the test \"$name\" did not run."
  done
  grep -qF ".test.$header_test" "$ran" || die "no test of ghostty.h ran."

  echo "Ghostty patch tests passed."
}

build() {
  prepare_source

  local proxy_env=()
  if [ "$OFFLINE" = "1" ]; then
    # A dead proxy makes any attempt to fetch a package fail at once.
    proxy_env=(
      http_proxy=http://127.0.0.1:9 https_proxy=http://127.0.0.1:9
      HTTP_PROXY=http://127.0.0.1:9 HTTPS_PROXY=http://127.0.0.1:9
    )
  fi

  # The build runs without git, so Zig is given the version explicitly.
  echo "Building GhosttyKit for $KEY. This takes a few minutes."
  (
    cd "$WORK/src"
    env ${proxy_env[@]+"${proxy_env[@]}"} \
      ZIG_GLOBAL_CACHE_DIR="$CACHE/zig-global" \
      "$ZIG" build \
      --cache-dir "$WORK/zig-cache" \
      --prefix "$WORK/prefix" \
      "${BUILD_OPTIONS[@]}"
  )

  local built="$WORK/src/macos/GhosttyKit.xcframework"
  [ -d "$built" ] || die "zig build did not produce GhosttyKit.xcframework."
  [ -d "$WORK/prefix/share/ghostty" ] || die "zig build did not install shell-integration resources."
  [ -d "$WORK/prefix/share/terminfo" ] || die "zig build did not install terminfo."

  mkdir -p "$WORK/out/share"
  mv "$built" "$WORK/out/GhosttyKit.xcframework"
  mv "$WORK/prefix/share/ghostty" "$WORK/out/share/ghostty"
  mv "$WORK/prefix/share/terminfo" "$WORK/out/share/terminfo"

  cat >"$WORK/out/manifest" <<EOF
GHOSTTY_TAG=$GHOSTTY_TAG
GHOSTTY_COMMIT=$GHOSTTY_COMMIT
ZIG_VERSION=$ZIG_VERSION
XCODE_VERSION=$XCODE_VERSION
XCODE_BUILD=$XCODE_BUILD
SDK_VERSION=$SDK_VERSION
BUILD_OPTIONS=${BUILD_OPTIONS[*]}
BUILT_AT=$(date -u +%Y-%m-%dT%H:%M:%SZ)
EOF

  # The rename is the commit point. A directory under a valid key is always complete.
  [ ! -e "$ARTIFACT" ] || die "$ARTIFACT appeared during the build. Run make build again."
  mv "$WORK/out" "$ARTIFACT"
}

main() {
  local mode="${1:-build}"
  read_pin
  read_toolchain
  check_toolchain
  compute_key

  case "$mode" in
  path)
    echo "$ARTIFACT"
    ;;
  tree-hash)
    trap cleanup EXIT
    print_tree_hash
    ;;
  verify)
    [ -d "$ARTIFACT" ] || die "GhosttyKit is not built. Run make build."
    check_manifest
    [ -e "$LINK_DIR/GhosttyKit.xcframework" ] || die "GhosttyKit.xcframework is not linked. Run make build."
    local target
    target="$(cd "$LINK_DIR/GhosttyKit.xcframework" && pwd -P)"
    [ "$target" = "$(cd "$ARTIFACT/GhosttyKit.xcframework" && pwd -P)" ] ||
      die "GhosttyKit.xcframework links a stale artifact. Run make build."
    ;;
  zig)
    # Only the path goes to stdout, so a caller can capture it.
    {
      acquire_lock
      ensure_zig
    } >&2
    echo "$ZIG"
    ;;
  test)
    trap cleanup EXIT
    trap 'exit 130' INT TERM
    acquire_lock
    ensure_zig
    test_patches
    ;;
  build)
    if [ ! -d "$ARTIFACT" ]; then
      trap cleanup EXIT
      trap 'exit 130' INT TERM
      acquire_lock
      # Another process may have finished the same build while this one waited.
      if [ ! -d "$ARTIFACT" ]; then
        ensure_zig
        build
      fi
    fi
    check_manifest
    link_artifact
    echo "GhosttyKit ready: $KEY"
    ;;
  *)
    die "unknown mode: $mode"
    ;;
  esac
}

main "$@"
