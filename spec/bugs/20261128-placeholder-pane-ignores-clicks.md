# A click on a placeholder pane leaves the keyboard in another pane

**Status:** open
**Estimate:** small to medium. The cause is not found yet.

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

## Next step

Log the view that receives the click's `mouseDown`, and every `makeFirstResponder` call around it, in a debug build.
Then click a placeholder by hand or in the UI test.
