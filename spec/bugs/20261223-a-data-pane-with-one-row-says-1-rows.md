# A data pane with one row says "1 rows" in the status bar

**Status:** open
**Observed:** 2026-12-23, in a review screenshot from `DataViewerUITests.testADoubleClickOnANestedCellOpensItAsATable`

## Observed

A data pane that shows a one-row file writes "1 rows" in its status bar segment. The screenshot kept for the
nested-cell review shows it at the bottom right of the window.

## Cause

`statusSegments` in `Packages/UnitermKit/Sources/DataViewerApplet/DataViewerApplet.swift` writes the count with a fixed
plural: `"\(loaded.formatted()) rows"`. The loading, filtered, and stopped-early texts beside it do the same. So do
the find status texts near line 421 and `filterCount` in `DataViewerView.swift`.

The same file already picks the word by count elsewhere. The "has N rows and no columns" notice writes "row" for one.

## Repro

1. Open a JSON file that holds one object in a data pane.
2. Read the status bar.

Expected: "1 row". Actual: "1 rows".

## Fix

No design call. Each count text picks "row" or "rows" by its count, as the no-columns notice does. For "N of M rows",
the word follows M.

`DataViewerUITests` asserts "1 rows" for the filter count in two places, and those change with the fix. No proposal
records the wording as a choice. `testAFileOfOneEmptyObjectSaysOneRow` already treats "1 rows" as a defect in the
no-columns notice.
