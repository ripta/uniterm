# A data pane does not say that the open files together reached the memory limit

**Status:** open
**Purpose:** a load that reaches the limit on all open files together keeps its rows, says so in a notice, and does not
read as the file's own limit, per `spec/proposals/UTERM-062-viewer-tabs.md:601` and the doc comment at
`Packages/UnitermKit/Tests/TableDataTests/TablePressureTests.swift:149`
**Reach:** a user who opens enough large data files to reach half of physical memory in charged bytes, per
`Packages/UnitermKit/Sources/TableData/TableBudget.swift:78`, before memory pressure stops the load first
**Estimate:** small; one open design decision: what the notice advises, since "Open the file again to load it" does
not work while the other files stay open. See "Critique 2026-12-30"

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

## Critique 2026-12-30

A second reading upheld the report, by reading the code. Nothing was run. It found one design call the triage counted
as a limit of the sentence.

The existing sentence ends "Open the file again to load it." In the state where it would show, that advice fails:

- Opening a file that a tab already shows adds another tab, per `spec/proposals/UTERM-062-viewer-tabs.md`, line 551,
  and the decision at lines 370-376, which is marked autonomous. The stopped tab keeps its rows and its bytes.
- The new tab's lease gets its floor of 32 MiB and whatever is left under the ceiling, at line 174 of
  `TableBudget.swift`. So the new tab shows about the same rows or fewer, and the same notice.
- Reload does not help. It is off unless the pane offers Try Again, at lines 35-39 of `DataViewerCommands.swift`.

So the fix has to choose what the notice advises. The options:

1. Advise freeing memory first, such as "Close other data files, then open this file again to load more." The critic
   ranks this first. It differs from "Expected" above, and the comment at lines 82-83 of `TableSession.swift`, which
   says "Opening the file again loads it", changes with it.
2. Show the sentence as written. The advice fails until other files close.
3. Drop the advice and give the cause only.

No ADR or Decision Log entry settles the wording. It is text the user sees.

Two parts of the fix have one answer. Reading `stopReason` under `.stoppedAtBudget` is the fix. Moving the `.ceiling`
case is safe, since only line 728 of `TableSession.swift` sets that reason, and always with `.stoppedAtBudget`. The size
stays small under every option.

On reach: `TableBudget.swift`, lines 81-82, allows 1 GiB for a file and half of physical memory for all files. On a Mac
with 8 GB, about four files at their limit fill the ceiling, when memory pressure does not stop them first.

Not checked: a run at the ceiling, whether pressure usually comes first, and whether closing a tab releases its lease
at once.
