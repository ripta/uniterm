# The Controllers window's detail has the same unbounded shape the Pending Requests panel had

**Status:** fixed 2026-12-04
**Fixed:** 2026-12-04
**Estimate:** small. The Pending Requests fix is the pattern.

**Fix note:** Commit a7e9edf1 "Keep the Controllers window's Revoke button on screen for a long entry" put the detail in a bounded scroll view and fits the window to the visible frame. The test ControllersWindowTests/testALongDetailScrollsAndKeepsRevokeInsideTheWindow passes (1 test, 0 failures).

## Observed

Not observed. The Pending Requests panel's buttons fell off the screen when a long request grew its detail label. That
part is fixed: its detail now scrolls, and the window is kept inside the screen's visible frame. The fix is the commit
"Keep the Pending Requests panel's buttons on screen for a long request".

`ControllersWindowController.swift` has the same shape. Its detail label has only an 80-point minimum height and no
scroll view. Nothing has yet shown it overflowing.

## Repro

A package-level probe like the one the Pending Requests regression test uses. Order the Controllers window in at zero
alpha, select a controller whose detail is 60 lines long, and lay it out. Check whether the window grows past its
screen's visible frame.

## Fix

Do what the Pending Requests panel now does. Make the detail label the document view of a bounded scroll view, so its
static-text role and the UI queries stay.
