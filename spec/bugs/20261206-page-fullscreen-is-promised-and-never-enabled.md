# The docs and the review text say a page may enter fullscreen, and no browser tab allows it

**Status:** fixed 2026-12-20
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

## Re-triage 2026-12-10

Still a bug. A grep of `Packages/UnitermKit/Sources` finds no `isElementFullscreenEnabled` and no `fullscreenState`. UTERM-019 lines 217, 872, and 1408 and `docs/scripting.md` line 1117 still promise page fullscreen. No proposal Decision Log or ADR has settled the budget question since the critique.

The critique's reason holds. ADR-14 P15 (line 74) and line 106 say an effect without a bound does not meet P15. A controller-driven page fullscreen would have no bound. Judged needs-design. The decision is how a controller-caused fullscreen meets UTERM-075's budget and P15. The WebKit check on how fullscreen moves the web view is still not done.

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

## Triage 2026-12-10, interactive run

Still reproduces: no source sets `isElementFullscreenEnabled` or reads `fullscreenState`. The user first chose to fix it now with an Opening turn charged on entry. Reading the code showed the estimate was wrong, so the user chose a proposal instead. The estimate is large, not medium.

- A user's click and a controller's click both reach `BrowserWebView.mouseUp` and fire `onMouseUp`. The tab cannot tell them apart. `SynthesizedEvents.contains` would.
- WebKit has no hook that vetoes entry. The bound charges after entry and exits on a refusal.
- The charge fits the existing `applet(_:take:for:move:)` gate with a `move` that returns true. No new host method.
- The command's budget source must reach the tab from a click and from `run-gesture-script`. The pop-up bug `20261207-controller-click-opens-pop-ups-with-no-budget` needs the same plumbing.
- Still unchecked: whether WebKit moves the web view into its own window, and which public call leaves fullscreen.

The design questions are in UTERM-078.

## Fixed, 2026-12-20

Every browser tab and pop-up now has element fullscreen on, under the bound UTERM-078 settled. The user's own click enters
fullscreen, and Esc brings the page back into its pane. A program's input spends one Opening turn for each entry, and a
program with no turn gets no fullscreen. A page that does not leave when asked gets a panel after 10 seconds.

The charge needed two host methods after all, one that reads the wait for a turn and one that notes a refusal without
spending. The user's click works after a program was refused, in the same document and in one loaded after. A script of
uniterm's own touches the page's prototypes at document start, and a load that replaces the page turns the preference on
for itself once the old page holds no activation. `BrowserFullscreenUITests` proves a program's click through a
controller, a program with no turn whose page asks late, the user's click and Esc, a pop-up, native full screen, a page
dialog, a tab switch of an idle and a busy page, a paused page, the panel over a busy page, and a page that goes away in
fullscreen by every way a tab, a pane, a window, a run, or a process ends. The package tests prove the charge, the
preference switch, the report of a refusal, and the bound.

What stays undone is in UTERM-078, M2's "As built". The parts a user can meet:

- While a program is out of turns, a frame that loads has no fullscreen function. Neither has a page loaded from one that
  was too busy to answer. Loading it again brings the function back.
- Real hardware, native full screen, VoiceOver on the panel, and the user's newer macOS build are hand checks.
