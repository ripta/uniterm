# The text viewer and the data viewer each build their own find bar

**Status:** open
**Observed:** 2026-12-24
**Estimate:** medium; open decisions, none settled by a cited answer from the user: whether the data viewer gains Use
Selection for Find, what it takes there, and whether the shared bar drops the data viewer's tinted strip. A second
reading on 2026-12-30 added one: what gives way when the shared bar does not fit a narrow pane. See "Critique
2026-12-30"
**Purpose:** a built-in applet uses the standard find bar and adds to it, rather than building its own
(`spec/adr/ADR-17-interface-consistency.md` lines 35-37, accepted; `docs/interface-guidelines.md` line 73)
**Reach:** anyone who presses Cmd-F in a text viewer and in a data viewer; both declare Find…
(`TextViewerApplet/TextViewerCommands.swift` from line 33, `DataViewerApplet/DataViewerCommands.swift` line 25)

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

## Triage on 2026-12-30

Still a bug, traced in the code. Not run in the app or the VM. `FindBarView`
(`TextViewerApplet/FindBarView.swift` line 10) and `FindStrip` (`DataViewerApplet/FilterFindChrome.swift` line 356)
are still separate classes. `FindStrip` and the data viewer's placeholder have moved since "Cause" was written, to that
line 356 and to `DataViewerApplet/DataViewerView.swift` line 179.

### Design calls

No Decision Log entry under `spec/proposals/` and no ADR settles any of these. The choices under "Chosen fix" are
recorded, but they cite no answer from the user, and who made them is not confirmed.

1. Whether the data viewer gains Use Selection for Find. Recorded choice: it does, on Cmd-E. This section of the bug
   file names it as a design call. `AppletCatalogTests/BuiltInCommandsTests.swift` lines 100 and 130 assert the
   present find commands of the two viewers.
2. What the command takes in a data viewer. No choice is recorded. The text of a value popover is selectable
   (`DataViewerApplet/ValuePopover.swift` line 48), while the table has no text selection.
3. Whether the shared bar drops the data viewer's amber strip and border. Recorded choice: the shared bar is plain,
   and the data viewer adds its FIND caption. The As built note at
   `spec/proposals/UTERM-009-data-viewer-applet.md` lines 433-434, which credits the user, says the user picked a
   mockup on 2026-11-26 that sets the filter and find apart. A plain bar changes that look.

That one bar serves both viewers needs no further call: ADR-17 P2 and the guidelines say so. The Decision Log entry at
`spec/proposals/UTERM-009-data-viewer-applet.md` line 647, marked as a work-queue best guess, keeps the data viewer's
find query in the pane and apart from the filter. A shared bar does not change that.

Recommendation: share one bar class that a viewer can add a caption and a tint to, so the data viewer keeps the look
recorded as picked. For Use Selection for Find, take the selected text of an open value popover and leave the command
off otherwise. Whether the menu command can reach the pane while the popover has the keyboard is not checked.

## Critique 2026-12-30

A second reading upheld the report for the two bars. It was read in the code and not run.

The missing Cmd-E is no bug taken alone. `spec/proposals/UTERM-009-data-viewer-applet.md`, lines 185-186, lists the
data viewer's find commands without Use Selection for Find, and so does line 73 of the guidelines. The triage above
missed the UTERM-009 lines. Adding Cmd-E is new scope, so the first design call has "do not add it" among its options.

The source the triage recommends for Cmd-E probably fails. `CommandMenu.swift`, line 66, accepts only a key window
whose controller is a `MainWindowController`, for `validateMenuItem` and for `performCommand`. While the value popover's
window is key, an applet's command is off and does nothing. Whether selecting text there makes the popover key is not
checked. A run settles it.

On the tint, two sources pull apart. ADR-17 P1 was widened to cover looks on 2026-12-24, after the mockup pick recorded
for 2026-11-26. That favors a plain bar. P2 lets an applet add what its content needs, which favors the caption and
perhaps the tint.

The added design call is what gives way in a narrow pane. `FindBarView.swift`, line 83, requires a field at least 160
points wide, and its count cannot compress. By arithmetic, a data viewer on that bar trades a find field that vanishes
for one that overflows a pane 200 points wide. The text viewer has that limit today.
[The data viewer's find field vanishes in a narrow pane](20261230-the-data-viewers-find-field-vanishes-in-a-narrow-pane.md)
says to settle the two together.
[The filter's row count hides typed text](20261230-the-filters-row-count-hides-typed-text-in-a-narrow-pane.md) does
not bear on this one. It is in `FilterFieldCell.searchTextRect`, which a shared find bar does not touch.

More places a fix touches:

- A shared home for the bar. `AppletKit` holds `NoticeBar` already.
- `TextViewerView.swift`, line 196, and `TextViewerPane.swift`, line 419, which keeps Done clear of the control badge.
- `DataViewerViewTests.swift`, line 681, `TextViewerRemoteWindowTests.swift`, line 339, and `DataViewerUITests.swift`,
  line 810.
- `DataViewerAppletTests.swift`, lines 858 and 881, only when Cmd-E is added.

The shared class's home, each viewer's placeholder, and keeping both sets of accessibility identifiers each have one
answer.
