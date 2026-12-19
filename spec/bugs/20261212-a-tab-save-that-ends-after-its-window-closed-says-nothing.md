# A tab save that ends after its window closed says nothing

**Status:** fixed 2026-12-16
**Fixed:** 2026-12-16
**Estimate:** small to medium; one non-trivial design decision, settled by the user on 2026-12-16 (see "Fix
2026-12-16")
**Observed:** 2026-12-12, in review of the browser's Save Tabs As

## Observed

The user chooses Save Tabs As, then closes the window while the write runs. The write fails, or it succeeds. Either
way no notice says so. A failed save looks like a finished one.

A pane closed while its window stays open is not affected. Its outcome reaches the window's status bar.

## Cause

- Closing a window's last pane closes the window, in `MainWindowController.swift` near line 1657. Close Window does
  the same near line 1709.
- `windowWillClose`, near line 2199, calls `onClose`. That reaches `WindowSet.windowDidClose`, near line 1090, which
  drops the controller's owning reference.
- `PaneStatusHost.window` is weak, in `PaneStatusHost.swift` line 18. `tellTabSave` in
  `BrowserApplet+SaveTabs.swift` delivers through `window?.statusCenter`, which is nil by then.

## Owners after close

Checked 2026-12-12 against `WindowSet.swift` and `MainWindowController.swift`.

- `WindowSet.controllers` drops the controller in `windowDidClose`. Its `closing` list holds it for one main-actor
  turn only, as its doc says.
- `onClose` and the other callbacks that `register` installs capture the set weakly or the controller not at all.
- `keptWindows` holds a different type, `KeptWindowController`, not this controller.
- Three tests assert the controller is freed after close, one with undo state and one with a held close step.
  They are `testClosingAWindowClosesItsAppletsAndReleasesItsController`,
  `testAWindowWithUndoStateIsReleasedWhenItCloses`, and `testAHeldStepDoesNotKeepItsControllerAlive`.
- `statusCenter` is a `let` on the controller. Its placement objects belong to the controller. Nothing else holds
  it, so it goes with the controller.
- The window's `hosts` table is the only strong owner of a `PaneStatusHost`. `Applet.host` is weak. So once the
  controller is freed, the host is freed too and `applet.host` reads nil. `PaneStatusHost.window` is nil as well.
  `tellTabSave` then calls `host?.applet(...)` on nil.
- The write is not cancelled by the close. `paneWillClose` and `close` end save handles, and the doc on `end` says a
  write already running is left to finish.

So a late notice finds no window, no host, and no status center. The drop is by two layers, not one. A fix that keeps
only the weak `window` alive would not be enough. The route must not hang on the window or on the window's host table.

## Repro

Not run. The expected steps:

1. Open a browser pane as the window's only pane, and choose Save Tabs As to a slow volume.
2. Close the window while the write runs.
3. Make the write fail.

Expected: a notice says the save failed. Actual, by the trace: nothing.

## Fix

Deliver the outcome somewhere that outlives the window. This needs one design call: where.

- The key window's status bar.
- An app-modal alert, as the screenshot service shows for its own write failure.
- The window set's own `post`, which `WindowSet` uses near line 1078 when it has no controller.

## Design call

Decision: where the outcome shows once the window is gone. No contract, ADR, or proposal names the answer. Two
patterns in the code point different ways.

- `WindowSet.postLimitLine` is not a true precedent. It posts uniterm's own line about a program's budget. The line has
  no pane identity and is not the outcome of a user's action. Its fallback is the active window, then `WindowSet.post`.
  `post` holds up to 32 messages while no window is open and shows them in the next window that opens.
- The screenshot service shows an app alert for its own write failure. That case has a live window to put a sheet on.

Options:

1. The active window's status bar, through the window set. It fits the browser's "the user hears the outcome as for
   their own save". With no other window, the set holds the notice until a window opens. The app stays running after
   its last window closes, so that may be long after the write.
2. An alert. A sheet on the active window, or an app-modal alert when none is open. It shows at once, even for the
   last window. It interrupts, and it differs from how the same save reports with its window open.
3. The active window's status bar when one is open, and an alert when none is. It shows at once in both cases. It
   has two paths.
4. Drop the notice, as today. This leaves a failed save looking finished.

Whichever is chosen, the route needs an owner that outlives the window, such as the window set, reached by the applet
or the host without going through the window. That is part of the fix and not a second decision.

The map viewer shares this remaining case. Its fix for a pane that closes while its window stays open is in.
What stays open for the map is a pane that was its window's only pane. The same choice answers both.

## Fix 2026-12-16

The user asked which option was most robust. The answer was option 3, and the fix builds it. The active window's bar
shows the outcome when a window is open. An alert shows it when none is.

A regression test reproduced the drop first, through a real window set. A browser pane's held write failed after its
window closed, and the window that was left showed nothing. Two applet tests failed the same way, one for the
browser and one for the map, with the host dropped as a closing window drops it.

- `AppletKit/Applet.swift`: a new `AppletOutcomeRoute`, and a new `AppletHost` requirement, `outcomeRoute()`.
  `AppletAlerts.swift` delivers an outcome through it.
- `WindowKit/PaneOutcomeRoute.swift`: the route holds the pane's host weakly and the window set strongly. While the
  pane's window is open, the outcome shows there as the pane's own notice, as before.
- `WindowKit/WindowSet.swift`: once the window is gone, the active window's bar shows the outcome, with uniterm as its
  source. A pane number from the closed window would name another pane there. With no window open, an alert shows it
  at once.
- `BrowserApplet+SaveTabs.swift` takes the route when a save begins. The map's tab takes it before its write, since
  the tab holds its pane weakly, so the pane may be gone too.
- Tests: `LateSaveOutcomeTests` covers both window cases. `BrowserTabSaveTests` and `PinEditSafetyTests` each gained a
  test for an outcome that outlives its host. The test hosts implement the new requirement.

A save that ends after its window closed now says how it ended. Every browser outcome takes this route, success
included. The map's write failure takes it, as before only the failure outlives its pane.
