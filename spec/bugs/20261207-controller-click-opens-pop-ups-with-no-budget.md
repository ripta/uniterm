# A controller's click can open selected pop-up tabs and spend no budget

**Status:** open
**Validation:** traced in code on 2026-12-07. Not run in the app or a test.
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

## Related

`20261206-page-fullscreen-is-promised-and-never-enabled.md` raises the same gap for a page's fullscreen request.
