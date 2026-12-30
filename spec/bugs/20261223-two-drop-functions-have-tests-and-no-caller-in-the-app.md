# Two drop functions have tests and no caller in the app

**Status:** fixed 2026-12-29
**Fixed:** 2026-12-29
**Observed:** 2026-12-23, by reading the code while writing hand checks
**Estimate:** large; no open design decisions. The user chose to remove everything the app cannot reach.

## Observed

`replaceSource(withDropped:)` and `raiseRefusedDropBanner(_:)` in
`Packages/UnitermKit/Sources/AppletKit/SourceReplacing.swift` have no caller under `App/` or
`Packages/UnitermKit/Sources/`. A search for either name there finds only the two definitions and one doc comment.

About 90 calls in the package tests go through `replaceSource(withDropped:)`, in the image, map, data, and text
viewer tests and in `WindowKitTests`. `LoadFailureBannerTests` calls `raiseRefusedDropBanner` twice.

## The path a real drop takes

Each viewer's view calls its `onDrop` closure from `performDragOperation`. The applet sets that closure to
`handleDrop`, in its `+Tabs.swift` file. `handleDrop` calls `addTabs(dropped:)`, which opens each dropped file as a
tab. The image, map, data, and text viewers all do this. None of them reaches `replaceSource(withDropped:)`.

## Why it matters

The tests that call `replaceSource(withDropped:)` prove a swap that a drop no longer makes. Some of them may still
prove what Open does, since both share `startChosenSwap`. Which tests have a twin on the tab path was not checked. The
doc comment on `replaceSource(withChosen:)` still says the dropped variant posts the warning "for a drop".

## Repro

1. Run `grep -rn -E "withDropped|raiseRefusedDropBanner" App Packages/UnitermKit/Sources`.

Expected: a caller in a drop handler. Actual: the definitions and one doc comment.

## Fix

One design call: what the tests should go through.

- Move each test to `handleDrop` or to `replaceSource(withChosen:)`, by what it proves, and delete the two functions.
  A test with a twin on that path is retired.
- Keep the functions as the tests' entry point, and say so in their doc comments. The tests then prove a path the app
  does not take.

## Verified 2026-12-28

The two functions have no caller in the app. A search of `App` and the package sources finds none. With both removed
for a probe, `scripts/run-ui-tests-in-vm.sh build` passed. The probe was then undone.

The dead code is wider than the two functions. This was traced, not run.

- Every `SourceReplacing` applet is also `TabAdding`: the data, map, text, and image viewers, each through
  `TabNavigating`.
- So `SourceOpening.open` returns at its `TabAdding` branch. Its later call to `replaceSource(withChosen:)` and to
  `reportChosenLoadFailure` never runs. The first fix below cannot move tests to `replaceSource(withChosen:)` as a
  live path, and Open no longer shares `startChosenSwap`.
- `startChosenSwap` has no other caller. The viewers never raise the pane's banner for a failed or refused file.
- The aside load under it is still live. A program's send reaches it through `replaceSource(withSent:)`.

## Is it a bug?

No user of the shipping app is affected. A drop adds tabs, which is what UTERM-062 decided. The defect is in the code
and tests only.

- The doc comments at `SourceReplacing.swift` lines 20 to 24, 170 to 171, and 184 to 185 say a drop goes through this
  path. It does not.
- The testing standard says to test through the boundary callers use and not to add test-only exports
  (`practices/testing.md`, "What a Test Proves"). About 85 test lines go through an entry point the app does not call.

The case for leaving it: the tests still exercise the live aside load, and the extra code harms no one. That holds for
tests of the load itself. It fails for tests of the drop warning, the banner, and the chosen swap, which prove behavior
the app cannot show.

## Open decisions

1. Remove only the two named functions, or the whole unreachable chosen-file path with them. The wider removal takes
   out the viewers' use of the failed-load banner, and the user chose a banner for a refused drop on 2026-12-06
   (UTERM-017 Decision Log). No viewer refuses a drop of several files since UTERM-062.
2. For each test, retire it or move it to `addTabs(dropped:)` or `replaceSource(withSent:)`, by what it proves. Which
   tests already have a twin there was not checked.

## Fix, 2026-12-29

Removed what the app cannot reach, and moved or retired the tests that used it.

- `SourceReplacing.swift`: `replaceSource(withDropped:)`, `replaceSource(withChosen:)`, `raiseRefusedDropBanner`,
  `reportChosenLoadFailure`, `clearLoadFailure`, and the chosen swap under them are gone. So are the `sourceSwap` and
  `shownSourceName` requirements, `SourceSwap.swift`, and `UncheckedSourceStart`. The pane-local Open is offered only
  to an applet that adds a tab for each file, and the doc comments say a chosen or dropped file opens a tab.
- The pane's banner stays, since the browser raises it for a dismissed dialog and a rebuilt tab. Its "file did not
  open" and "drop refused" notices, the "Still showing" line, and the Choose Another button are gone, in
  `LoadFailureNotice.swift`, `PaneFrameView.swift`, and `MainWindowController.swift`. The earlier note that the wider
  removal "takes out the viewers' use of the failed-load banner" was right. The banner itself was never unreachable.
- Tests: 22 are retired, each with a twin on the send path or proving only the removed code. The rest of the about 85
  calls now go through `replaceSource(withSent:)`, the entry a program's send uses, which runs the same aside load.
  The Open tests go through an applet that adds tabs.

One bug turned up and is fixed in the same change. In the data viewer, a restore that waited behind a failed send
cancelled the load that had already failed, so the pane posted no warning for the sent file.
`testAFailedSendStillLetsAPendingStartRestoreTheOldFile` failed for that reason once it went through the send, and
passes with the fix in `DataViewerApplet+Aside.swift`.

Not touched: the pane-level `beginAsideLoad` and the two-argument `replaceSource(withSent:)`. The app calls the
form that names a tab. Whether those two still have a caller in the app was not traced.

Checked in the test VM: the full package suite, 9,327 tests with 50 skipped and no failure. The data, image, map, and
text viewer UI classes, `FileOpenUITests`, and the browser's dismissed-dialog banner test passed.
