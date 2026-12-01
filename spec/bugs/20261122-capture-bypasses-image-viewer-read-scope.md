# A program's pane capture can show an image the program may not read

**Status:** fixed. The UTERM-054 M5 commit fixes the image, text, and data viewers. "Refuse a program's map capture
when the map shows a file it may not read" fixes the map viewer.
**Found:** 2026-11-22, during the UTERM-055 critique
**Estimate:** done.

## Observed

The image viewer promises that nothing from a file the caller may not read leaves the pane. Its replies and events carry
an image's path only when the caller's scope holds both the source and the image's real path. An exec driver holds no
path-reading power, so its events always withhold the path.

UTERM-054 lets a program capture a pane in its tab scope, under the pane capture power. It has no read-scope refusal. A
script or driver whose source pane is an image viewer showing a user-opened image can capture the pane and get the
image's pixels, which the viewer's own contract withholds from it.

The map viewer has the same gap. Its `pin-selected` event gives a pin from the user's file only its source, and no
ID, coordinate, or other value from the file. A capture of a map pane that shows a user-opened GeoJSON file shows
those pins at their positions, and the pin list shows their names.

## Cause

- The contract: `Packages/UnitermKit/Sources/ImageViewerApplet/ImageViewerApplet+Remote.swift:13-16`
- The map viewer's file-layer contract: the `pin-selected` schema and `pinSelected` in
  `Packages/UnitermKit/Sources/MapViewerApplet/MapViewerApplet+Remote.swift`
- UTERM-054, "Which panes a program may capture" and "Scripts and controllers capture too", which check the tab scope
  and the capture power, and no file read scope

## Repro

By trace, once UTERM-054 M1 and M5 are built. The user opens a private image in an image viewer pane, then runs a
script there that holds the capture power and no path-read power. Expected under the viewer's contract: the image does
not leave the pane. Under UTERM-054 as written: the capture returns the image.

## Fix

This needs a design call in UTERM-054:

- The image viewer's capture refuses with a named reason when the caller's scope does not hold the image's path, as
  its replies withhold the path.
- The capture power's review text states that a capture reads whatever a pane shows, including files the program may
  not read, and the image viewer's contract narrows to paths and listings.
- The text viewer and the data viewer show files too. Whichever rule wins, check them under it.
- The map viewer's file layer needs the same rule. A refusal there could instead leave the file layer out of the image.
- UTERM-055 gives exec drivers a caller with no read scope, so the resolution applies to drivers as written. UTERM-055
  M1 waits for this bug's resolution.

## Triage 2026-11-23

Still a bug, by trace. UTERM-054 is accepted and none of its milestones has started. Its "Which panes a program may
capture" counts the source tab as the program's own and checks no file read scope. Its open decisions read "None"
before this triage. No capture code exists in the packages or the app.

Both withholding contracts still hold in code:

- `ImageViewerApplet+Remote.swift:13-16` withholds the path unless the caller's scope holds the source and the real
  path.
- `MapViewerApplet+Remote.swift:271-277` and the `pin-selected` schema at line 471 give a file pin only its source.

The text viewer and the data viewer state no such contract in code.

The design call moved into UTERM-054 as an open question, with both candidates and the applet and map sub-questions.
UTERM-054 M5 now waits for it.

## Partly fixed 2026-11-29

UTERM-054 M5 built the decision. Fixed:

- The image viewer refuses a capture with `outside-read-scope` when the caller's scope lacks the source or the image's
  real path.
- The text viewer and the data viewer refuse a capture of a file outside the caller's read scope.
- The map viewer captures without the file's markers, its pin list rows, and the failed-file box for a caller that may
  not read the map's file. A program's own pins still show.
- A caller with no read access object, such as an exec driver, reads nothing.

Still open: a caller that may not read the map's file still gets the map at the region the user chose. Loading a file
fits the region to the file's pins, so the image shows where the file's pins lie and at what zoom. No viewer reply
carries the region, so the capture is the only way out. UTERM-054's decision does not settle the region. This needs the
user's call. The options are refusing the capture, blanking the tiles, framing a region the file did not set, or
keeping it and saying so in the review text and docs.

## Fixed 2026-11-29

The user chose on 2026-11-29 to refuse a map capture whenever the map shows a file the caller may not read, since the
map's region is fitted to the file's pins and shows the file's extent. The map viewer now refuses with
`outside-read-scope` before anything is drawn. A map with no file still captures with the program's own pins.
`MapCaptureTests.testAProgramThatMayNotReadTheMapsFileIsRefusedAndAReaderGetsTheFileLayer` failed with the guard
disabled and passes with it.
