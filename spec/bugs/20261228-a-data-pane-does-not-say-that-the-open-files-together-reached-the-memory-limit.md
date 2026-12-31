# A data pane does not say that the open files together reached the memory limit

**Status:** open
**Purpose:** a load that reaches the limit on all open files together keeps its rows, says so in a notice, and does not
read as the file's own limit, per `spec/proposals/UTERM-062-viewer-tabs.md:601` and the doc comment at
`Packages/UnitermKit/Tests/TableDataTests/TablePressureTests.swift:149`
**Reach:** a user who opens enough large data files to reach half of physical memory in charged bytes, per
`Packages/UnitermKit/Sources/TableData/TableBudget.swift:78`, before memory pressure stops the load first
**Estimate:** small; no open design decisions

## Observed

When the open data files together reach the memory limit, a file that stops loading shows only "Showing the first N rows
of the file." The user is not told why it stopped, or that opening the file again may load it.

## Expected

The applet has a sentence for this case: "Loading stopped because the open files together reached the memory limit. ...
Open the file again to load it."

## Cause

`TableSession` in `Packages/UnitermKit/Sources/TableData/TableSession.swift` reports this stop as the phase
`.stoppedAtBudget` with the reason `.ceiling`. `notices(of:)` in
`Packages/UnitermKit/Sources/DataViewerApplet/DataViewerApplet.swift` looks for `.ceiling` only under the phase
`.stoppedLowMemory`, so its sentence can never show.

## Who hits it

Anyone who opens several large data files at once. The app's budget sets this shared limit, as a share of the Mac's
memory.

## Repro

In a package test, open a file with a `TableBudget` whose `ceiling` is small, and read `loadNotices`.

## Fix

Read the reason under `.stoppedAtBudget` too. The regression test is the repro.

## Triage, 2026-12-30

Confirmed by tracing the code. No build or test was run in this triage. The package test sighting above is the run
evidence.

- `TableBudget.swift:174` answers `.overCeiling`. `TableLoader.swift:540` and `Spreadsheet/SpreadsheetLoad.swift:143`
  end the load as `.stoppedAtCeiling`.
- `TableSession.swift:726` turns that into the phase `.stoppedAtBudget` with the reason `.ceiling`.
  `TablePressureTests.swift:158` and `:160` assert that pair.
- `DataViewerApplet.swift:983` shows the file's own limit text for every `.stoppedAtBudget`. The `.ceiling` case at
  `:992` sits under `.stoppedLowMemory`, where no path sets that reason.
- Commit "Give the data viewer a tab for each file, and a memory budget for each" added the sentence.

Recorded decisions. The ceiling itself is in `UTERM-062-viewer-tabs.md:218-221`, marked autonomous and an addition. The
stop with rows, a notice, and no resume is at `:1076`, marked as a run best guess. `:601` is the As built note. The
user's recorded answer at `:1028-1034` covers measuring without real pressure and building the backstop, not the
notice. No ADR or Decision Log entry settles the wording, and no test asserts the present notice under a ceiling.

The fix touches `DataViewerApplet.swift`, to pick the sentence by reason under `.stoppedAtBudget`, and
`DataViewerAppletTests.swift`, beside `testALoadStoppedAfterOneRowCountsInTheSingular`, for the regression test.
