# A console watch goes silent after its program selects another tab

**Status:** open
**Validation:** confirmed 2026-12-20 in the UI test VMs, on macOS 26.7.4 and 27.3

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
