# A JSON array of empty objects says it has no rows while the status bar counts them

**Status:** fixed 2026-12-07
**Fixed:** 2026-12-07
**Estimate:** small to medium; no open design decisions. The message option is the complete fix, and the placeholder column is not. The fix covers three places that make the same claim (see "Sweep critique").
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

## Triage notes

Triaged 2026-12-07, unattended. Traced the code. Not run on screen. The earlier validation stands.

- `body()` in `DataViewerApplet.swift` returns `.table` only when `session.snapshot.columns` is not empty. For `[{}, {}]` the columns are empty and the phase is `.loaded`, so it returns the "has no rows" message at line 562.
- `tableSegments()` reads `session.snapshot.rowCount` for the `.loaded` phase, so the bar says "2 rows".
- No test or doc asserts the "has no rows" text for a file that has rows. The UTERM-009 report only lists the case as left open.

Decision: what the pane shows for rows with no columns. It is trivial. The message option is correct and honest. The placeholder column invents a column the data does not have. It would also add a column that sort, filter, find, and copy must handle. It is a new look, not a message fix. The message option also matches the bug's own statement that the message should not claim there are no rows.

Wording follows the neighbor lines, with the count from `session.snapshot.rowCount` and singular for 1, such as "data.json has 2 rows and no columns." The sheet variant says the same for the selected sheet. A loaded file with zero rows keeps "has no rows."

Fix would touch `DataViewerApplet.swift` (the `.loaded` case of `body()`).

Regression test: in `Packages/UnitermKit/Tests/DataViewerAppletTests/`, load `[{}, {}]` through the applet and assert the body message mentions 2 rows and no columns, not "has no rows". It fails on the current code, which returns the "has no rows" text.

## Sweep critique

A design critic checked the triage estimate on 2026-12-07. It did not dispute the message over the placeholder
column. It found two more places that make the same false claim, and both join this fix.

- A memory or budget stop with rows and no columns. `stoppedBeforeAnyRow` in `TableSession.swift` is true only with
  no rows, so the table check in `body()` fails on the empty columns alone. The pane then says "so no rows are shown",
  while `notices()` and the bar say "The first N rows". A large `[{}, {}, ...]` or JSONL of `{}` lines reaches it.
- The nested-table popover in `NestedTable.swift` near lines 100 and 136 repeats the columns check. Opening the cell
  of `[{"a": [{}, {}]}]` says the value "is empty", while the cell shows two objects.
- The sheet message stays as it is. `SheetReader.finishRow` drops empty rows, so a sheet cannot reach the state. CSV
  and TSV skip blank lines, so they cannot either. JSONL reaches it through the same `accept` path.
- The neighbor messages put the title in curly quotes, such as "“data.json” has no rows." The new message follows
  that form.

## Fixed

Fixed 2026-12-07. A loaded file with rows and no columns now says "“data.json” has 2 rows and no columns." (singular for 1 row) in `DataViewerApplet.swift`. A memory or budget stop with rows and no columns says the first N rows have no columns instead of "no rows are shown". `NestedTable.swift` says the same count and "no columns" instead of "is empty". A file with zero rows keeps "has no rows". The sheet message is unchanged. Regression tests are in `DataViewerAppletTests.swift`.
