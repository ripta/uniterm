# Cmd-0 is Actual Size in two applets and Zoom to Fit in two others

**Status:** open
**Estimate:** medium; open design decisions: whether the canvas gains Actual Size, what its 100% means, whether the
map's Select Last Tab gives up Cmd-9, whether the map gains Default Zoom, and which zoom it returns to. A second
reading on 2026-12-30 added three: whether two Decision Log entries about the map's keys are reversed, whether the
canvas stays at 100% through a resize, and what Actual Size does past the zoom limit. See "Critique 2026-12-30"
**Purpose:** a key means one action across applets, with Actual Size on Cmd-0 and Zoom to Fit on Cmd-9 and the map's
Cmd-0 as Default Zoom, per `docs/interface-guidelines.md`, lines 15-31, and ADR-17 P1
**Reach:** any user who presses Cmd-0 or Cmd-9, or opens the View menu, with a canvas or map pane focused
**Observed:** 2026-12-24

## Observed

Found by a survey of the built-in applets against ADR-17, principle P1. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted.

Cmd-0 does one of two things, by the applet that has focus:

- In the image viewer, Cmd-0 is "Actual Size", and "Zoom to Fit" is Cmd-9.
- In the terminal, Cmd-0 is "Actual Size". It resets the font size.
- In the canvas, Cmd-0 is "Zoom to Fit".
- In the map viewer, Cmd-0 is "Zoom to Fit Pins".

A user who learns Cmd-0 in one applet cannot predict it in the next.

## Cause

Paths are under `Packages/UnitermKit/Sources/`.

- `ImageViewerApplet/ImageViewerCommands.swift`, lines 54-57: "Actual Size" takes `KeyChord("0")`, and "Zoom to Fit"
  takes `KeyChord("9")`.
- `TerminalApplet/TerminalCommands.swift`, line 60: "Actual Size" takes `KeyChord("0")` and runs `.resetFontSize`.
- `CanvasApplet/CanvasCommands.swift`, line 31: "Zoom to Fit" takes `KeyChord("0")`.
- `MapViewerApplet/MapViewerCommands.swift`, lines 61-64: "Zoom to Fit Pins" takes `KeyChord("0")`.

The canvas's and the map's doc comments say their view commands take the keys the terminal uses. They match the
terminal's key, and not its meaning.

## Repro

Focus a canvas pane and open the View menu. Then focus an image viewer pane and open it again.

Expected: Cmd-0 sits beside the same action in both.

Actual: Cmd-0 is "Zoom to Fit" in the canvas and "Actual Size" in the image viewer.

## Fix

Chosen fix, 2026-12-24: Actual Size is Cmd-0 and Zoom to Fit is Cmd-9 in every applet, as in the image viewer. This
matches Preview. The canvas and the map move their Zoom to Fit command to Cmd-9.

It needs two design calls:

- The canvas and the map have no Actual Size command. Cmd-0 is then unused in both, unless each gains one. The
  options are to leave Cmd-0 unused there, or to add an Actual Size command and say what size it means for a canvas
  and for a map.
- Cmd-9 is "Select Last Tab" in the map today. The map takes `viewerTabCommands(keysOff: [1, 2, 3])`
  (`MapViewerCommands.swift`, line 26), so its tab commands keep Cmd-9. The image viewer passes `keysOff: [9]`
  for this reason (`ImageViewerCommands.swift`, line 37). Its Select Last Tab then stays in the menu without a key,
  and the palette lists it (`AppletKit/ViewerTabCommands.swift`, lines 65-66). The options are for the map to do
  the same, or for the map's Zoom to Fit Pins to take another key. The canvas has no tabs, so Cmd-9 is free there.

## Chosen fix

Chosen 2026-12-24: Actual Size is Cmd-0 and Zoom to Fit is Cmd-9, as in Preview. Preview's View menu has Actual Size on
Cmd-0, Zoom to Fit on Cmd-9, Zoom In on Cmd-Plus, and Zoom Out on Cmd-Minus.

Both design calls are settled:

- The canvas moves Zoom to Fit to Cmd-9. It gains an Actual Size command on Cmd-0, which shows the canvas at 100%.
- The map moves Zoom to Fit Pins to Cmd-9. Select Last Tab loses Cmd-9 in the map. It stays in the menu and the palette,
  as in the image viewer.
