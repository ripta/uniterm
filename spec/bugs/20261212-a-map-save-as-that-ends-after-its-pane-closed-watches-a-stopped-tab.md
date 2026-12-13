# A map Save As that ends after its pane closed watches a stopped tab

**Status:** open, not confirmed
**Validation:** not confirmed. Traced in `MapViewerApplet.swift`. No run showed the watcher.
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
