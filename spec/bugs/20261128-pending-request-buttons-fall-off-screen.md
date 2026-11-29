# A long request pushes the Pending Requests panel's buttons off the screen

**Status:** open
**Estimate:** small once the layout is chosen.

## Observed

In a UI test, an exec driver asked to run with a long argument list of JSON commands. The Pending Requests panel
opened at `{{0, 669}, {720, 512}}` on a screen 1117 points tall, so its bottom edge sat at 1181. The detail text was
338 points tall, and it put **Allow Once** at y = 1136, below the screen. XCUITest reported the button as not
hittable. A person could not click it either without moving the window. The same tests pass with a short argument
list. The tests were `MapViewerUITests/testProgramPinsAndTheirCalloutsInBothFlavors` and
`testTheEarlierRunCalloutComesWithAReopenAndGoesWithANewRun`, run on 2026-11-28 before they were changed to keep
their commands short.

## Cause

In `Packages/UnitermKit/Sources/WindowKit/PendingRequestsWindowController.swift`, the request's detail is a
wrapping label with no height bound. It has a minimum height of 64 points and no scroll view. The window grows to fit
it, starting from 360 points tall, and nothing keeps the window inside the screen's visible frame. A long request
grows the window past the bottom of the screen, and the buttons go with it.

The fault predates the UTERM-069 work in progress, which touches none of these lines.

## Options

- Put the detail in a scroll view with a bounded height, so the buttons always stay in view.
- Keep the window inside the screen's visible frame, and let the detail truncate.
- Both: bound the detail with a scroll view, and also clamp the window to the visible frame.
