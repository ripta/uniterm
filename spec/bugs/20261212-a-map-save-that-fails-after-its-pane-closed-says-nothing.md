# A map save that fails after its pane closed says nothing

**Status:** fixed 2026-12-12
**Fixed:** 2026-12-12
**Estimate:** small; no open design decisions for the pane-closed case. See "Triage 2026-12-12".
**Observed:** 2026-12-12, while building the browser's Save Tabs As on the map viewer's save

## Observed

The user saves a map's pins and closes the pane while the write runs. The write then fails. No alert and no status
line says so. The user believes the file was saved.

## Cause

`MapViewerPane.post(_:origin:from:)` starts with `guard !closed else { return }`, in
`Packages/UnitermKit/Sources/MapViewerApplet/MapViewerPane.swift` near line 525. A save's failure notice goes through
`post`. Once the pane is closed, the notice is dropped.

## Repro

Not run. The expected steps:

1. Open a map with pins, and choose Save As to a folder on a slow volume.
2. Close the pane while the write runs.
3. Make the write fail, such as by removing the volume.

Expected: a notice says the save failed. Actual, by the trace: nothing.

## Fix

Deliver a save's failure notice even when the pane has closed. This needs one design call: where the notice shows
once the pane is gone.

- The window's status bar, as the browser's Save Tabs As does. Its notice outlives the pane.
- An alert on the window.
- Nothing, as today, with the behavior written down as intended.

A close that asks to save unsaved pins waits for the save, so this covers only a save the user started before
closing.

## Triage 2026-12-12

Confirmed by trace. No run showed it, and no test covers it.

- A write failure reaches `MapTab.write` in `MapViewerApplet.swift` near line 1673. It calls `post`, which calls
  `pane?.post`. `MapViewerApplet.post` in `MapViewerPane.swift` line 525 returns at `guard !closed`.
- `performSave` checks `!closed` only before the write, near line 1538. `saveAs` checks it only before the panel.
  Nothing checks it after `writeFile` returns, so a close during the write reaches the dropped `post`.
- The pane stays alive for the write. The Save and Save As commands run `Task { await map.save() }`, which holds
  the pane, in `MapViewerCommands.swift` lines 34 and 43.
- The host survives the pane's close. `MainWindowController` keeps each host in `hosts` until the applet is gone,
  and `close()` does not drop it. `PaneStatusHost` keeps the pane's ID, so a late notice lands in the window's status
  bar and history under that pane. `HistoryPanelTests.testClosedPanesKeepDistinctIdentitiesDespiteEqualTitles` shows
  it.

Design decision: where the notice shows once the pane is gone. This is trivial. The browser's Save Tabs As already
does it. `BrowserApplet+SaveTabs.swift` `tellTabSave` delivers through `alerts.deliver` to the host with no closed
guard. `BrowserTabSaveTests.testOneWriteRunsAtATimeAndAFailureAfterCloseStillReachesTheUser` pins it. An alert on
the window would be a new pattern, and "nothing" drops the notice the user needs.

Fix: let the write failure notice skip the pane's `closed` guard. Only that notice. Every other notice stays dropped
for a closed pane. Files: `MapViewerPane.swift` and `MapViewerApplet.swift`. Regression test in
`Tests/MapViewerAppletTests`, such as `MapPinEditingTests`: hold `writeFile` open, call `applet.close()`, let the
write fail, then assert `host.posts` holds the `could not be saved` error. It fails today.

Not covered. A pane that was the window's only pane takes its window with it. The host's window is weak, so the
notice is dropped again. That case is the sibling bug `20261212-a-tab-save-that-ends-after-its-window-closed-says-nothing.md`.
Its decision, a place that outlives the window, is not settled here. The fix above does not depend on it. If the
sibling gets a fallback inside `PaneStatusHost`, this bug's fix is still needed, since the pane guard drops the
notice before it reaches the host.

## Sweep critique (2026-12-12)

The sweep's critic checked the estimate against the code. It found no open design decision, and the size holds. It
added these points.

- The sentence above about a close that asks to save is too broad. Only the Save answer waits for the save. Two paths
  reach the bug. One is Save As on a clean map, where the close asks nothing. The other is Don't Save while a Save is
  still writing. After the fix, that user sees "could not be saved" just after choosing Don't Save. The notice is
  true, since the write had already started.
- The bug is a regression. The write failure went straight to the host until the map viewer got a tab for each file.
  That change added `post` with its `closed` guard. No ADR, proposal, or doc says a closed pane posts nothing.
- Only the write failure passes the guard. The read-back refusal, Save As before its panel, and Save before its write
  each stop at a `closed` check of their own. The map has no success notice, open or closed.
- The comment on the tab's shut down says a closed tab reports nothing. The fix rewords it.
- The test must close the applet only after the write has started. A close before that stops the save quietly, and
  the test would pass for the wrong reason. `BrowserTabSaveTests` has the two signals to copy.

Noted, not part of this fix: a Save As that succeeds after the pane closed still sets the tab's path and starts a file
watcher on a stopped tab. The watcher's callback does nothing, and it ends with the tab. Traced, not run.

## Fix 2026-12-12

A map save whose write fails after its pane closed now tells the user. `MapTab.write` in `MapViewerApplet.swift` sends the failure notice through the new `postWriteFailure` in `MapViewerPane.swift`. A closed pane delivers that one notice to its host. Every other notice stays dropped for a closed pane. The tab's shut down comment now says so. The regression test is `PinEditSafetyTests.testAWriteFailureAfterThePaneClosedStillReachesTheUser`.

Not covered: a pane that was its window's only pane. Its window goes with it, so the host drops the notice. That case is the sibling bug `20261212-a-tab-save-that-ends-after-its-window-closed-says-nothing.md`.
