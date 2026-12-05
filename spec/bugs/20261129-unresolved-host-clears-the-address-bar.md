# A typed address whose host does not resolve disappears from the address bar

**Status:** fixed
**Fixed:** 2026-12-04

**Estimate:** small to medium; four non-trivial design decisions (what the bar holds, whether it is marked, where the failed address lives, when it clears). See "Fix".

## Observed

The user types an address into a browser pane's address bar and presses Return. The host name does not resolve. The
status bar shows a warning such as "Could not load http://nosuchhost.invalid/. A server with the specified hostname
could not be found." The address bar no longer holds what the user typed.

- In a new tab with no page, the bar goes empty.
- In a tab that already shows a page, the bar goes back to that page's address.

Either way the user loses the text. They cannot fix a typo in the host name without typing the whole address again.

## Cause

A failed load that builds no error page ends in `BrowserTab.report(_:for:isProvisional:)`
(`Packages/UnitermKit/Sources/BrowserApplet/BrowserTab.swift:1032`). It posts the warning only.

`LoadFailure` classifies a host that does not resolve, code -1003, as `.other`, so `loadErrorPage(for:failing:)` returns
nil (`BrowserTab.swift:1065`). No error page holds the failed address.

The tab's state change then calls `BrowserApplet.tabDidChange(_:)`
(`Packages/UnitermKit/Sources/BrowserApplet/BrowserApplet.swift:994`). That calls
`content.show(address: Self.address(of: changed))`. `address(of:)` (`BrowserApplet.swift:1555`) reads
`tab.currentURL`, which is the web view's `url`.

- After a provisional failure in a new tab, `url` is nil. `hasBegunLoading` is true, so the stored address is skipped
  too. The bar gets the empty string.
- In a tab with a page, `url` is still the old page's address. The bar gets that.

`BrowserView.show(address:replacingEdit:)` keeps the bar only while the user edits. `BrowserApplet.beginTypedLoad`
moves focus to the web view right after the submit, so the edit has already ended and the text is overwritten.

The same path likely applies to any typed load that fails into a warning and no error page. Only the unresolved host
was tested.

## Repro

A temporary package test in `BrowserAppletTests` used `BrowserHarness`. It set the address field's text, called
`applet.submit(address:)`, waited for the load to stop and the warning to post, then read the field. `.invalid` is
reserved by RFC 6761 and never resolves.

| Typed | Tab before | Expected bar | Actual bar |
|---|---|---|---|
| `http://nosuchhost.invalid/` | new, no page | the typed address | empty |
| `nosuchhost.invalid` | new, no page | the typed address | empty |
| `http://nosuchhost.invalid/` | showing a fixture page | the typed address | the fixture page's address |

Run with `make test-package-select PACKAGE_TESTS='ProbeUnresolvedHostTests'` on 2026-11-29. The probe was removed
afterwards.

By hand: open a browser pane, press Cmd-L, type `nosuchhost.invalid`, and press Return.

## Reconfirmed 2026-12-04

A temporary probe in `BrowserAppletTests` repeated the three repro rows against the current build. All three still fail. The bar was empty for both new-tab rows, and it held the fixture page's address for the third. The second row's warning names `https://nosuchhost.invalid/`, so the browser resolved the bare host to HTTPS. The probe was removed afterwards.

The code paths in "Cause" are unchanged. `BrowserApplet.address(of:)` still reads only `currentURL` or the stored record URL. It never reads `failedLoad`. No spec or ADR says what the bar shows after a failed load, so no contract makes this by design.

## Fix

Keep the failed address in the bar after a typed load fails. The design calls:

- What the bar holds. Options: the text the user typed, or the failing URL the browser resolved it to, such as
  `https://nosuchhost.invalid/` for `nosuchhost.invalid`. Safari and Chrome show the failing URL.
- Whether the bar marks it. Options: plain text, or the red invalid mark that `markAddress(invalid:)` already gives a
  refused address.
- Where the address lives. The tab already keeps `failedLoad` for a failure that builds an error page. Options: extend
  it to every failed typed load and have `address(of:)` read it, or add a failure page for an unresolved host so the
  existing error-page path covers it.
- When it clears. A tab switch, Escape, and the next load each need a defined result.

A regression test would repeat the three repro rows in `BrowserAddressTests`.

## Decided 2026-12-04

The user chose:

- The bar holds the failing URL the browser tried, such as `https://nosuchhost.invalid/` for a typed
  `nosuchhost.invalid`. This matches Safari and Chrome.
- The bar shows it as plain text. The red invalid mark means the browser refused the address, which is not true of a
  host that did not resolve. The status bar warning explains the failure.
- `failedLoad` is recorded for every failed provisional load, not only for one that builds an error page.
  `address(of:)` reads it. Reload's behavior for a warning-only failure does not change.
- The failed address belongs to its tab. A tab switch keeps it, Escape while editing returns to it, and the tab's next
  load replaces it.

## Fix

"Keep a failed load's address in the address bar". Every provisional failure that names its failing URL now records it in `failedLoad`, and `address(of:)` reads it first. The bar shows what the browser tried, as plain text. Reload still retries only while an error page shows. The tab's next load clears it, including Back and Forward. A tab switch keeps it, and Escape returns to it. `BrowserAddressTests` repeats the three repro rows and the tab, Escape, Back, and next-load cases. The repro rows failed before the fix.

A failure that builds an error page now shows the failing URL in the bar too. Before, the bar showed the old page's address or nothing.