- The map gains a Default Zoom command on Cmd-0, and no Actual Size command. Apple Maps is the reference for the map.
  There, Cmd-0 is Default Zoom, and Cmd-9 is unused.

Which zoom Default Zoom returns to is not defined yet. It is defined when the command is built.

## Triage, 2026-12-29

The keys reproduce. A temporary package test listed them from `BuiltInApplets.commandSets` in the VM. Cmd-0 was
"Zoom to Fit" in the canvas and "Zoom to Fit Pins" in the map. It was "Actual Size" in the terminal and the image
viewer. The test was removed. The app and its menus were not run.

It is a bug. `docs/interface-guidelines.md`, lines 17-31, puts Zoom to Fit on Cmd-9 and says an applet without an
action leaves its key unused. It names the map's two keys. ADR-17 P1 asks that the same action behave the same in
every applet. The case for intended is that each applet's keys apply only while its pane has focus. The command doc
comments say so, UTERM-016 records an approval of the map's Cmd-0 on 2026-11-05, and UTERM-010 records the canvas's
Cmd-0 as a run's best guess. The ADR's widening to behavior and the guidelines page are both dated 2026-12-24, after
those. Nothing is lost: the harm is that Cmd-0 and Cmd-9 do not do what the other viewer and the guidelines teach.

Open decisions:

- Default Zoom. The chosen fix leaves its zoom undefined.
- Canvas Actual Size. "100%" can mean one scene unit per point, or per device pixel as in the image viewer. The
  view's zoom is relative to the fit and limited to 0.1 through 40 (`CanvasModel/CanvasViewport.swift`), so 100% is
  outside the limit for a very small or very large extent. Which point stays centered is not said either.

Moving both Zoom to Fit commands to Cmd-9 needs neither decision.

## Triage, 2026-12-30

A source trace shows the same keys: `CanvasCommands.swift`, line 31, and `MapViewerCommands.swift`, line 62. Nothing
was built or run. `BuiltInCommandsTests.swift`, lines 212 and 222, assert the map's Cmd-0 for Zoom to Fit Pins and
Cmd-9 for Select Last Tab, so a fix changes that test.

The "Chosen fix" text above is recorded. It cites no answer from the user, and who made it is not confirmed. No ADR or
Decision Log entry settles these calls, so each stays open. The recorded choice for each:

- Canvas Actual Size: it gains one on Cmd-0.
- What the canvas's 100% means: it "shows the canvas at 100%", with no unit, limit, or anchor point given.
- Map's Cmd-9: Zoom to Fit Pins takes it, and Select Last Tab stays in the menu and the palette without a key.
- Map's Default Zoom: it gains one on Cmd-0, and no Actual Size.
- Default Zoom's zoom: recorded as not defined yet.

## Critique 2026-12-30

A second reading upheld the report. It corrects one line of the triage above, and adds decisions.

The triage says no Decision Log entry settles these calls. Two entries bear on the map's keys, and the fix reverses
both:

- `spec/proposals/UTERM-016-map-pin-editing.md`, line 276, dated 2026-11-05: "The user approved the map's keys as
  built", with Cmd-0 in the list. It quotes no answer.
- `spec/proposals/UTERM-062-viewer-tabs.md`, lines 241-243, marked autonomous: only the map's Select Tab 1 to 3 go
  without keys, so the map's Select Last Tab keeps Cmd-9.

Both predate the guideline lines and ADR-17's P1, which are dated 2026-12-24. So the map's part asks the user to change
an approval they are recorded as giving. The canvas's Cmd-0 rests only on a best guess, at line 1000 of
`spec/proposals/UTERM-010-canvas-applet.md`.

More open decisions for the canvas's Actual Size:

- Whether it stays at 100% when the pane or the extent changes. `CanvasViewport.swift`, line 27, computes the scale as
  the fit scale times the zoom, so a resize moves a canvas off 100% today.
- What it does when 100% falls outside the zoom limit of 0.1 to 40, and which point stays centered. The section of
  2026-12-29 names both. The `Estimate:` line did not.

On the size:

- New commands also touch `CanvasApplet.swift`, `CanvasView.swift`, and `MapViewerView.swift`.
- `BuiltInCommandsTests.swift` never names the canvas, so its keys need a new test.
- "Moving both Zoom to Fit commands to Cmd-9 needs neither decision" holds for the two decisions that section lists. The
  map's move still needs the Cmd-9 call. The canvas's move needs none, and a canvas with no Cmd-0 meets line 30 of the
  guidelines.
