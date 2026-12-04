# A click on a placeholder pane leaves the keyboard in another pane

**Status:** open
**Estimate:** small; no open design decisions. The 2026-12-04 triage resolved the one decision the 2026-11-28 sweep
named. The decision is which clicks `PaneFrameView` takes. A press that no applet view handles climbs to the frame, so
an unguarded `mouseDown` that calls the applet's `focus()` also fires inside a focused pane. A click on a Questions
form's blank space would then send the keyboard back to its first field, and a blank click in a browser would select
the address. The complete option is to act only when the pane is not focused (`isFocused` is false). It fixes the
gutter and the placeholder's blank space and heading, and it changes nothing inside a focused pane. Acting only when
the press hit the frame itself would miss the heading and the blank space, since those hit-test to a label or to
`PlaceholderView`. Acting unguarded has the regressions above. No existing `mouseDown` calls `focus()`.
`GhosttySurfaceView` makes only itself first responder. The `hitTest` part of the `PlaceholderView` change below is
likely unneeded. See whether a heading click focuses the pane on unfixed code first.

**Reproduced:** 2026-12-04. `make test-app-select UI_TESTS=PlaceholderPaneReviewUITests/testPlaceholdersBesideAShellForReview`
passed with 1 test executed. The test wraps its assertion in a strict `XCTExpectFailure`, so a pass means the click
still leaves the keyboard in the shell. `PaneFrameView` still has no `mouseDown`.

## Observed

`PlaceholderPaneReviewUITests/testPlaceholdersBesideAShellForReview` restores a window of three panes: a terminal
saved by a newer uniterm, a pane of an unknown type, and a shell that holds focus. It clicks the left placeholder's
pane group, which lands on the placeholder's centered text, and types `abc`. The keys reach the shell. UTERM-001 M8's
hand check expected the focus ring to move to the clicked placeholder, with the typing showing nowhere.

## What is known

- `PlaceholderView` in `Packages/UnitermKit/Sources/AppletKit/PlaceholderApplet.swift` accepts first responder. Its
  centered labels do not, and the view has no `mouseDown` or `hitTest` of its own.
- Pane focus follows the first responder, through `PaneAreaView.followResponder`.
- `window.makeFirstResponder(placeholderView)` succeeds when called directly.
- On 2026-11-28 two changes were tried, and neither moved the focus in the app: a `hitTest` that returns the view for
  any point inside it, and a `mouseDown` that makes the view first responder. Both were reverted. So the click is
  likely taken before it reaches the placeholder view, by something in the pane frame or the window. It could also
  be that the focus is given back to the shell after the click.
- A package test cannot reproduce the click: an unkeyed test window does not deliver `mouseDown`.

## Cause (found 2026-11-28)

The test's click does not land on the placeholder's text. It lands in the pane's 2 point gutter.

- `left` is the `pane-1` group. The group's center is covered by the placeholder's labels, so XCUITest does not treat
  the center as the group's hittable point. It clicks `x=395` instead, 2 points inside the pane's trailing edge (the pane
  spans window x 0 to 397).
- At that point the window's `sendEvent` hit-tests to `PaneFrameView` itself, the gutter that holds the focus marker.
  `PaneFrameView` has no `mouseDown`, so the press moves no focus. The shell keeps the keyboard and `abc` reaches it.
- The earlier `hitTest` and `mouseDown` changes on `PlaceholderView` could not help. No press ever reached that view.
- A click on the placeholder's centered reason text does move the focus. A second run with the click at the pane's center
  hit the reason label. Its field editor became first responder, `focused` moved to pane 1, and `abc` stayed out of the
  shell. The reason label is selectable, since it is a wrapping label.
- Not run: a click on the placeholder's empty space or its heading. The heading and detail labels are not selectable,
  and `PlaceholderView` has no `mouseDown`. By AppKit's rules such a click moves no focus. This is inferred, not seen.

Probes used, now removed: `hitTest`, `mouseDown`, `keyDown`, and `becomeFirstResponder` logging in `PlaceholderView`,
logging in `PaneAreaView.followResponder`, and `MainWindow.sendEvent` logging, all to a log file. The UI test's click was
also changed to the pane's center for one run, then restored.

## Fix

- `PaneFrameView` handles `mouseDown` by focusing its applet, as `GhosttySurfaceView.mouseDown` does for itself. A click
  anywhere in a pane then focuses it, the gutter included.
- `PlaceholderView` takes `mouseDown` by making itself first responder, and returns itself from `hitTest` for the
  non-selectable labels, so the heading, the detail, and the empty space focus the pane.
- The test drops its `XCTExpectFailure` wrapper, which is strict and fails once the click focuses the pane. Add a click
  at the pane's center and one on the heading, so each path is checked.

Files the fix would touch: `Packages/UnitermKit/Sources/WindowKit/PaneFrameView.swift`,
`Packages/UnitermKit/Sources/AppletKit/PlaceholderApplet.swift`, `UITests/PlaceholderPaneReviewUITests.swift`.
