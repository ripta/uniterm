# A package test run can test the old Ghostty after a patch changes

**Status:** open
**Validation:** reproduced in the UI test VM on 2026-12-28

## Observed

After the set of Ghostty patches changes, `make test-package-select` can run a test binary that still holds the other
library. The run says `GhosttyKit ready` with the right key, builds in 1.6 seconds, and links nothing. A test then
passes or fails for code that is not in the tree.

It misled a check of a real fix. Two tests that hang without a patch passed with the patch removed, three times. Once a
change to a test file forced a link, both hung as they should.

## Expected

A test run tests the Ghostty that the tree names. `scripts/build-ghostty.sh` keys each library by its patches for that
reason.

## Cause

`link_artifact` in `scripts/build-ghostty.sh` points `Packages/UnitermKit/Frameworks/GhosttyKit.xcframework` at the
artifact for the key. SwiftPM did not link again when that link moved to another artifact. Why it missed the change was
not traced.

## Repro

1. Run a package test in `TerminalSurfaceTests` with all patches in `ThirdParty/ghostty-patches`.
2. Move the last patch out of the folder, and run the same test again.
3. Expected: the log has a `Linking UnitermKitPackageTests` line. Actual: `Build complete!`, with no such line.

A CI job that starts from an empty build folder is not affected. The app's Xcode build was not checked.

## Workaround

Change a test file before the run, and look for the `Linking` line.
