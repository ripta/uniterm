# Removing a block list selects the next one

**Status:** open
**Observed:** 2026-12-24
**Validation:** the window was traced, not run. A probe confirmed that a table keeps its selected row number when its rows
are reloaded.

## Observed

After Remove in the content blocking window, the list below takes the removed one's row and is selected. A second click
on Remove removes it at once, with no question. The user has to import or subscribe to it again. The same happens when
the selected list goes away for any other reason.

## Cause

`reload()` in `Packages/UnitermKit/Sources/BrowserApplet/ContentBlockingWindowController.swift` selects the same source
again when it is still there. When it is gone, nothing clears the selection, and the table keeps the row number.
`removePressed()` in the same file acts on whatever that row now holds.

## Repro

Add two lists. Select the first and click Remove twice, the second time once the button is enabled again. Expected: the
second click does nothing, since nothing is selected. Actual, by the trace: both lists are removed.

## Fix

Deselect every row when the selected source is gone. The Pending Requests and Controllers windows already do this.

No design call.
