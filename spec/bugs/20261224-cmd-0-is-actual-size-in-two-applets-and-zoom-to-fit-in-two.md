# Cmd-0 is Actual Size in two applets and Zoom to Fit in two others

**Status:** open
**Validation:** traced in the code, not run in the app
**Observed:** 2026-12-24

## Observed

Found by a survey of the built-in applets against ADR-17, principle P1. The ADR is
`spec/adr/ADR-17-one-thing-reads-the-same-everywhere.md`, and its status is proposed.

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
- `TerminalApplet/TerminalCommands.swift`, line 50: "Actual Size" takes `KeyChord("0")` and runs `.resetFontSize`.
- `CanvasApplet/CanvasCommands.swift`, line 31: "Zoom to Fit" takes `KeyChord("0")`.
- `MapViewerApplet/MapViewerCommands.swift`, lines 56-59: "Zoom to Fit Pins" takes `KeyChord("0")`.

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
