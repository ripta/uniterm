# A slow screenshot copy may overwrite something copied after it was asked for

**Status:** open
**Validation:** not confirmed; found by reading the code during an ADR check, and not reproduced
**Observed:** 2026-12-23, while checking the terminal's copy commands against the ADRs

## Observed

Not seen in the app. From the code, a screenshot copy that takes a while to finish writes the clipboard when it is done,
whatever the clipboard holds by then. If the user copied something else in between, the screenshot would replace it.

## Cause

Not confirmed. `deliverCopy` and `write` in `Packages/UnitermKit/Sources/WindowKit/Screenshots/ScreenshotService.swift`
order screenshot copies only against each other. Neither compares the pasteboard's `changeCount` with its value when
the copy was asked for.

`InspectorCopier` in `Packages/UnitermKit/Sources/WindowKit/InspectorCopier.swift` and the terminal's command copier both
make that comparison, and write nothing when the clipboard changed meanwhile.

## Repro

Not reproduced. A likely path: ask for a screenshot copy of a pane that is slow to capture, copy some text before the
capture finishes, then paste. Expected: the text. Suspected: the screenshot.

## Fix

Read `changeCount` when the copy is asked for, and write only if it is unchanged when the image is ready, as the two
copiers above do. One design call: whether a skipped screenshot copy says so, as the terminal's copy does, or stays
silent, as the inspector's does.
