# A console watch goes silent after its program selects another tab

**Status:** fixed 2026-12-23
**Fixed:** 2026-12-23. See "Resolution".
**Estimate:** medium; no open design decisions

## Observed

A program watches the console of tab a with `watch-console`, then selects tab b. From then on its reader gets no more
`console-message` events from tab a. That holds after it selects tab a again, after tab a reloads, and after a second
`watch-console`. The page's own reports to the fixture server show it went on logging. The reader gets no `stopped` or
`lost` event either, so the program cannot tell that the watch ended. Navigation events on the same reader keep arriving.

This breaks the contract `docs/scripting.md` gives at `watch-console`. A watch either reports what the page logs or ends
with an event that says why.

## Cause

Unknown. Seen while tracing two fullscreen UI tests on macOS 27.3. On 26.7.4 one of them passed only because its message
arrived before the watch went quiet.

Not confirmed: in a probe that logged once a second, delivery stopped after about 4 messages with no tab switch at all, on
both builds. The probe's own tracing may have caused that.

## Repro

1. In a controller script, open two tabs, a and b, and call `watch-console` on tab a.
2. Have the page in tab a log once a second, and also report each log to a fixture server.
3. Select tab b, then select tab a again.
4. Expected: the reader gets each `console-message`, or an event that ends the watch. Actual: no event at all, while the
   server shows the page still logging.

## Fix

Find where the watch loses tab a when another tab is selected. The inspector connection, the console watch's subscription,
and the applet's handling of a background tab are the places to look. Whatever ends the delivery must also send `lost`
with a reason, so no watch can end in silence.

## Resolution

Triage run on 2026-12-23. The cause is found and fixed. The tab switch plays no part in it.

- Reproduced in a package test against real web views, on macOS 26.6.2, with no tab switch. A page logged on a timer.
  About 5 s after the watch started, lines stopped arriving while the page went on logging. No `stopped` or `lost`
  event came. An 80 s run never recovered.
- Cause: the inspector's frontend page has no window, and WebKit suspends such a page a few seconds after the host's
  last call into it. The page's target goes on sending it events, and they wait there. WebKit reported the frontend
  view as suspended while the lines were held. A watch looked fine in the tests because their lines came in its first
  seconds.
- What did not help, each tried on the frontend: App Nap off, process suppression off, hidden-page timer throttling
  off, DOM timer throttling off, and `_setThrottleStateForTesting:` with states 1 and 2. Putting the frontend in a
  window ended the watch, since the connection reads a frontend in a window as the user's inspector.
- What helped: a call from the host into the frontend. With one call a second, every line arrived.
- Fix: while a session admits commands, the connection calls into its frontend once a second, at
  `InspectorLimits.keepAwake`. A line can now wait there for up to a second. The same call keeps the network watch,
  the debugger, and the other features of the session delivering.
- The watch still sends no event when WebKit holds its lines. With the fix the hold lasts a second at most.
- Regression test: `BrowserConsoleTests.testAWatchKeepsReportingAfterItsFirstSeconds`. Without the fix its newest
  line was from the page's third second. With it, the line from the ninth second arrives. The test calls into the page
  each second, since the test window is not on screen and WebKit would suspend the page too.
- Files: `InspectorConnection.swift` and `InspectorIngress.swift` in `BrowserInspector`, the module's
  `adapter-source-digest.txt` and `webkit-compatibility.json`, and `BrowserConsoleTests.swift`.
- The change is to the inspector adapter, so the compatibility record was made again, on 26.6.2. Its 14 capability
  results match the entry it replaces. The entries for 26.7.4 and 27.3 are gone. See
  [20261223-the-webkit-record-covers-26-6-2-only](20261223-the-webkit-record-covers-26-6-2-only.md).
- Checks, in the VM: `BrowserInspectorTests` and `BrowserAppletTests`, 1323 tests, 21 skipped, 0 failures;
  `BrowserRemoteUITests` and `BrowserFullscreenUITests`, 36 tests, 0 failures, with no process outside the build
  reached; `make test-webkit-smoke`, pass. `make lint` passes. The package run left one `ListConverterHelper` abort
  report, from a test's own fault injection.
