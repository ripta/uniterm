# A long request pushes the Pending Requests panel's buttons off the screen

**Status:** open
**Estimate:** medium; one non-trivial decision and one scope question, named by the 2026-11-28 sweep's design check.
The scroll view over the clamp still holds. The non-trivial decision is how the detail scrolls. One way keeps the
wrapping label as a scroll view's document view, so its static-text role and every UI query stay. The other way is a
read-only text view, as in `ValuePopover`, which changes the role VoiceOver reads and breaks 13
`staticTexts["pending-requests-detail"]` queries in 6 UI test files. The scope question is whether
`ControllersWindowController`'s detail label, with the same unbounded shape, gets the same fix.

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

## Triage 2026-11-28

Reproduces in a package-level probe, with no screen needed. The probe made a `PendingRequestsWindowController`, asked a
permission question whose detail was 60 long lines, selected the row, ordered the window in at zero alpha, and laid it
out. The detail label came out 840 points tall. The window grew from 360 to 1016 points and sat at
`{0, -568, 720, 1016}` on a visible frame `{0, 56, 1728, 1027}`. Its bottom edge was 624 points below the screen.
The window never grows when it is not ordered in, so a test must order it in. The probe was removed afterwards.

The same shape sits in `ControllersWindowController.swift`: its detail label has only a 80-point minimum height and no
scroll view. It has not been shown to overflow.

### Design decisions

- Bound the detail with a scroll view, or clamp the window to the visible frame, or both. Trivial. The scroll view
  removes the cause, which is a detail with no height bound. After it, the window cannot outgrow its fixed content.
  A clamp would guard a failure no code path produces, so it is speculation. It would also hide the cause, and
  AppKit's own constrain-to-screen already places a window that is shown.
- How to build the scroll view. Trivial. `DataViewerApplet/ValuePopover.swift` already shows long selectable text as a
  non-editable `NSTextView` in an `NSScrollView` with a vertical scroller. The panel follows that pattern.
- How tall the detail area is. Trivial. It is a visual choice, and the project builds visual polish directly. Keep the
  64-point minimum, and give the area a fixed preferred height so the table keeps the flexible space.

### Files the fix would touch

- `Packages/UnitermKit/Sources/WindowKit/PendingRequestsWindowController.swift` replaces the detail label with a
  scrolling text view, and the `detail.stringValue` writes in `updateButtons`.
- `Packages/UnitermKit/Tests/WindowKitTests/PendingRequestsTests.swift` adds the regression test. It orders the panel
  in at zero alpha, selects a question with a 60-line detail, and asserts the window stays near its starting height and
  the Allow Once button lies inside the window. Its `detailText` helper reads the label's `stringValue`, so it moves to
  the text view.
- `UITests/PendingRequestsUITests.swift` reads the `pending-requests-detail` element, whose value comes from a label.
  It needs a check that the text view exposes the same value.
