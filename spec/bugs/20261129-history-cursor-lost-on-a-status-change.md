# An open message history loses its row cursor whenever the status changes

**Status:** fixed 2026-12-05
**Estimate:** small.

## Observed

`MessageHistoryUITests/testFocusMessageHistoryDrivesARowCursorWithRealKeys` failed twice in three local runs on
2026-11-29, during the UTERM-047 work-queue run, and passed alone. Once it found no element with keyboard focus. Once
the cursor row was nil after Focus Message History and two Down presses, where the test expected the row
`pane two note 2`. Every earlier assertion in that run passed, including the row order.

A person moving through the history with the keyboard would see the cursor vanish the same way.

## Cause

Traced, not confirmed by a repro. `MainWindowController.statusDidChange` calls `showHistory()` on any status change
while the history is visible. That runs `HistoryPanelView.rebuildRows()`, which calls `table.reloadData()` and drops
the table's selection, so the cursor is lost.

Two status changes commonly land just after the history opens:

- Opening the history acknowledges the exposed rows from a deferred task. That clears unseen marks and notifies.
- The bar's 5-second idle timeout clears an info or warning line.

If either lands between the focus and the arrow keys, the cursor is gone.

UTERM-047 M2 adds a wake when a limited stretch ends, which is one more status change. The failing test posts too
little to start a stretch, so M2 is not the cause there.

## Fix

Fixed by "Keep the history's row cursor on its message across a rebuild". The cursor follows its message by record ID
after each rebuild, so an arrival that pushes the rows down moves the cursor with its row.

Confirmed in `HistoryPanelTests`. Without the fix, a status change left no cursor. A status change between two Down
presses put the cursor on the newest row, which is the CI sighting of 2026-12-05.

The design call stays open for the user. When the cursor's message leaves the list, through the filter or through
retention, the cursor now shows no row. That is the table's own behavior with no rule for the case. The next Down
starts from the top. Moving to the nearest remaining row, or to the first row, are the other options.
