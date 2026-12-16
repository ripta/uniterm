# UTERM-078: A Page May Enter Fullscreen Under a Bound

**Status:** draft
**Created:** 2026-12-10
**Updated:** 2026-12-15

## Dependencies

- UTERM-019, which says trusted input carries user activation and lets a page enter fullscreen
- UTERM-075, whose budget bounds how often a controller takes the user's keyboard or screen

## Impacts

None known.

## ADR Deviations

None.

## Summary

A browser page can enter fullscreen when the user's own click asks for it. A page a controller drives can enter it only
under a bound, so a controller cannot take the screen in a loop.

## Motivation

Five places say a page may enter fullscreen on trusted input. They are UTERM-019, the review text in
`ControllerReviewText.swift`, the policy text in `ControllerPolicy.swift`, the command docs in
`BrowserApplet+Remote.swift`, and "Input" in `docs/scripting.md`. No tab allows it. `BrowserTab.makeWebView()` never
sets `isElementFullscreenEnabled`, and WebKit leaves it off. A page's `requestFullscreen()` is refused for the user's own
click too.

The one-line fix is to turn the preference on. It ships an unbounded path. A controller could loop `requestFullscreen()`
and take the screen back after every Esc. ADR-14 P15 says every effect a program can use carries a bound. UTERM-075 says
a path added later takes the kind of its effect.

Reading the code on 2026-12-10 turned up more than the preference.

- A user's click and a controller's click both reach `BrowserWebView.mouseUp` and fire the same `onMouseUp`.
  `SynthesizedEvents.contains` marks a controller's event. Since "Spend a program's opening budget for a tab its input
  opens", the tab can tell them apart: `BrowserTab.deliver` sets `programInput` to the command's budget source, and the
  user's own mouse or key input clears it.
- WebKit has no hook that vetoes a fullscreen request before it starts. The macOS SDK's public API holds only
  `isElementFullscreenEnabled`, the KVO-observable `fullscreenState`, and `closeAllMediaPresentationsWithCompletionHandler:`.
  The bound has to charge after the page enters and leave fullscreen when the budget refuses.
- The host's `applet(_:take:for:move:)` gate charges a turn when `move` returns true, and refuses when none is left. A
  charge with `move` returning true needs no new host method. `place-window` differs: it pays first with `payTurn`, and
  refunds the turn when the full-screen transition fails. Neither call is on the `Applet` protocol.
- The fix needs the command's budget source carried from a click and from `run-gesture-script` into the tab, with a bound
  on how long it stays valid.

The open bug this proposal named, `20261207-controller-click-opens-pop-ups-with-no-budget`, was fixed on 2026-12-12. Its
fix built the carried source for a click, a scroll, a key press, and typed text. It did not build a time bound, or a
source for `run-gesture-script`.

### Facts checked on 2026-12-15

A standalone probe of `WKWebView` ran on macOS 26.7.3, with element fullscreen on. The `WKWebView.h` header documents the
first fact, and the probe agrees with it.

- While a page is fullscreen, WebKit puts a `WKFullScreenPlaceholderView` where the web view was, and moves the web view
  into a `WebCoreFullScreenWindow` of its own. This holds when the host window is in native full screen too.
- A synthesized click sent with `window.sendEvent` gives the page user activation, and the page enters. uniterm's
  controller click calls the web view's mouse handlers directly instead. UTERM-019 says that click carries activation
  too. The probe did not try that path.
- The public `evaluateJavaScript`, and `callAsyncJavaScript` in the page world or a client world, each let the page enter
  fullscreen with no click at all.
- uniterm's `run-script` uses a private evaluate with no activation, so it cannot enter. The one exception is the
  public `callAsyncJavaScript`, which `BrowserTab.runScript` uses when a controller also holds browser input. That path
  can enter with no click.
- `run-gesture-script` runs through the private evaluate with `withUserGesture: true`. It sets no `programInput`, and no
  budget covers it. So a gesture script's `window.open` also opens a tab and spends no Opening turn today.
- A page capture's size script uses the public `evaluateJavaScript` in an isolated world. Whether that gives the page
  activation it could use to enter fullscreen was not probed.
- `document.exitFullscreen()`, run through `evaluateJavaScript`, leaves fullscreen and puts the web view back in the
  host's view. So does Esc sent to WebKit's fullscreen window.
- `closeAllMediaPresentationsWithCompletionHandler:` leaves fullscreen, and leaves the web view with no superview and
  no window. Sent while the state still reads entering, it also leaves `fullscreenState` at entering for good.
- `document.exitFullscreen()` sent while the state reads entering is refused with "Not in fullscreen", and the page
  goes on into fullscreen. The state reads entering about 0.07 s after the request and in fullscreen about 0.6 s after
  that. An exit from in fullscreen takes about 0.65 s.
- A `confirm()` while the page is fullscreen ends fullscreen at once. WebKit pulls the web view out of its window, and
  after the dialog the web view has no superview and no window. The host's dialog card then shows over an empty pane.
- A host `removeFromSuperview` while the page is fullscreen takes the web view out of WebKit's window. The exit then
  leaves it with no superview, and adding it back works. `BrowserView.show(page:)` and `BrowserTab.detach` both call
  `removeFromSuperview`. Their triggers include a tab switch, a tab close, a closed or hung content process, and a run's
  end.

