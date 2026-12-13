# A controller's click can open selected pop-up tabs and spend no budget

**Status:** open
**Validation:** traced in code on 2026-12-07. Not run in the app or a test.
**Estimate:** medium; needs design. Four decisions are non-trivial and are named in "Triage notes".
**Observed:** 2026-12-07, by the design critic of a bug sweep, while checking the page fullscreen bug

## Observed

UTERM-075 bounds how often a controller adds a tab or changes the selection. Its Opening and Selection kinds cover
the browser's `open`, `open-tab`, and `select`. It also says "A path added later takes the kind of its effect".
ADR-14 P15 says every effect a program can use carries a bound.

A pop-up that a page opens on a controller's click adds a tab, and it may move the selection. Neither effect spends a
budget turn.

## Cause

A program's input reaches the web view through `BrowserWebView.deliver(_:)`. Its mouse-up goes through the same
`mouseUp(with:)` override as a real one, which calls `onMouseUp`. `BrowserTab.noteMouseUp()` then marks the link
gesture, with no check for a synthesized event.

When that click follows a link that opens a new window, the link decision marks `windowGesture` too. The next
`createWebViewWith` call consumes it as `byUser`. `BrowserApplet`'s pop-up path then skips `admitsScriptTab`, the
limit on tabs a page opens. When the opener is the selected tab, the pop-up opens selected.

`focus(_:for:)` in `BrowserApplet+Input.swift` spends a Keyboard turn only when the click moves the keyboard. A click
on a tab that already holds it spends nothing. Nothing in the pop-up path calls the host's budget gate.

A `window.open` from a click handler passes no link decision, so `byUser` is false. That pop-up meets the page's
script-tab limit, but it still spends no Opening or Selection turn.

## Repro

Not run. The traced path:

1. A controller with browser input opens a page with `<a href="/x" target="_blank">` in a tab that holds the keyboard.
2. It sends `click` on the link, again and again.
3. Each click should open a new selected tab, with no `rate-limited` refusal.

## Files

- `Packages/UnitermKit/Sources/BrowserApplet/BrowserWebView.swift`, `deliver(_:)` and `mouseUp(with:)`
- `Packages/UnitermKit/Sources/BrowserApplet/BrowserTab.swift`, `noteMouseUp()`, the link decision, and
  `createWebViewWith`
- `Packages/UnitermKit/Sources/BrowserApplet/BrowserApplet.swift`, the pop-up path and `admitsScriptTab`
- `Packages/UnitermKit/Sources/BrowserApplet/BrowserApplet+Input.swift`, `focus(_:for:)`

## Triage notes

Traced again on 2026-12-10. Nothing was run. The code matches the Cause section.

- `BrowserApplet.tab(_:openWindowWith:for:byUser:)` (`BrowserApplet.swift:1364-1421`) skips `admitsScriptTab` when
  `byUser` is true. It never calls the host's gate.
- `click` (`BrowserApplet+Input.swift:22-36`) spends only a Keyboard turn, and only when the keyboard moves.
- `BrowserInputTests.testASynthesizedClickLetsThePageOpenAPopUp` (line 862) pins that a synthesized click lets the page
  open a pop-up. `docs/scripting.md:1150` says a click counts as the user's click for the browser's own gates. Neither
  contract says the pop-up is free of budget. The fix keeps both.
- The pop-up arrives from a WebKit callback, after the command has replied. It holds no `command.budget`. A fix must
  carry the controller's source key from the click to that callback.

Decisions that are not trivial:

1. Which kind the pop-up spends. UTERM-075 says one command spends one kind, the kind of its main effect. The click
   already spends Keyboard. The pop-up could spend Opening, Selection when it opens selected, or nothing, as the page's
   own effect.
2. What happens when the budget is spent. The pop-up could be refused, opened in the background, or opened selected
   anyway. Each is observable to the page and to the user.
3. How the click's source key reaches the callback. The window gesture today carries only a time. Carrying a source key
   is new state that flows from a command to a later WebKit callback. CLAUDE.md "Applet Attributes" says to raise a
   hidden state flow as a decision.
4. Whether this counts as a UTERM-075 amendment. The proposal says a command counts only when it moves the keyboard or
   the selection, or opens something. A page's side effect is outside that wording. Settling the gap edits an
   implemented proposal's settled text, or records a new decision beside it.

A third reading on 2026-12-12 agrees with the notes above. It also found a tension behind decision 2. UTERM-075 line 146
says a refusal is immediate and nothing runs. A pop-up cannot meet that rule, since the click has already run when the
WebKit callback arrives. Any refusal at the callback is therefore a new kind of refusal, and the user must pick it.

A regression test is possible. It would click the link in `BrowserInputTests` until the Opening budget is spent and
expect `rate-limited` behavior. Its shape depends on decisions 1 and 2.

## Related

`20261206-page-fullscreen-is-promised-and-never-enabled.md` raises the same gap for a page's fullscreen request.
