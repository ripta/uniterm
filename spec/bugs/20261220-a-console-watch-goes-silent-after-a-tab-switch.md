# A console watch goes silent after its program selects another tab

**Status:** open
**Estimate:** medium; no open design decisions. Landing waits on how the compatibility record handles a source change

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

## Investigation notes

Triage run on 2026-12-23. The cause is found, and a fix is built and withdrawn. The tab switch plays no part.

- Reproduced in a package test against real web views, on macOS 26.6.2, with no tab switch. A page logged on a timer.
  About 5 s after the watch started, lines stopped arriving while the page went on logging. No `stopped` or `lost`
  event came. An 80 s run never recovered.
- Cause: the inspector's frontend page has no window, and WebKit suspends such a page a few seconds after the host's
  last call into it. The page's target goes on sending it events, and they wait there. WebKit reported the frontend
  view as suspended while the lines were held.
- What did not help, each tried on the frontend: App Nap off, process suppression off, hidden-page timer throttling
  off, DOM timer throttling off, and `_setThrottleStateForTesting:` with states 1 and 2. Putting the frontend in a
  window ended the watch, since the connection reads a frontend in a window as the user's inspector.
- What helped: a call from the host into the frontend. With one call a second, every line arrived.
- The fix is in "Call into the hidden inspector page so WebKit keeps it running", which was reverted. While a session
  admits commands, the connection calls into its frontend once a second. Its test is
  `BrowserConsoleTests.testAWatchKeepsReportingAfterItsFirstSeconds`. The test calls into the page each second,
  since the test window is not on screen and WebKit would suspend the page too.
- With that fix, `BrowserInspectorTests` and `BrowserAppletTests` passed in the VM, 1323 tests, as did
  `BrowserRemoteUITests`, `BrowserFullscreenUITests`, and the smoke tests on 26.6.2.
- Why it was withdrawn: the fix changes the `BrowserInspector` sources, so the adapter revision changes and every
  entry of the compatibility record goes stale. Only 26.6.2 could be recorded again. The entries for 26.7.4 and 27.3
  were dropped, which turned the private browser features off on those builds.
- What it waits on: today any change to the module's sources needs a smoke run on every build the record names, and a
  build with no VM at hand needs an image of about 27 GB. That cost is ruled out as routine. The record's process has
  to change first, so that a source change does not turn features off or call for new images. Then the reverted commit
  can be applied again.