The bug is filed as `spec/bugs/20261206-page-fullscreen-is-promised-and-never-enabled.md`.

## Design Decisions (Settled)

None yet.

## Design Decisions (Open)

### Does a page get fullscreen at all?

Candidates, with "no change" first:

- Leave it off, and take the word out of the five places. The review text stops naming a power the page never gets.
  This withdraws what UTERM-019 settled.
- Turn it on, under the bound the next questions settle.

### How does a controller-caused entry meet P15?

- Charge an Opening turn on entry, and exit when the budget refuses. This follows `place-window`, which pays an Opening
  turn before it goes full screen.
- Charge a new kind. It is a public and wire change to the budget kinds, which the other options avoid.
- Allow it for the user's own input only, and refuse it after a controller's input. A controller never gets page
  fullscreen, so the five texts say so.
- Enable it and record a deviation from P15. This keeps the unbounded loop.

### How does the tab tell a controller's click from the user's?

- Reuse the pop-up fix's `programInput`, and add the bound on how long it stays valid. Today it clears only on the
  user's mouse-down, mouse-up, right mouse-down, or key-down. A scroll, another mouse button, or an accessibility press
  leaves it set.

Checked 2026-12-15: the pop-up fix landed, so the earlier option to fix it first is moot. Fullscreen differs from a
pop-up in what the shared mechanism must do:

- A pop-up has a veto before the effect, since the delegate returns no web view. Fullscreen has none.
- The pop-up is read inside a delegate call on the tab. Fullscreen needs a new observation point. No source reads
  `fullscreenState` today.
- A pop-up is one added tab. Fullscreen holds the screen until it exits.
- `programInput` carries a `paid` flag, one turn for each input. One click that both opens a pop-up and enters
  fullscreen would need a flag for each effect, or a decision that one turn covers both.
- A nil source makes the gate throw. The pop-up path swallows that with `try?`.

### How does a controller's run-gesture-script count?

- Treat it like a click, with the same carried source and the same bound.
- Leave it unbounded for now, and say so. This keeps a hole in the bound.

Checked 2026-12-15: the same hole is open for pop-ups today. A gesture script's `window.open` reaches the tab with
`byUser` false and no `programInput`, or a stale one, and spends no Opening turn. The pop-up fix and UTERM-075's
amendment name only click, scroll, press-key, and type-text. No test covers it. The answer here applies to both
effects.

### Does a controller's run-script with browser input count too?

Added 2026-12-15. `BrowserTab.runScript` runs a script through WebKit's public `callAsyncJavaScript` when the controller
also holds browser input. The probe showed that call lets a page enter fullscreen with no click.

- Treat it like a click, with the same carried source and the same bound.
- Run every `run-script` through the private evaluate with no activation. This changes what a controller with browser
  input can do in a page today.

### What puts the web view back when fullscreen ends?

Added 2026-12-15. The probe showed three exits that leave the web view with no superview: `closeAllMediaPresentations`,
a page dialog while fullscreen, and a host `removeFromSuperview` mid-fullscreen. Today fullscreen is off, so none of
them happens. Once it is on, the plain behavior is a pane with no page until something calls `BrowserView.show(page:)`
again.

- Observe `fullscreenState`, and when it reads not in fullscreen and the selected tab's web view has no superview, show
  it again.
- Exit only through `document.exitFullscreen()`, which restores the view. This leaves the dialog case and the host's own
  removals orphaned.

## Risks

- **WebKit moves the web view while it is fullscreen** — likelihood: certain, impact: high. The probe confirmed it, and
  three exits leave the web view with no superview. Mitigation: the open question "What puts the web view back when
  fullscreen ends?", and a hand check that enters fullscreen, selects another tab, closes the tab, and resizes the pane
  after exit, with uniterm's window in native full screen and without.
- **Charging after entry leaves the page fullscreen for a moment before the exit** — likelihood: high, impact: low.
  The probe measured about 0.6 s to enter and 0.65 s to leave, so a refused entry shows for about 1.3 s. Mitigation:
  none beyond the bound.

## Milestones

Milestones wait for the open questions above.

## Decision Log

- 2026-12-10: Drafted from the bug file after a triage run. The user chose to open a proposal over fixing it now, after
  the first estimate of one trivial decision proved wrong.
- 2026-12-15 (discovery run): A standalone `WKWebView` probe and a code trace checked the facts before design review.
  They are under "Facts checked on 2026-12-15". The milestone "M1: Check how WebKit holds the web view in fullscreen" was
  a design spike, which is not a milestone. The probe did its work, so it is removed. Correction of fact: Motivation
  said "Nothing in the tab can tell them apart." The pop-up fix gave the tab `programInput`. The option "Fix the pop-up
  bug first as its own change, then build on it" is removed, since that bug is fixed. Added: the pop-up gap in
  `run-gesture-script`, and two open questions, on `run-script` with browser input and on putting the web view back.
  No decision was made.

## References

- `spec/bugs/20261206-page-fullscreen-is-promised-and-never-enabled.md`
- `spec/bugs/20261207-controller-click-opens-pop-ups-with-no-budget.md`, fixed 2026-12-12
- `WKWebView.h` in the macOS SDK, the `fullscreenState` documentation
- UTERM-019: trusted input carries user activation
- UTERM-075: the controller budget
- ADR-14: a controller controls what it opened
