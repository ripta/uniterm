# A refresh of a table clears the highlighted rows

**Status:** fixed
**Observed:** 2026-12-27
**Validation:** reproduced by tests of the view run on the unfixed code. The unfixed code was not run in the app

## Observed

The data viewer lets a user highlight several rows, for example to copy them. Any refresh of the table clears the
highlight. A sort and a filter do so, and so does a load that adds rows or ends while the user has rows highlighted.

This predates the lookup helper work.

## Cause

`DataViewerView` calls `reloadData()` on its table view when it shows new content, in
`Packages/UnitermKit/Sources/DataViewerApplet/DataViewerView.swift`. AppKit drops the selected rows on that call, and
nothing selects them again.

## Repro

1. Open a large CSV file in the data viewer.
2. While it still loads, click a row.
3. Wait for the next refresh. Expected: the row stays highlighted. Seen in the test: no row is.

## Fix

The highlight follows the rows themselves, across a refresh, a sort, and a filter. It needs a stable identity for each
row, such as its place in the file. The user decided this on 2026-12-27.

Rejected: keeping the highlight only while the order of the rows stays, which would still lose it on a sort.

## Fixed

The table keeps the highlight by each row's number in the file, so it stays on the same rows through a sort, a filter,
and a load that adds rows or ends. A row that a filter hides is not selected while it is hidden. It is highlighted again
when it shows, unless the user changed the highlight in between: a click in the table, or any other change to the
selection, leaves only what shows.

A new read of the file drops the highlight, since a row number may then name another row. That is so for another file,
another sheet, Try Again, and a load that starts again after memory pressure.

`DataViewerHighlightTests` has the cases, and `DataViewerUITests` has a plain click in the running app. On the unfixed
code, every test but the one for a new read failed.
