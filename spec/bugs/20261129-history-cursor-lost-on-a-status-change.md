# An open message history loses its row cursor whenever the status changes

**Status:** open, not confirmed
**Estimate:** small; one design call, below. The cause is traced, not reproduced on its own.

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

Restore the selection by record ID after a rebuild. One design call: what the cursor does when its row leaves the
filter, or leaves the history through retention. The options are to move to the nearest remaining row, to the first
row, or to no row.

Then the UI test stays as it is. A package test on `HistoryPanelView` can pin it: select a row, trigger a status
change, and check that the selection survives.
