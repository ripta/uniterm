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

The design call was decided on 2026-12-04: the nearest remaining row. "Keep the message history's row cursor across a
rebuild" implements it. See "Fix for the decided case" below.

## Triage 2026-12-04

Reproduced deterministically in a package test. The cause above is confirmed.

The probe opened the history on a pane 2 message and engaged the keyboard. It then posted one more pane 2 message. That is a status change while the history is visible. The cursor row was gone, so `activateSelectedRow` did nothing. Pane 1 kept focus where the test expected pane 2. The probe was removed after the run.

Files the fix touches: `Packages/UnitermKit/Sources/WindowKit/HistoryPanelView.swift` in `rebuildRows`. The selection is cleared by `table.reloadData()`. A new row lands at index 0, so the cursor must be restored by record ID, not by index.

Restore only while `isKeyboardEngaged`. Otherwise a reading panel would grow a cursor it never had.

Tests the change reaches: `HistoryPanelTests` in the package. UI class: `MessageHistoryUITests`.

Not trivial: where the cursor goes when its row leaves the filter or the retained history. Options are the nearest remaining row, the newest row, or no row. No row strands the keyboard in a table with no cursor, which is this bug. The other two are equally correct and both observable, so this needs the user.

## Decided 2026-12-04

The user chose the nearest remaining row. When the cursor's row leaves the filter or the retained history, the cursor
moves to the row next to where the old one sat. A rebuild restores the cursor by record ID, and only while the keyboard
is engaged.

## Fix for the decided case

"Keep the message history's row cursor across a rebuild". A rebuild while the keyboard is engaged restores the cursor by record ID. When its record left, the cursor takes the nearest survivor in the old order: older neighbors first, since one slides into the vacated position, then newer ones. `HistoryPanelTests` pins the survival on a new message and both fallbacks. Each test failed before the fix with a nil cursor.
