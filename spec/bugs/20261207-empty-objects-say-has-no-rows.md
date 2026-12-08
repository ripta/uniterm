# A JSON array of empty objects says it has no rows while the status bar counts them

**Status:** open
**Estimate:** small; one decision, what the pane shows for rows with no columns.
**Observed:** 2026-11-04, as a "Left open" item of the UTERM-009 M1-M4 report
**Validation:** confirmed in code on 2026-12-07. Not run on screen.

## Observed

Open a JSON file that holds `[{}, {}]`. Each element of the array is a row: `accept` in
`Packages/UnitermKit/Sources/TableData/JSONLoad.swift` near line 252 counts every element. The objects have no keys,
so the table has no columns.

The pane's state in `Packages/UnitermKit/Sources/DataViewerApplet/DataViewerApplet.swift` near line 542 shows the
table only when there are columns. With none, a loaded file falls to the message near line 562, which says the file
"has no rows". The status bar's segment near line 680 reads the row count and says "2 rows". The pane and the bar
disagree.

The report `spec/reports/20261104-uterm-009-m1-m4-data-viewer-applet.md` near line 213 left this open.

## Fix

The message should not claim there are no rows. Options:

- Say the file has rows and no columns, with the count, such as "data.json has 2 rows and no columns."
- Show the table with one placeholder column, so each row draws as an empty cell.

## Repro

Write `[{}, {}]` to a file and open it in the data viewer. Expected: the pane and the status bar agree on 2 rows.
Actual: the pane says the file has no rows, and the bar says "2 rows".
