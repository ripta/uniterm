# The text viewer and the data viewer each build their own find bar

**Status:** open
**Validation:** traced in the code, not run in the app
**Observed:** 2026-12-24

## Observed

Found by a survey of the built-in applets against ADR-17, principle P2. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted.

Both viewers show a find bar with a query field, a match count, previous and next buttons, and a "Done" button. Both
declare "Find…" on Cmd-F, "Find Next" on Cmd-G, and "Find Previous" on Shift-Cmd-G. Each bar is built by its own
code, so the two already differ:

- The data viewer's bar is a tinted strip with a border and a "FIND" caption. The text viewer's bar has neither.
- The placeholder is "Find in document" in the text viewer and "Find in rows" in the data viewer.
- The text viewer has "Use Selection for Find" on Cmd-E. The data viewer has no such command.

A change to one bar does not reach the other.

## Cause

Paths are under `Packages/UnitermKit/Sources/`.

- `TextViewerApplet/FindBarView.swift`: `FindBarView` (line 10) owns its field, with the placeholder on line 42
  and "Done" on line 15.
- `DataViewerApplet/FilterFindChrome.swift`: `FindStrip` (line 222), with "Done" on line 226. It takes its field
  and count from the pane. The file also holds the filter field and the colors of both.
  `DataViewerApplet/DataViewerView.swift`, line 136, sets the placeholder.
- `TextViewerApplet/TextViewerCommands.swift`, lines 33-45: the three find commands and Use Selection for Find.
- `DataViewerApplet/DataViewerCommands.swift`, lines 25-34: the three find commands and Focus Filter.

Each file also declares its own `find` helper for the commands.

## Repro

Open a Markdown file in a text viewer and press Cmd-F. Open a data file in a data viewer and press Cmd-F.

Expected: the same find bar in both.

Actual: two bars that look different, and Cmd-E works in only one.

## Fix

Chosen fix, 2026-12-24: one shared find bar, which both viewers use. A viewer adds to it where its content needs
more.

It needs one design call: whether the data viewer gains Use Selection for Find. The options are to add it, so the
find commands are the same in both viewers, or to leave it to the text viewer alone.

## Chosen fix

Chosen 2026-12-24: one shared find bar, which both viewers use.

- The shared bar is plain.
- The data viewer adds its FIND caption to the shared bar. Its filter field sits beside the find field, and the two need
  telling apart.
- The design call is settled: the data viewer gains Use Selection for Find on Cmd-E.
