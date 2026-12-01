# A long entry may push the Controllers window's Revoke button off the screen

**Status:** open, not confirmed
**Validation:** not confirmed. Traced in code only, during the 2026-11-28 bug sweep's triage of the Pending Requests
overflow. No test or run has shown this window outgrow the screen.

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
