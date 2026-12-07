# The palette's hotkey hint may stay stale when a remap changes while its window is key

**Status:** open
**Estimate:** small; one decision, how the menu tells the window that a key changed.
**Observed:** 2026-11-02, as a residual of UTERM-002 M3
**Validation:** not confirmed. The code has no refresh on a key change. Whether AppKit applies an App Shortcuts remap
to a live menu item while the window stays key was not checked.

## Observed

The docked palette's placeholder names the key of "Show Command Palette". UTERM-002 near line 514 says it is not
refreshed when a remap changes while the window is already key.

`refreshPaletteHotkeyHint()` in `Packages/UnitermKit/Sources/WindowKit/MainWindowController+Palette.swift` near line
584 reads the live key from the menu. It runs from four places: wiring near line 22, hiding the palette near line 80,
a placement change near line 579, and `windowDidBecomeKey` near line 594. Opening the palette does not refresh it.

`CommandMenu.install()` in `Packages/UnitermKit/Sources/WindowKit/Menu/CommandMenu.swift` near line 97 observes
`UserDefaults.didChangeNotification` and key-window changes. It calls `sync()` and nothing else. No path from there
reaches the palette's hint.

A remap made in System Settings deactivates uniterm, and the window becomes key again on return, which refreshes the
hint. The stale case needs a remap that lands while the window stays key, such as `defaults write` run in one of its
own terminal panes. The UI tests remap only at launch, with `-NSUserKeyEquivalents`.

## Fix

First check that AppKit changes the live item's key in that case. If it does, refresh the hint whenever the menu sees
a key change. Options:

- `CommandMenu` posts a notice or calls a hook when the palette item's key changes, and each window refreshes its hint.
- Each window observes `UserDefaults.didChangeNotification` itself and refreshes. This is simpler but runs on every
  defaults write.

## Repro

Dock the palette. In a terminal pane of the same window, run
`defaults write dev.uniterm.app NSUserKeyEquivalents '{"Show Command Palette"="@$o";}'`. Expected: the placeholder
names Shift-Command-O. Suspected: it keeps the old key until the window loses and regains key.
