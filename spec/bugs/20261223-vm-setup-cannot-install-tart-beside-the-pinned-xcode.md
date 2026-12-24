# `make ui-test-setup UI_TEST_RUNNER=vm` cannot install Tart on a Mac that holds the pinned Xcode

**Status:** open
**Observed:** 2026-12-23, once, on macOS 27.3 with Xcode 26.6 and no Tart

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

Whether Homebrew refuses every formula or only one that builds from source was not checked. The run had fetched
`softnet` and `tart` before the refusal.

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
