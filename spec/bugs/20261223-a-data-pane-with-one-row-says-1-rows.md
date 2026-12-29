# A data pane with one row says "1 rows" in the status bar

**Status:** fixed 2026-12-28
**Estimate:** small; no open design decisions
**Fixed:** 2026-12-28
**Observed:** 2026-12-23, in a review screenshot from `DataViewerUITests.testADoubleClickOnANestedCellOpensItAsATable`

## Observed

A data pane that shows a one-row file writes "1 rows" in its status bar segment. The screenshot kept for the
nested-cell review shows it at the bottom right of the window.

## Cause

The count texts write a fixed plural.

In `Packages/UnitermKit/Sources/DataViewerApplet/DataViewerApplet.swift`:

- `tableSegments` writes the loading, loaded, filtered, and stopped-early segments.
- `findDisplay` writes the "in ... rows" endings, and "matches" for one match.
- `uncheckedText` and `notices(of:)` write "Showing the first N rows of the file".

`filterCount` in `DataViewerView.swift` writes the count inside the filter field.

The same file already picks the word by count: the two "no columns" messages and the "1 row cut" segment.

## Repro

1. Open a JSON file that holds one object in a data pane.
2. Read the status bar.

Expected: "1 row". Actual: "1 rows".

Reproduced on 2026-12-28 with a temporary package test in the VM, removed afterwards. A file holding one object gave:

- status bar: "1 rows"
- find for its one match: "1 of 1 matches"
- after a filter that hides the row: "0 of 1 rows" in the status bar and the filter field, and "No matches in 0 of 1
  rows" in the find line

The stopped-early and unchecked texts were read in the code, not run. They say "1 rows" only when exactly one row was
kept.

## Is it a bug?

Yes, a cosmetic one. Anyone who opens a one-row file or workbook sheet sees it. No data or behavior is affected.

The project words counts by their number, such as "1 match" in `TextViewerModel/FindModel.swift` and "1 row cut"
here. `testAFileOfOneEmptyObjectSaysOneRow` in `DataViewerAppletTests.swift` says it catches "a singular count that
reads \"1 rows\"". No doc or proposal asks for a fixed plural. The "first N rows" wording in UTERM-009 gives the shape
of the text for N rows. `DataViewerUITests` expects "1 rows", but to check which sheet loaded, not the wording.

## Fix

No design call.

- Each count picks "row" or "rows" by its number. In "N of M rows", the word follows M, so "0 of 1 row".
- "1 of 1 matches" becomes "1 of 1 match" by the same rule. "1 of 1+ matches" stays plural.
- A stopped-early text for one row also says "this row" for "these rows".

`DataViewerUITests` asserts "1 rows" for the status bar segment in two sheet tests, and "1 of 1 matches" in
`testFindWorksWhileTheFilterFieldHasFocus`. Those change with the fix.

## Fix note

Each count in the data viewer now picks its noun by the number beside it, so one row reads "1 row", "0 of 1 row", and
"1 of 1 match". A load stopped with one row kept says "this row". The row words come from `DataViewerNotices`, and the
change is there, in `DataViewerApplet.swift`, and in `DataViewerView.swift`.
