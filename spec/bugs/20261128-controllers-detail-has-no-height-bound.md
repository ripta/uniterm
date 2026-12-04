# A long entry may push the Controllers window's Revoke button off the screen

**Status:** fixed 2026-12-04
**Fixed:** 2026-12-04
**Estimate:** small; no open design decisions. The fix is the one the Pending Requests panel already has.

## Observed

Nothing yet. The Pending Requests panel was shown to grow past the bottom of the screen with a long request. See
[20261128-pending-request-buttons-fall-off-screen](20261128-pending-request-buttons-fall-off-screen.md). The
Controllers window has the same layout shape.

## What is known

- In `Packages/UnitermKit/Sources/WindowKit/ControllersWindowController.swift`, `detail` is a wrapping label. Its only
  height constraint is a minimum of 80 points, and it sits in no scroll view.
- Its text comes from the selected row's description, built in `describe`. A run or approval whose description is long
  would grow the label, and the window with it.
- The notice and the Revoke button sit below the detail, so they would move down with it.

## Next step

Select a row with a long description in a package test that orders the window in, and compare the window's frame with
the screen's visible frame. That is how the Pending Requests overflow was reproduced. Whatever the user picks for that
bug's scroll decision likely applies here too.

## Triage 2026-12-03

Reproduces, on a layout probe and not on the real window. The probe is a standalone AppKit script that copies
`buildContent`'s constraints: the same table scroll view, `unreadable`, wrapping `detail`, `notice`, and Revoke button in
a 720 by 420 resizable window. The sandbox had no screen, so window frames from it mean little. The detail frames show
the bug. With 60 monospaced lines the detail needs 840 points of height. With 300 lines it needs 4200. Only a minimum
bounds it, and the table's scroll view is the only view that can give way. A typical visible frame is under 1000 points
high, so the window or the table cannot fit.

A description that long is reachable. `describe` emits one line per remembered read folder under Powers, so a script
holding many folders grows the detail by that many lines.

No existing test covers it. `ControllersWindowTests.swift` has no frame or scroll check.

### Fix, checked against the code

- `ControllersWindowController.swift` adds `detail` directly to the content view, with only a minimum height of 80.
  `PendingRequestsWindowController.swift` puts its detail in an `NSScrollView` with a preferred height of 120 at
  `.defaultHigh` priority. It also clamps the window to the screen's visible frame in `showWindow`.
- Do the same here. Make `detail` the document view of a scroll view, and give the scroll view a preferred height at
  `.defaultHigh` and a minimum of 80. That keeps the `controllers-detail` static-text role.
- Both decisions follow the existing Pending Requests pattern. The fix needs no new behavior.
- Regression test: order the window in at zero alpha, select a row whose description runs 60 lines, lay out, and check
  that the window's frame stays inside the screen's visible frame and the Revoke button is on screen. It goes in
  `ControllersWindowTests.swift`.
- The fix would touch `Packages/UnitermKit/Sources/WindowKit/ControllersWindowController.swift` and
  `Packages/UnitermKit/Tests/WindowKitTests/ControllersWindowTests.swift`.

## Triage 2026-12-04

Re-read the code. `ControllersWindowController.swift` still adds `detail` straight to the content view with only a 80 point minimum height (line 145). No scroll view wraps it. The file has no commit since the 2026-12-03 triage. The estimate and fix above stand.

## Fix 2026-12-04

The detail label is now the document view of a scroll view with a preferred height of 120 at `.defaultHigh` and a
minimum of 80. The list keeps its height and the label scrolls. `showWindow` keeps the window inside the screen's
visible frame. The clamp moved from the Pending Requests panel into `VisibleFrameFit`, which both windows call. Pending
Requests behaves as before.

Files: `ControllersWindowController.swift`, `PendingRequestsWindowController.swift`, `VisibleFrameFit.swift`. The
regression test is `ControllersWindowTests/testALongDetailScrollsAndKeepsRevokeInsideTheWindow`. On the unfixed code it
failed with the list squeezed to 28 points and no scroll view around the detail. The window frame and Revoke stayed in
bounds there, since the list gave way first.
