# A refresh of a table clears the highlighted rows

**Status:** open
**Observed:** 2026-12-27
**Validation:** confirmed with a temporary test of the view, not run in the app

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

This needs a design call on what the highlight belongs to:

- **The rows themselves.** The highlight follows each row across a sort and a filter. A row that a filter hides loses it.
  This is the complete option, and it needs a stable identity for each row, such as its place in the file.
- **The positions, while the order stays.** A load that only adds rows keeps the highlight, and a sort or a filter
  clears it. A user who sorts loses the highlight, as today.
