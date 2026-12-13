# The quit guard's comment says every route to quit passes through it, which is not known for a logout

**Status:** open
**Found:** 2026-12-10, while writing hand-check guides
**Triaged:** 2026-12-12 (comment already corrected; the remaining question needs a hand check; see investigation notes)
**Estimate:** needs-design. Small in code, but the fix depends on a probe no sweep can run. Two decisions are
non-trivial. See "Triage notes".

## Observed

The doc comment on `UnitermApplication.holdsQuit` says: "Every route to quit passes through `terminate(_:)`, so one
guard here covers the Quit menu item and a quit Apple event" (`App/UnitermApplication.swift:13-14`).

UTERM-051's M2 As built says this is not known: "Whether every quit Apple event, such as a logout's, passes through
`terminate(_:)` rests on AppKit's routing, which is not documented here"
(`spec/proposals/UTERM-051-launch-reads-the-layout-off-the-main-thread.md:400-401`).

The comment states as fact what the proposal records as open. A reader of the code would take the guard as complete.

## Cause

The guard was added after two UI runs showed that a second Cmd-Q ended the process while the first quit waited on the
layout read. Cmd-Q goes through the Quit menu item to `terminate(_:)`, and the override at
`App/UnitermApplication.swift:19-26` drops it. `LayoutUITests` proves that route. UTERM-051's As built names no test
and no probe that sends a quit Apple event, or a logout's, while a quit is held.

If a logout's quit does not pass through `terminate(_:)`, the guard misses it. The same As built block says what
follows: the process ends at once, the delegate is not called again, and the launch does not finish.

## Repro

Not run. The claim cannot be read from the code. A probe settles it:

1. Start a debug build with `UNITERM_TEST_HOLD_LAYOUT_READ` set to a file that does not exist yet, so the layout read
   is held.
2. Press Cmd-Q once, so a quit waits.
3. Send the app a quit Apple event, as `osascript -e 'tell application "uniterm" to quit'` does. Then repeat with a
   real logout.
4. Expected, by the comment: the log says "A repeat quit during the layout read was dropped" each time, and the
   process lives until the read is released. If the line is missing and the process ends, the comment is wrong and the
   guard has a hole.

## Fix

- Run the probe. If both routes reach `terminate(_:)`, keep the comment, and correct UTERM-051's As built with the
  result. If one does not, guard that route too, where the Apple event is handled, and then the comment holds.
- Until the probe runs, the comment should say what is proved. The Quit menu item is proved by `LayoutUITests`. A quit
  Apple event and a logout are assumed.

Rewording alone leaves the possible hole in place. The probe is the fix that settles the behavior.

## Triage notes

Read 2026-12-10. Traced, not run. The comment is still as quoted. The only override of quit is `terminate(_:)` in
`App/UnitermApplication.swift:19-26`. No code installs an Apple event handler for a quit event. `App/AppDelegate.swift`
reads only the open event (`application(_:open:)`). The UTERM-051 session report calls the logout route "inferred, not
observed" (`spec/reports/20261207-uterm-051-m1-m3-launch-reads-layout-off-main.md:232-234`).

No contract settles the choice. UTERM-051's As built (lines 396-402) and its report record the gap as open. No ADR or
proposal text says the guard must cover every route, and none says rewording is enough.

Non-trivial decisions:

1. Reword the comment, or make the code guard every route. Rewording is the cheaper option, but it only changes what the
   docs claim and leaves a possible hole. Guarding means a handler for the quit Apple event. That handler replaces
   AppKit's own routing for a logout, which changes behavior a user can observe. Which one is right depends on the probe.
2. Who runs the probe, and whether the logout route is probed at all. The probe needs a running app and a real logout.
   A sweep never launches the app, and the UI suite cannot log the user out.

A failing package test cannot cover either option. `App/` is the app target, not a package, so `UnitermApplication` is
out of reach of `make test-package-select`. A reword has no test. A guard for the Apple event route could be pinned by
a UI test that sends `osascript -e 'tell application "uniterm" to quit'` while a read is held, in `LayoutUITests`. That
test fails before the fix only if the probe shows the hole. A logout has no test. A sweep cannot land this fix with a
failing test.

## Hand checks, 2026-12-10

Both probes are in the hand-check bundle. Neither has been run.

- `uterm-051-m2-quit-event-after-held-quit` sends a quit Apple event as the second quit, from the Dock's **Quit**. Its
  helper prints a `ROUTE` line that says whether the guard dropped it. The Dock is assumed to send the same event
  `osascript` does.
- `uterm-051-m2-logout-after-held-quit` does the same with a real logout. It was in the bundle already.

## Decision, 2026-12-10

The user picked on 2026-12-10: probe the quit Apple event with a UI test, then act on the result. If the guard
misses the event, guard it where the event is handled. The comment names a logout as assumed until the logout hand
check is run. If the test runner may not send the event, the hand check in the bundle stands in.

## Investigation notes, 2026-12-12

Read the code again. `App/UnitermApplication.swift:12-19` now says the Quit menu item is proved and the Apple event is
assumed. The only quit override is still `terminate(_:)`. No Apple event handler for quit exists under `App/`. The
original defect, a comment that states an unknown as fact, is fixed. What remains is the unproved route. No sweep can
run that probe. It needs a running app and a real logout. The two hand checks named above are the only way to settle it.
Nothing to change until they report.

## Partial fix, 2026-12-10

The comment now says what is proved. The Quit menu item comes through `terminate(_:)`. A quit Apple event is named as
assumed.

The probe by UI test could not run. `NSRunningApplication.terminate()` returned false from the test runner, so the
runner may not send the event. The test was dropped. It aimed at the build under test by its bundle path, so it could
not have reached another uniterm.

What the attempt left behind is kept. The guard now tells the debug test hook when it drops a quit, and the hook
writes `<release file>.dropped-N`. `LayoutUITests/testARepeatedQuitKeyDuringTheHeldReadStillEndsInTheFirstQuit` waits
for that file. So it now proves the guard dropped the second Cmd-Q, where before it only saw the app outlive the key.

Still open: whether a quit Apple event and a logout pass through the guard. The hand checks
`uterm-051-m2-quit-event-after-held-quit` and `uterm-051-m2-logout-after-held-quit` answer that. If either shows the
process ending, guard the event where it is handled. If both show the drop, state it in the comment and close this
bug.
