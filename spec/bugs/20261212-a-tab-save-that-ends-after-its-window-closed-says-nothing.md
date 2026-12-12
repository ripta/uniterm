# A tab save that ends after its window closed says nothing

**Status:** open, not confirmed
**Validation:** not confirmed. Traced from the close path to the notice's delivery. No test ran a real window
through to deallocation, and another strong reference to the controller was not ruled out.
**Observed:** 2026-12-12, in review of the browser's Save Tabs As

## Observed

The user chooses Save Tabs As, then closes the window while the write runs. The write fails, or it succeeds. Either
way no notice says so. A failed save looks like a finished one.

A pane closed while its window stays open is not affected. Its outcome reaches the window's status bar.

## Cause

- Closing a window's last pane closes the window, in `MainWindowController.swift` near line 1657. Close Window does
  the same near line 1709.
- `windowWillClose`, near line 2199, calls `onClose`. That reaches `WindowSet.windowDidClose`, near line 1090, which
  drops the controller's owning reference.
- `PaneStatusHost.window` is weak, in `PaneStatusHost.swift` line 18. `tellTabSave` in
  `BrowserApplet+SaveTabs.swift` delivers through `window?.statusCenter`, which is nil by then.

## Repro

Not run. The expected steps:

1. Open a browser pane as the window's only pane, and choose Save Tabs As to a slow volume.
2. Close the window while the write runs.
3. Make the write fail.

Expected: a notice says the save failed. Actual, by the trace: nothing.

## Fix

Deliver the outcome somewhere that outlives the window. This needs one design call: where.

- The key window's status bar.
- An app-modal alert, as the screenshot service shows for its own write failure.
- The window set's own `post`, which `WindowSet` uses near line 1078 when it has no controller.

The same choice answers `20261212-a-map-save-that-fails-after-its-pane-closed-says-nothing.md`.
