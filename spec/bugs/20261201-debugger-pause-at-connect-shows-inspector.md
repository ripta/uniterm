# A page that pauses at once can show the hidden inspector's window while it connects

**Status:** fixed 2026-12-04
**Fixed:** 2026-12-04
**Estimate:** medium. It needed a design call.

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

Decided by the user on 2026-12-04: both. The bridge's handling goes in at document start, and the window's show is
stubbed at document start too.

## Estimate

Checked 2026-12-04. The bug still reproduces. A hand run of the class shows it, see "Flaky test link".

The bridge hooks in late by construction. `InspectorConnection.establish` installs only the storage isolation script
at document start. The bridge's `waitUntilReady` polls until `InspectorBackend` and `InspectorFrontendHost` exist, then
calls `hook()`. That hook is also where `bringToFront` is stubbed. A pause before that point runs the frontend's own
handler. The handler calls the real `bringToFront`. `observeWindow` then sees the frontend's window and ends the
connect with `userInspector`.

Non-trivial decisions:

- Mechanism. Options are an early hook, a stub of `bringToFront` and `WI._debuggerDidPause`, or both. "Both" is the
  most complete. Whether `InspectorFrontendHost` and `WI` exist at document start is not checked. A probe settles it.
  Without `WI` at document start, the early hook needs a property trap on `InspectorBackend`.
- A pause that began before the hook. A stub alone may leave the page paused until the bridge takes over. Whether the
  bridge must resume it is a behavior call.
- Whether a window shown during connect should still count as the user's inspector, or only one shown after the
  bridge is ready.

Files the fix would touch: `InspectorConnection.swift`, `InspectorBridgeScript.swift`, and probably a new document-start
script beside `InspectorStorageIsolation.swift`. The script must come off the frontend on close, as the isolation
script does. Tests it reaches: `BrowserInspectorTests.DebuggerTests`, `BrowserDebuggerTests`, and the M8 smoke driver.

## Flaky test link

`spec/flaky-tests.md` suspects this race for two flakes in `BrowserInspectorTests.DebuggerTests`.

For `testAPagesOwnDebuggerStatementNeverPausesItWhileAControllerDebugs` the link is confirmed. Two runs of
`make test-package-select PACKAGE_TESTS=BrowserInspectorTests.DebuggerTests` on 2026-12-04 each failed it in about
1.7 s. A temporary probe showed that `DebugControl.start` threw
`InspectorStartFailure(end: BrowserInspector.InspectorWatchEnd.userInspector)`. That is this bug's outcome. The
`InvalidTransition { phase: idle targetPhase: failed(deinit) }` text is only how that error prints. The string is not in
this repo. The page is `/statements`, which runs `debugger;` from its first moment. The other tests in the class
passed. The probe is removed.

For `testAWorkerThatPausesInALoopIsResumedAndLeaksNoCallback` the evidence is against the link. Its failure came from
`foreignPauses(count: 1)` after the connect had succeeded. The connect race ends the connect itself, so it cannot
explain a count that stopped at 1. That flake has another cause, not found here. It passed in both runs.

## Fix note

Fixed on 2026-12-04 in "Hold a pause that lands before the bridge, and keep the hidden inspector's window down".

- A document-start script on the frontend view wraps the backend connection's `dispatch` as soon as the frontend
  creates it. From the first message that carries `Debugger.paused`, it holds that message and every later one, in
  order. When the bridge hooks in, it sends them through its own tap, which resumes a foreign pause and counts it.
- The same script replaces `bringToFront` from the start. The bridge keeps the original and restores it when it
  unhooks.
- The script goes on and comes off with the storage isolation script, so a document that runs it is reloaded or closed
  when the session ends, as a document on the replacement stores is.
- The regression test is `DebuggerTests.testAPageThatPausesAtOnceNeverShowsTheHiddenInspectorWhileItConnects`. It
  connects to the `/statements` page six times. Before the fix it failed within the first few connects with a
  `user-inspector` start failure. After the fix it passes.
- `testAPagesOwnDebuggerStatementNeverPausesItWhileAControllerDebugs` failed in 3 of 8 runs after the breakpoint test
  before the fix, and passed 8 of 8 after it.
- The WebKit smoke run on 2026-12-04 found 0 of 5 connects ended as a user inspector, and rewrote the record.

