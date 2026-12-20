# A Program That Draws at Once Can Draw on a Grid Its Pane Does Not Have

**Status:** fixed 2026-12-19
**Fixed:** 2026-12-19
**Validation:** confirmed at the terminal engine; not seen in the app

## Observed

A session's child starts on a grid of 800 by 600 pixels, whatever size its pane has. The pane's size reaches the child
at least 25 ms later. A program that reads its size or draws before then uses the wrong grid. With the test font at 2x
scale, that grid is 49 columns by 17 rows.

A program that draws again on SIGWINCH corrects itself. One that draws once does not. A screen it colored stays colored
only in the first grid's area.

## Cause

- The app makes the session, which starts the child, and only then sizes the view. See `TerminalApplet.swift:1276` and
  `1301`. `ReplApplet.swift:460` also makes the session before it lays out its view.
- `GhosttySurfaceView` gives itself a frame of 800 by 600 points at line 83, but passes no size to
  `ghostty_surface_new`.
- In the pinned Ghostty, `src/apprt/embedded.zig:514` starts each surface at 800 by 600 pixels. `ghostty.h` has no field
  for a first size.
- `src/termio/Thread.zig` holds a resize for 25 ms before it applies it to the pty and the terminal.

## Repro

At the engine, with `TerminalFrameCaptureTests`' window of 800 by 400 points at 2x scale: make a session whose child
runs `printf '\033[48;2;255;0;0m\033[2J\033[H'; stty size > file; exec sleep 600`. Size its view 30 ms after the file
appears.

- Expected: the file holds `23 99`, and the whole frame is red.
- Actual: the file holds `17 49`, and 453152 of the frame's 1280000 pixels are red. The frame never corrects itself.

On an M3 Max the child first drew after about 58 ms, so the resize usually wins there. On an Apple M6 the child won most
of the time in the same tests. Nobody has seen it in a running app yet. A program pane that colors the screen once, on
the M6, would show it.

## Fix

This needs a design call, since it changes the engine's contract.

- Give the surface its size when it is made. A libghostty patch adds a first width and height to the surface's config,
  and `makeSession` takes a size. The child then starts on the right grid. This is the complete fix. A pane that has no
  layout yet still needs an answer, such as its tab's last size.
- Make the session only once the pane has a size. This alone does not fix it, since libghostty would still start the
  child at 800 by 600 pixels. It is a part of the option above.
- Leave it. A program that draws once at its start can then draw on the wrong grid on a fast machine.

## Fix 2026-12-19

The user chose the first option. A session now starts on its pane's grid.

- `010-surface-initial-size.patch` adds a width and a height in pixels to libghostty's surface config. Zero keeps the
  old 800 by 600.
- `TerminalEngine.makeSession` takes a `TerminalArea`, the size in points and the backing scale of the pane's own
  window. The scale came from the main display before, which is wrong for a window on another display.
- `TerminalApplet` passes the area under the tab bar as it will be once the tab is in place. A second tab starts before
  the bar shows, so the area then was 28 points too tall. `ReplApplet` passes its whole view.
- A window lays out each pane before it starts the applet, so a pane has a size by then. A pane with none passes an
  empty area, and libghostty picks the grid.

`TerminalFrameCaptureTests.testAChildThatDrawsBeforeItsViewIsPlacedDrawsTheWholeScreen` failed before the patch with
452608 red pixels, and passes now. `testEachTabStartsAtTheSizeItsViewGets`, `testAHelperStartsAtTheSizeItsViewGets`, and
`testAWindowStartsEachPaneAtItsLaidOutSize` cover the sizes the applets pass.

The wait for `stty size` in the frame capture fixture is gone. The clickable prompt fixture keeps its `redraw=0` mark,
since `testAResizeLeavesTheClickablePromptOnScreen` resizes on purpose.

On the M6, `TerminalFrameCaptureTests` passed 5 of 5 rounds with the fix, all 40 test runs. Before the fix, 23 of 35 test
runs failed there.

## Found by

The flaky `TerminalFrameCaptureTests` on the new CI machine.
