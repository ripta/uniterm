# The image viewer's Reload has no key, while Reload is Cmd-R in the browser and the text viewer

**Status:** fixed 2026-12-29
**Fixed:** 2026-12-29
**Estimate:** small; no open design decisions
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

## Verified 2026-12-29

A temporary package test registered every built-in command set and printed each command named `reload`. It ran in the
VM and was removed afterwards. The image viewer's is "Reload Folder" with no key, home `.applet`, section 3. The
terminal, browser, text viewer, data viewer, map viewer, and File Explorer each declare Cmd-R with home `.view`.
`BuiltInCommandsTests/testTheImageViewerCommandsSitInTheirMenusWithTheirKeys` passed, and it pins the missing key.
Cmd-R was not pressed in the running app.

### Is it a bug?

Yes. `docs/interface-guidelines.md` line 21 gives Reload the key Cmd-R. Lines 27-29 say an action keeps its key in every
applet that has it, and that "Reload Folder" is such a title and keeps the key. ADR-17 P1 says the same thing behaves
the same in every built-in applet. A user who presses Cmd-R in an image viewer gets nothing.

The case for intended: UTERM-006 "Navigation" says no command in the viewer's menu carries a default chord, and the
test above pins that. The reason given is a text-editing chord such as Cmd-Left reaching the menu before the palette's
search field. Cmd-R is not a text-editing chord, and the guidelines are newer than that choice.

### Estimate

Small. The changes:

- `ImageViewerCommands.swift`: build "Reload Folder" without the `viewer` helper's fixed home, with Cmd-R in View and
  the default section, as the browser, text viewer, data viewer, terminal, and File Explorer do. It stays off while the
  tab has no source. The doc comment changes with it.
- `BuiltInCommandsTests.swift`: the image viewer test expects Cmd-R and `.view` for `reload`, and its doc comment
  changes.
- UTERM-006 is implemented and frozen, so it is not amended. Its "Navigation" line that none of these commands carries a
  chord records the choice made then. It no longer holds for Reload Folder.

The controller key rule is not touched. Only the Markdown view adopts `ControllerKeyBody`, so no controller binds
Cmd-R on an image pane.

UTERM-090, a draft, has "Cmd-R reads the image again" in M2. This fix only gives the existing folder reload its key.

## Fix note

Reload Folder in the image viewer is now on Cmd-R, in the View menu's default section, and no longer in the Image Viewer
menu. Its title and availability are unchanged. The change is in
`Packages/UnitermKit/Sources/ImageViewerApplet/ImageViewerCommands.swift`, with the expectations in
`Packages/UnitermKit/Tests/AppletCatalogTests/BuiltInCommandsTests.swift`.

One limit remains. Reload Folder reads the folder again, and not an image that is still shown. UTERM-090, a draft, plans
"Cmd-R reads the image again".

Cmd-R was not pressed in the running app.
