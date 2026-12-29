# A double-click in the data viewer can open another cell

**Status:** open
**Observed:** 2026-12-24
**Estimate:** small if fixed. One open decision: is this a bug at all?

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

If it is fixed, nothing else needs a design call. Opening nothing follows the File Explorer. The first click is
kept by source row, column identity, session, and `rowsRevision`, not by place.

## Verified 2026-12-28

A temporary package test sent mouse events to the applet's table in the VM, then was removed. A click on `bob`, a sort
by name, and a second click with a click count of 2 at the same point opened the popover on `ann`, with `ann`'s row
highlighted. With no sort, the same two clicks opened `bob`. A second click on another row, with nothing moved, also
opened that row, so AppKit does not compare the two clicks. `cellDoubleClicked()` is now at
`DataViewerView.swift:1052`.

Traced, not run: with a sort or filter set while a file loads, `snapshotDidChange()` in `TableSession.swift` evaluates
again as rows arrive, so rows can move with no action by the user. The data viewer does not watch its file. A load
that starts again shows a message in place of the table, and normally reads the same rows in the same order, so "a
reload of the file" above is a weak trigger.

## Is it a bug?

Not settled. No contract for the data viewer says which cell a double-click opens. The comment at
`DataViewerView.swift:63` says only that a double-click on a cell shows its value. The "both clicks on the same name"
rule is stated for the File Explorer alone, at `FolderTableView.swift:464` and in UTERM-087. No contract says that the
present behavior is intended either.

The case that it is harmless: the popover opens the cell under the pointer, highlights its row, and changes nothing.
The window is one double-click, at the moment rows move.

The case that it is a bug: the user can read, or copy with the popover's button, a value from another row than the one
they first clicked. The popover names the column and no row. In the File Explorer the project chose not to act on what
moved under the pointer.
