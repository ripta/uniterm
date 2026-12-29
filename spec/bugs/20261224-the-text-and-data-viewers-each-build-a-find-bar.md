# The text viewer and the data viewer each build their own find bar

**Status:** open
**Observed:** 2026-12-24
**Estimate:** medium; open decision: what Use Selection for Find takes from a data viewer, which selects whole rows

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

## Triage on 2026-12-29

### Is it a bug?

Yes, for the two bars. `docs/interface-guidelines.md` line 73, under "Shared Pieces", says "Find uses one find bar".
ADR-17 P2 says an applet adds to the standard piece and "never replaces it with its own version". `FindBarView` and
`FindStrip` are two classes with separate code. Anyone who uses both viewers sees two looks. No data is at risk, and
the two bars answer Return, Shift-Return, Escape, the chevrons, and Done alike.

The case for intended: the data viewer's tint and caption were built on purpose. UTERM-009's M3 As built block records
that on 2026-11-26 the user picked a mockup that sets the find apart from the filter. "The shared find bar" in UTERM-007
means one bar across the text viewer's formats. That explains the tint and the caption, which the shared bar can add.
It does not explain a second class.

The missing Cmd-E is weaker on its own. The guidelines name only Find…, Find Next, and Find Previous.

### Open points

- Use Selection for Find has no defined source in the data viewer. The table selects rows, with no cell or text
  selection. Candidates include a cell of the selected row, the current match, or the text selected in a value popover.
  The "Chosen fix" above adds the command but does not say what it takes.
- The "Chosen fix" makes the shared bar plain, so the data viewer loses the amber strip and border. That changes the
  look recorded as picked on 2026-11-26. Confirm it before building.

Traced in the code, not run in the app. The current tree builds in the VM.
