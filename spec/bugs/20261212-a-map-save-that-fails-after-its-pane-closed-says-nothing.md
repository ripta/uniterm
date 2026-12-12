# A map save that fails after its pane closed says nothing

**Status:** open, not confirmed
**Validation:** not confirmed. Traced in `MapViewerPane.swift`. No run showed the lost notice.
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
