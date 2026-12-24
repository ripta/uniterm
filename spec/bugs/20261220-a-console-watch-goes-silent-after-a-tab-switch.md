# A console watch goes silent after its program selects another tab

**Status:** fixed 2026-12-23
**Fixed:** 2026-12-23. See "Investigation notes".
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

## Investigation notes

Triage run on 2026-12-23. The cause is found and fixed. The tab switch plays no part.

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
- The fix is in "Call into the hidden inspector page so WebKit keeps it running". While a session
  admits commands, the connection calls into its frontend once a second. Its test is
  `BrowserConsoleTests.testAWatchKeepsReportingAfterItsFirstSeconds`. The test calls into the page each second,
  since the test window is not on screen and WebKit would suspend the page too.
- With that fix, `BrowserInspectorTests` and `BrowserAppletTests` passed in the VM, 1323 tests, as did
  `BrowserRemoteUITests`, `BrowserFullscreenUITests`, and the smoke tests on 26.6.2.
- It was withdrawn once, because a change to the `BrowserInspector` sources made every entry of the compatibility
  record stale, and only 26.6.2 could be recorded again. That turned the private browser features off on 26.7.4 and
  27.3.
- The user then ruled out a hard gate by macOS version. See the Decision Log of UTERM-020. A capability is now on when
  any recorded build passes it, and a source change makes no entry stale. So the fix landed again, in "Call into the
  hidden inspector page so WebKit keeps it running, again", with the record's three entries as they were.
- Checks on the final tree, in the VM: `BrowserInspectorTests` and `BrowserAppletTests`, 1325 tests, 21 skipped. The
  only failures were three assertions of `WebContentProcessLogStoreTests`, which the selection ran inside the large
  test process. It reads the log store, needs a process of its own, and passed alone. `BrowserRemoteUITests`, 12
  tests, 0 failures, with no process outside the build reached. The smoke tests passed on 26.6.2.
