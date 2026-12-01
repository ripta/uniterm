# A page that pauses at once can show the hidden inspector's window while it connects

**Status:** open
**Estimate:** medium. It needs a design call.

## Observed

A page that runs `debugger;` from its first moment can pause before the bridge hooks into the hidden frontend. The
frontend then handles the pause itself. It calls `bringToFront`, which shows its window. The session reads the
window as the user's inspector, and the connect ends as a user-inspector handoff.

The M8 smoke driver connects 5 times to such a page, and reports how many connects lose the race. One earlier run lost
one connect. The final run lost none. Measured on macOS 26.7.3 (25G342), WebKit 21624.5.1.11.3.

## Cause

There is a window between the frontend's `Debugger.enable`, which happens at connect, and the bridge installing its
hooks. During that window the frontend's own `WI._debuggerDidPause` runs. M7 made breakpoints inactive, and M8 made
foreign pauses auto-resume. Both apply only once the bridge is in. The race predates M8.

## Repro

1. Open a controller tab on a page whose first script runs `debugger;` in a tight loop.
2. Start a console watch.
3. Repeat the connect. Some connects end as `user-inspector`, and the inspector window shows.

## Fix

A design call between these options:

- Hook the bridge before the frontend connects its backend, for example with a document-start user script on the
  frontend view, as the storage isolation already does.
- Keep the frontend's window from ever showing, by stubbing `bringToFront` and `WI._debuggerDidPause` at document
  start.
- Both: hook early, and stub the window's show at document start.
