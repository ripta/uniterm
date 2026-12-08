# The docs and the review text say a page may enter fullscreen, and no browser tab allows it

**Status:** open
**Estimate:** medium; one non-trivial decision: how a page fullscreen that a controller causes meets UTERM-075's budget and ADR-14 P15 (see "Sweep critique"). Triage judged the direction trivial, and the 2026-12-07 sweep's critic disputed it. A WebKit check on how fullscreen moves the web view comes first.
**Observed:** 2026-12-06, traced in code while writing a hand check for trusted input

## Observed

Four places tell the user or a script author that trusted input lets a page enter fullscreen:

- the review paragraph for browser input in `ControllerReviewText.swift` near line 440
- the policy text in `ControllerPolicy.swift` near line 423
- the command docs for a click and for a trusted script in `BrowserApplet+Remote.swift` near lines 744 and 1044
- "Input" in `docs/scripting.md` near line 985

No source under `Packages/UnitermKit/Sources` sets `isElementFullscreenEnabled`. WebKit leaves it off by default, so a
page's `requestFullscreen()` should be refused in every tab. That would hold for the user's own click too.

## Options

The proposal for browser automation already settles the question. It says a page may enter fullscreen on trusted input (UTERM-019 "Trusted input carries user activation" and its risk table). The first option below restores that contract. The second would withdraw it, so it is not an equal choice.

- Turn element fullscreen on for browser tabs. A page then takes the whole screen from inside a pane. The proposal
  for the browser applet does not say how that should look or how the user leaves it.
- Leave it off, and take the word out of the four places above. The review text then stops naming a power the page
  never gets.

## Repro

The hand check `uterm-019-m6-trusted-click-sound` in the hand-check bundle clicks a bundled page's **Enter
fullscreen** button with trusted input. The page prints what the web view answered on its `fullscreen:` line.

## Triage 2026-12-07

Confirmed by a probe outside the repo: `WKWebViewConfiguration().preferences.isElementFullscreenEnabled` is `false` by default. A grep of `Packages/UnitermKit/Sources` finds no place that sets it. `BrowserTab.makeWebView()` in `BrowserTab.swift` builds every tab's configuration, including a pop-up's adopted one, and sets only `javaScriptCanOpenWindowsAutomatically`.

Fix: set `configuration.preferences.isElementFullscreenEnabled = true` beside that line. WebKit then shows its own fullscreen window and Esc leaves it, so no uniterm look or exit design is needed. Files: `BrowserTab.swift` and a test in `BrowserPopupTests.swift` or a sibling that asserts a tab's web view has the preference on, for a fresh tab and a pop-up. The test pins the fix. Page-driven fullscreen needs a real user gesture and a window server, so the full behavior stays with the hand check `uterm-019-m6-trusted-click-sound`.

## Sweep critique

A design critic checked the triage estimate on 2026-12-07. It agreed that enabling fullscreen is the right direction,
since four shipped texts and UTERM-019 state it. It disputed the estimate.

- A controller could take the screen with no bound. ADR-14 P15 says every effect a program can use carries a bound
  (`spec/adr/ADR-14-a-controller-controls-what-it-opened.md` near lines 74 and 106). UTERM-075 says a path added later
  takes the kind of its effect. `run-gesture-script` spends no budget, and neither does a `click` on a tab that holds
  the keyboard. A controller could loop `requestFullscreen()` and retake the screen after each Esc. A controller's
  `place-window` pays an Opening turn before it goes full screen (`WindowScripting.swift` near line 397).
- The options are to enable it and accept the unbounded path as a recorded P15 deviation, or to enable it and charge a
  kind on entry, or to enable it for the user's own input only. Charging means watching `WKWebView.fullscreenState`
  and exiting when the budget refuses, which reaches the host's budget gate.
- Not verified: whether WebKit moves the `WKWebView` into its own window while fullscreen. If it does,
  `BrowserView.show(page:)` and a tab's view drop call `removeFromSuperview` on a view WebKit holds. The constraints to
  the pane would be lost, and `hasFocus` would read false. A hand check that enters fullscreen, then selects another
  tab, closes the tab, and resizes the pane after exit settles it. Run it with uniterm's window in native full screen
  and without.
- A test that asserts the preference only pins the setting. The budget choice needs its own gate test.
- UTERM-005 never mentions fullscreen. UTERM-019's "as if the user had clicked" implies the user's own click may enter
  fullscreen, but it does not define how it looks or how the user leaves it.
