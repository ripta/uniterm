# A data pane does not say that the open files together reached the memory limit

**Status:** open
**Validation:** seen in a package test on 2026-12-28, and confirmed in the code. Not seen in the app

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
