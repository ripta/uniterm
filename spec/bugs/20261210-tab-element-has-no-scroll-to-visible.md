# A tab's accessibility element cannot scroll the tab bar, against UTERM-053's settled decision

**Status:** open
**Found:** 2026-12-10, while writing hand-check guides

## Observed

UTERM-053's decision "The bar owns one accessibility element per tab" says of the element: "Its scroll-to-visible
scrolls the bar". That is at lines 289-290 of
`spec/proposals/UTERM-053-browser-tab-work-never-grows-with-the-tab-count-on-the-main-thread.md`. The Decision Log records the decision on 2026-11-22, and the user accepted the proposal that day.

The element has no such action. The same proposal's As built says so at lines 450-451: "The accessibility element has
no scroll-to-visible action. Swift 6 offers no override for it on the element. VoiceOver scrolling stays as the bar's
own focus scroll gives it." The Decision Log entry of 2026-12-08 at lines 606-607 is a work-queue best guess.

The decision rejected this outcome by name, at lines 293-295: "Relying on VoiceOver's own scrolling was rejected. Only
a manual VoiceOver session can test it, and its fallback leaves off-screen markers unreachable, including UTERM-019's
run-end warning."

So the settled decision is unmet, the gap sits in As built as a best guess, and the decision's text has no marker.
No entry records the user's answer to that best guess.

## Cause

`AppletTabElement` in `Packages/UnitermKit/Sources/AppletKit/AppletTabElement.swift:89-152` overrides press and
show-menu, and nothing that scrolls. `AppletTabBar.scrollTabIntoView(at:)` in
`Packages/UnitermKit/Sources/AppletKit/AppletTabBar.swift:729-740` was written for the action. Its comment says "as the
scroll-to-visible action asks". It has no caller in `Packages/`, `App/`, or `UITests/`.

The bar scrolls for the selected tab only, in `scrollSelectedIntoView` at line 519. Nothing scrolls it when
accessibility focus lands on another tab's element. A search of `AppletTabElement.swift` and `AppletTabBar.swift` for
"focus" and "scroll" finds no code that As built's "the bar's own focus scroll" could name.

## Repro

Not run. The effect on a VoiceOver user needs a VoiceOver session.

1. Open enough tabs in one pane that some lie past the bar's trailing edge.
2. With VoiceOver on, move the VoiceOver cursor along the tab bar to a tab that is off screen.
3. Expected, by the decision: the bar scrolls and the tab shows. Actual, by the code: uniterm scrolls nothing. Whether
   VoiceOver scrolls the bar by itself, and whether an off-screen tab's markers and close button can be reached, is
   what the session shows.

## Fix

A design call. The claim "Swift 6 offers no override for it on the element" is unchecked here, and the first two
options rest on it being narrower than it reads.

- Give the element the action another way. The older `accessibilityActionNames` and `accessibilityPerformAction(_:)`
  pair can name `AXScrollToVisible`. Whether an `NSAccessibilityElement` subclass may still override them under Swift
  6, and whether VoiceOver sends the action, needs a probe first.
- Scroll the bar when an element takes accessibility focus, by overriding `setAccessibilityFocused(_:)` on the element
  and calling `scrollTabIntoView(at:)`. This meets the decision's intent without the named action. Whether VoiceOver
  sets that focus as its cursor lands is unchecked, so it needs the same session to prove.
- Keep what shipped. The user changes the decision, the proposal records it with a "Changed by the user" marker, and
  `scrollTabIntoView(at:)` is deleted. This accepts the fallback the decision rejected, so the session in Repro should
  come first.

In every case the dead method either gains its caller or goes.
