# A click on a placeholder pane leaves the keyboard in another pane

**Status:** fixed
**Fixed:** 2026-12-04
**Estimate:** small; two open design decisions, named by the 2026-12-04 sweep's design check. The 2026-12-04
triage proposed a `PaneFrameView.mouseDown` that calls the applet's `focus()` when the pane's `isFocused` is false.
The check disputed it.

- Which guard the frame's `mouseDown` uses. `isFocused` is only the focus mark, and the mark stays on a pane while the
  message history panel holds the keyboard (`HistoryPanelView.swift:12-16`, `PaneAreaView.swift:430-439`). A click on
  that marked pane would then do nothing. The check recommends acting only when the window's first responder is not
  inside this frame, the test `followResponder` already uses. Acting unguarded would send a focused Questions form's
  keyboard to its first field and select a browser's address on a blank click. Acting only on presses that hit the
  frame itself would miss the placeholder's heading and blank space.
- Whether every applet's unhandled clicks should move the keyboard. Either guard changes more than the placeholder. A
  press in any pane's 2 point gutter, on a Questions form's blank space or labels, on a browser's blank chrome, or on a
  host strip would now focus that pane. Today it leaves the keyboard where it was. UTERM-001 (lines 654-655) says "A
  click inside a pane moves the mark, since the mark follows the window's first responder," so the check reads the
  change as restoring that contract. It is still behavior a user can observe beyond the bug.

Also noted: a Control-click on the gutter should probably not focus the pane, as `PaneMarkerCluster` treats it as a menu
request. Whether non-selectable labels pass a press up the chain is not traced. If they swallow it, the
`PlaceholderView` `hitTest` change comes back.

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

## Decided 2026-12-04

The user chose to restore UTERM-001's contract for every applet. A press inside any pane that no view inside it
handles moves the keyboard to that pane. That covers the gutter, a placeholder's heading and blank space, a form's blank
area, browser chrome, and a host strip.

- The guard is the one `followResponder` uses. The frame acts only when the window's first responder is not inside it,
  so a press inside a focused form or address bar changes nothing.
- A Control-click stays a menu request and does not focus the pane.
- The unchecked question above still needs checking during the fix: whether non-selectable labels pass a press up the
  chain.

## Fix

"Move the keyboard to a pane on any click inside it that nothing handles". `PaneFrameView` handles `mouseDown`. A press that hits the gutter, or that travels up the responder chain unhandled, focuses the pane's applet. The guard is the one `followResponder` uses, now shared as `holdsKeyboard`: a press while the keyboard is already inside the pane changes nothing. A Control-click focuses nothing. The placeholder's non-selectable labels pass a press up the chain, so `PlaceholderView` needed no change. `PaneFrameViewTests` pins the frame press, the press that takes the keyboard back from the history panel, and the label presses, which all failed before the fix. `PlaceholderPaneReviewUITests/testPlaceholdersBesideAShellForReview` drops its expected failure and clicks the gutter, the center, the heading, and blank space. It passed in a full `make test-app` run, 308 tests with 0 failures.
