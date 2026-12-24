# A double-click in the data viewer can open another cell

**Status:** open
**Observed:** 2026-12-24
**Validation:** traced through the code, not run.

## Observed

When a sort, a filter, or a reload of the file lands between the two clicks of a double-click, the value of another cell
opens. Nothing changes, and the popover shows the value it opened.

## Cause

`cellDoubleClicked()` in `Packages/UnitermKit/Sources/DataViewerApplet/DataViewerView.swift:876` opens the row and column
under the second click. It does not check that the first click was on the same cell.

## Repro

Not run. Start a sort of a large file and double-click a cell as the sort lands. Expected: the cell first clicked opens,
or nothing does. Actual, by the trace: the cell now at that place opens.

## Fix

Keep the source row and column of the first click, and open only when the second click is on the same one. The File
Explorer's `FolderTableView` already does this for its rows. A reload of the file replaces the rows, so it clears the
first click.

No design call.
