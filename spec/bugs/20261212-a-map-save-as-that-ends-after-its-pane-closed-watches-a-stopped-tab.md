# A map Save As that ends after its pane closed watches a stopped tab

**Status:** fixed 2026-12-16
**Fixed:** 2026-12-16
**Estimate:** small; no open design decisions (see "Fix 2026-12-16")
**Observed:** 2026-12-12, by a critic in a bug sweep, while it checked the fix for a map save that fails after its
pane closed

## Observed

The user chooses Save As on a map, picks a place, and closes the pane while the write runs. The write succeeds. The
closed tab then goes on as if it were open.

- `saveAs` in `MapViewerApplet.swift`, near lines 1604 to 1613, sets `record.path`, `record.bookmark`, and
  `record.startDirectory`. It then calls `watch(url)` and `refresh()`.
- `refresh` returns at its own `closed` check, near line 999.
- `watch` starts a new `FileWatcher` on a tab that `shutDown` already stopped, near line 911.

By the trace this is harmless and bounded. The watcher's callback returns at the `closed` check in
`fileChangedOnDisk`, near line 1722. The watcher ends when the tab is freed, which follows the save's task.

One visible effect is possible. The pane's description is taken at close, before `record` changes. So Reopen brings
back the old path, not the file the user just saved to.

## Repro

Not run. The expected steps:

1. Open a map, and choose Save As to a slow volume.
2. Close the pane while the write runs.
3. Let the write succeed.
4. Choose Reopen Closed Pane.

Expected: nothing on a closed tab starts, and the reopened pane shows the saved file. Actual, by the trace: a file
watcher starts on the stopped tab, and the reopened pane shows the old path.

## Fix

Check `closed` after the write returns in `saveAs`, and skip the watcher. The reopened path needs one design call:
whether a Save As that lands after the close should change what Reopen brings back.

## Fix 2026-12-16

A regression test reproduced it. A Save As held its write, the pane closed, and the write then succeeded. The closed
tab took the new file as its own, and the code went on to start its watcher.

The Reopen question needed no new rule. Reopen takes the pane's description when the pane closes
(`MainWindowController.describeAndClose`), so nothing reads the tab's record after the close. Reopen brings the pane
back as it was closed, with its old path. That is the plain behavior of every closed pane. A Save As that landed after
the close does not change it. The file the user picked is still written.

- `MapViewerApplet.swift`: `saveAs` returns once its write lands on a closed tab. The tab keeps its record and starts
  no watcher.
- `MapPinEditingTests.swift`: `PinEditSafetyTests` gained a test that the closed tab keeps the file it closed with. It
  failed before the fix. The watcher is private, so the test proves the record and pins the watcher's skip with it.
