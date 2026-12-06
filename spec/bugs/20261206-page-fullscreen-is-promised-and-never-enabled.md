# The docs and the review text say a page may enter fullscreen, and no browser tab allows it

**Status:** open
**Estimate:** small to enable; one decision, whether a page in a pane may take the whole screen at all.
**Observed:** 2026-12-06, traced in code while writing a hand check for trusted input
**Validation:** not confirmed; traced in code only. Nothing was run in the app.

## Observed

Four places tell the user or a script author that trusted input lets a page enter fullscreen:

- the review paragraph for browser input in `ControllerReviewText.swift` near line 440
- the policy text in `ControllerPolicy.swift` near line 423
- the command docs for a click and for a trusted script in `BrowserApplet+Remote.swift` near lines 744 and 1044
- "Input" in `docs/scripting.md` near line 985

No source under `Packages/UnitermKit/Sources` sets `isElementFullscreenEnabled`. WebKit leaves it off by default, so a
page's `requestFullscreen()` should be refused in every tab. That would hold for the user's own click too.

## Options

This needs a design call.

- Turn element fullscreen on for browser tabs. A page then takes the whole screen from inside a pane. The proposal
  for the browser applet does not say how that should look or how the user leaves it.
- Leave it off, and take the word out of the four places above. The review text then stops naming a power the page
  never gets.

## Repro

The hand check `uterm-019-m6-trusted-click-sound` in the hand-check bundle clicks a bundled page's **Enter
fullscreen** button with trusted input. The page prints what the web view answered on its `fullscreen:` line.
