# `make ui-test-setup UI_TEST_RUNNER=vm` cannot install Tart on a Mac that holds the pinned Xcode

**Status:** fixed 2026-12-29
**Fixed:** 2026-12-29
**Observed:** 2026-12-23, once, on macOS 27.3 with Xcode 26.6 and no Tart
**Estimate:** medium; no open design decisions. When Homebrew refuses, setup installs the pinned release itself.

## Observed

`make ui-test-setup UI_TEST_RUNNER=vm` printed "Installing Tart with Homebrew." and stopped with exit 2:

```
Error: Your Xcode (26.6) at /Applications/Xcode.app is too outdated.

Please update to Xcode 27.0 (or delete it).
Error: Your Command Line Tools are too outdated.
```

No choice was saved. The machine cannot run UI tests in the VM until Tart is installed some other way.

## Cause

`install_tart` in `scripts/ui-test-setup.sh` runs `brew install openai/tools/tart`. Homebrew refuses an install on
this macOS while the Xcode in `/Applications` is older than 27.0. `ghostty.pin` pins `XCODE_VERSION=26.6`, and the
build fails when Xcode differs from the pin. So a Mac set up to build uniterm is a Mac where this install is refused.

The run had fetched `softnet` and `tart` before the refusal. "Is it a bug?" below narrows the cause: only an install
without a bottle is refused, and Homebrew reads the version of the selected Xcode.

## Repro

1. On macOS 27 with Xcode 26.6 in `/Applications` and no `tart` on `PATH`, run
   `make ui-test-setup UI_TEST_RUNNER=vm`.

Expected: Tart installs and the choice is saved. Actual: the refusal above. `README.md` "Where UI tests run" says the
VM choice "needs no Xcode or newer bash".

## Fix

One design call: how setup gets Tart on such a Mac.

- Setup downloads Tart's release archive itself, checks its hash against a pinned value, and installs it under the
  user's home. It no longer depends on Homebrew's view of Xcode.
- Setup stops with its own message that says Homebrew refused, and names the manual install. The README's claim is
  corrected to match.
- The pin moves to Xcode 27. That changes the toolchain for every build, far beyond this bug.

## Workarounds

Install Tart by hand. On 2026-12-23 Tart 2.43.0 was unpacked from Homebrew's cached archive into a folder under the
user's home, after its SHA-256 matched the formula's. A small script on `PATH` named `tart` runs it. Setup then went
on, since `install_tart` returns at once when `tart` is on `PATH`, and the VM built and ran UI tests. `softnet` was
not installed.

## Is it a bug?

Yes, a minor one, in developer tooling only. The app is not affected. Checked on 2026-12-28 against the code and the
source of Homebrew 7.0.22.

- The header of `scripts/ui-test-setup.sh` says "For vm it installs Tart when it is missing". `README.md` "Where UI
  tests run" says setup "installs Tart with Homebrew when it is missing". Neither holds on such a Mac.
- The README line "The machine needs no Xcode or newer bash" is not broken as worded. It says Xcode is not required.
  It does not say an older one is harmless.
- It hits a contributor on macOS 27 with no `tart` on `PATH` and an older Xcode than 27.0, who chooses `vm`. The first
  UI run on a machine with no saved choice leads there too.
- The harm is a failed setup with no saved choice. Nothing is lost. A manual install is needed.
- The case for harmless is that Homebrew refuses, not uniterm, and it says what to do. `README.md` also lists macOS 26
  for the build, where Xcode 26.6 passes the check. It fails because Homebrew's advice is to update or delete the Xcode
  that the build pins. The macOS 26 prerequisite is for `host`, and the `vm` text names no macOS version.

Traced in Homebrew's source, not run:

- `tart` and `softnet` in `openai/tools` have no bottle. Homebrew then takes its build-from-source path, although the
  formulae only copy a prebuilt archive (`formula_installer.rb`, `pour_bottle?` and `install`).
- That path fails on `check_xcode_minimum_version`. The minimum on macOS 27 is 27.0, and on macOS 26 it is 26.0
  (`os/mac/xcode/versions.rb`). A Mac with no Xcode passes.
- The version checked is the one `xcode-select -print-path` selects, or `/Applications/Xcode.app` when the Command Line
  Tools are selected. `bin/brew` drops `DEVELOPER_DIR`, so setup cannot point Homebrew elsewhere for one command.
- Command Line Tools older than 27.0 are refused on the same path. The observed output shows that second error too.
  Updating them is an ordinary step for the user. Getting past the Xcode check alone would not have been enough there.
- Homebrew's local list of core formulae and casks holds neither `tart` nor `softnet`.

Read on the Mac used for this check, which has no Xcode in `/Applications`: its Tart 2.43.0 receipt says
`poured_from_bottle: false` and `xcode: null`. So the same formula installed there, on the source path.

Not run: the refusal itself. It needs macOS 27 with an older Xcode, and nothing was installed.

## Design decision

How setup gets Tart when Homebrew refuses it. The options under "Fix" stand, with these notes.

- A download by setup is the only one that keeps the promise on such a Mac. It also removes the `softnet` trust step of
  [the other install bug](20261223-vm-setup-stops-when-homebrew-does-not-trust-tarts-dependency.md), so the two are best
  decided together. uniterm would then pin a Tart version and hash and update them itself.
  `scripts/run-ui-tests-in-vm.sh` would have to find that `tart` too, since it looks only on `PATH` and in
  `/opt/homebrew/bin`. No script in the repo uses `softnet`.
- A message from setup leaves the install to the user, and narrows what the README and the script header promise.
- Moving the pin to Xcode 27 changes the toolchain of every build.

## Fix, 2026-12-29

When `brew install openai/tools/tart` fails, `install_tart` in `scripts/ui-test-setup.sh` now downloads the release
that the new `tart.pin` names, checks its SHA-256, and installs it in `~/.local/share/uniterm/tart`. A download whose
hash differs installs nothing. `scripts/ui-test-vm-pool.sh` names that folder, and `scripts/run-ui-tests-in-vm.sh`
puts its `bin` on `PATH` after Homebrew's, so a Tart from Homebrew wins. `README.md` "Where UI tests run" says so.

The refusal itself was not rerun. It needs macOS 27 with an Xcode older than 27.0. It was confirmed in the source of
Homebrew 7.0.22: `check_xcode_minimum_version` is among `fatal_build_from_source_checks`, and nothing skips it.

Checked: the fixture in `scripts/test-ci.sh` failed with the refusal before the fix. A run with a `brew` that always
fails downloaded the real Tart 2.43.0 archive, matched the pinned hash, and found the `uniterm-ui` VM with it. One UI
class ran in the VM through the changed run script.
