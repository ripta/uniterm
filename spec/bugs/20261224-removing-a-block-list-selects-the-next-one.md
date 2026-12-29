# Removing a block list selects the next one

**Status:** not-reproducible 2026-12-28
**Resolution:** The window selects nothing after a removal. The claim rests on a table keeping its row number on reload.
The window's view-based table does not.
**Observed:** 2026-12-24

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

## Triage, 2026-12-28

The text above is wrong. Nothing was fixed since it was filed. The behavior it describes does not happen.

A temporary package test in the VM, on macOS 26.6.2, opened the window on three lists A, B, and C. It selected A and
pressed Remove. No row was selected, Remove was disabled, and the detail was empty. Two more presses removed nothing.
The test was removed afterwards.

A view-based `NSTableView`, whose delegate supplies each row's view, clears its selection on `reloadData`. A cell-based
one keeps the row number. `ContentBlockingWindowController` is view-based. A plain table of each kind showed this in the
VM, and again on macOS 27.0 through `osascript`. The filing probe likely used a cell-based table. That is an inference,
since the probe is not recorded.

So `reload()` in the window selects the source again when it is still there, and leaves nothing selected when it is
gone. No test in the repo checks this.

### Is it a bug?

No. The comment on `reload()` says the selection stays on the same source across a change. It does not move to another
one. Remove does delete a list at once, with no question, but only the list the user selected.

The `deselectAll` in the Pending Requests and Controllers windows is not needed for a view-based table to end with
nothing selected.
