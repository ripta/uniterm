# The image viewer's Reload has no key, while Reload is Cmd-R in the browser and the text viewer

**Status:** open
**Validation:** traced in the code, not run in the app
**Observed:** 2026-12-24

## Observed

Found by a survey of the built-in applets against ADR-17, principle P1. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted.

The browser and the text viewer each have "Reload" on Cmd-R. The image viewer has "Reload Folder" with no key. Cmd-R
does nothing while an image viewer has focus.

## Cause

Paths are under `Packages/UnitermKit/Sources/`.

- `ImageViewerApplet/ImageViewerCommands.swift`, line 51: "Reload Folder" is built by the file's `viewer` helper
  (lines 67-84). The helper takes no key, and it puts the command in the Image Viewer menu.
- `BrowserApplet/BrowserCommands.swift`, lines 47-50: "Reload" takes `KeyChord("r")` in the View menu.
- `TextViewerApplet/TextViewerCommands.swift`, lines 50-53: "Reload" takes `KeyChord("r")` in the View menu. Its doc
  comment says it takes the key the browser uses.

The image viewer's doc comment, lines 18-20, says the commands in the viewer's menu have no key. The reason it gives
is a text-editing chord, such as Cmd-Left, which would reach the menu before the palette's search field does. Cmd-R
is not a text-editing chord.

## Repro

Open a folder in an image viewer and press Cmd-R.

Expected: the viewer reads the folder again, as Cmd-R reloads in the browser and the text viewer.

Actual: nothing happens. Reload Folder runs only from the Image Viewer menu or the palette.

## Fix

Chosen fix, 2026-12-24: Reload Folder takes Cmd-R. The title keeps its added word, which ADR-17 C1 allows. The word
says that the folder is read again, and not the one image.

The `viewer` helper needs a key, or Reload Folder is built without the helper. The doc comment's line that no
command in the viewer's menu has a key changes with it.

It needs one design call. Reload sits in the View menu in the browser and the text viewer, and Reload Folder sits in
the Image Viewer menu. The options are to move it to View beside the other two, or to leave it where it is.

## Chosen fix

Chosen 2026-12-24: Reload Folder takes Cmd-R. The design call is settled: Reload Folder moves to the View menu, beside
where Reload sits in the browser and the text viewer.
