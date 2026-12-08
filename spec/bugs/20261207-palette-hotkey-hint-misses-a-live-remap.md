# The palette's hotkey hint may stay stale when a remap changes while its window is key

**Status:** open
**Estimate:** small; one decision, how the menu tells the window that a key changed.
**Triaged:** 2026-12-07 (not reproduced; AppKit probe suggests the premise is false; see investigation notes)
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

## Investigation Notes

Triaged 2026-12-07. The bug stays open because the check ran outside the real app.

The open question in the validation line was whether AppKit applies a remap to a live menu item. A throwaway probe answered it for a standalone AppKit process. The probe built an `NSMenu` with an item titled "Show Command Palette" and set it as `NSApp.mainMenu`.

- With `NSUserKeyEquivalents` already set before the item was added, the item's `keyEquivalent` read `o` with Shift and Command. AppKit applied the remap.
- With the remap written after the item was added, the item kept `p` and Command. Nothing changed after a run loop turn, after `menu.update()`, or after setting `NSApp.mainMenu` again.

So AppKit applies a remap when it adds an item, and not to an item already in a menu. `refreshPaletteHotkeyHint()` reads `keyEquivalent(of:)`, which returns the live item's `keyEquivalent`. A mid-session `defaults write` therefore leaves the menu on the old key, and the hint agrees with the menu. The stale hint the bug describes does not appear in this model. The remap takes effect at the next launch or when the menu is rebuilt.

`CommandMenu.refreshKeys()` rewrites `keyEquivalent` only for applet items that have no `userKeyEquivalent`. It does not touch the palette item. So the app adds no path that would apply the remap live.

What the probe does not cover: the real app's menu, where `CommandMenu.build()` creates the items and AppKit may apply remaps at another point, such as when a menu opens. A UI test that remaps after launch and reads the live item would settle it. If it confirms the probe, close the bug as not a bug, and amend the UTERM-002 residual note.
