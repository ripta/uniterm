# A controller's run-script grants the page user activation without browser input

**Status:** open
**Validation:** reproduced through `run-script` on macOS 26.7.3 (25G342), WebKit 21624.5.1.11.3. A throwaway package
test did it, and UTERM-020 M4's smoke driver had measured the public WebKit calls first.

## Observed

A controller holding only browser script can make a page open a pop-up. The page's own script cannot do that, and
UTERM-019 says only trusted input carries user activation. Browser input's review text names pop-ups and the other
powers activation unlocks. Browser script's text does not, so the user approves those powers without being told.

## Cause

`run-script` evaluates through WebKit's public `callAsyncJavaScript` in `BrowserTab.runScript`. On this build, WebKit
treats a script that the app evaluates through `callAsyncJavaScript` or `evaluateJavaScript` as running with user
activation. UTERM-020 M4's
driver measured it with `javaScriptCanOpenWindowsAutomatically` off. A page's own `window.open` opened nothing. The
same `window.open` from the public calls opened one window each.

UTERM-019 "Trusted input" says "Trusted input carries user activation". UTERM-020 "Permissions" puts script
evaluation with a user gesture under browser input. Both assume plain script evaluation carries none.

## Repro

1. Give a controller browser script only, and open a controller tab on a page with no click handlers.
2. Send `run-script` with the source `window.open("https://example.com/")`.
3. Expected, by UTERM-019: no window opens, as for the page's own script.
4. Actual: a pop-up opens.

A throwaway package test ran these steps. It used the browser test harness and the controller driver with the powers
navigation, read, and script. The tab's `javaScriptCanOpenWindowsAutomatically` was off, as the browser sets it. The
test sent `run-script` with `window.open('/popup'); return 1`. The pane went from 2 tabs to 3. The test was not kept,
since it asserts the bug.

## Fix

A design call with these options:

- Withhold activation from plain script evaluation. That needs a private call that evaluates without a gesture, such
  as `_evaluateJavaScript:...withUserGesture:NO`. UTERM-020 M4 found it opens nothing. The call would join the
  private module and its compatibility record, so `run-script` would depend on the record on untested builds.
- Keep the behavior, and say in browser script's review text that its scripts run with user activation. Then
  `run-gesture-script` adds no power over `run-script` on this build, and its browser input requirement could go.
- Require browser input for `run-script` too. Its review text already names the activation powers.

Decided 2026-11-30 by the user: combine the first and third options. Where the compatibility record covers the build,
`run-script` evaluates through the private call without a gesture. Where it does not, `run-script` also requires
browser input. The contract then holds on every build.
