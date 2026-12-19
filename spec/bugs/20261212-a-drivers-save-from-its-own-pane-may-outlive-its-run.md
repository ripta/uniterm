# A driver's save from its own pane may outlive its run

**Status:** not-reproducible 2026-12-16
**Resolution:** the case cannot happen. A browser pane cannot host an exec driver, so no driver saves from its own
pane. A run's end also ends the own-pane grant by its own name. See "Triage 2026-12-16".
**Observed:** 2026-12-12, by a triage agent in a bug sweep, while it traced a driver's `wait-save` at a run end

## Observed

A run's end closes the saves its driver started. It finds them by the caller's name. Two places build that name.

- A driver's command to its own pane carries `ExecDriverChannel.caller(paneIdentity:)`. That is
  `AppletCaller(grant: "driver <pane identity>")`, in `ExecDriver/ExecDriverChannel.swift` lines 23 to 25 and 726 to
  728.
- `ownerEnded` in `MainWindowController+Control.swift`, near line 389, builds `AppletCaller(grant: owner.description)`.
  It passes that to the applet's `grantDidEnd`, which calls `endSaves(of:)` in `BrowserApplet+ProgramSave.swift`.

If the pane identity and the owner's description differ, a save made from the driver's own pane does not match at a
run end. Its Save panel would stay up, and its handle would stay live. The doc comment on `caller(paneIdentity:)` says
the window names the owner another way, and that the window ends the grant by this name. That suggests the names are
meant to match, but the match was not traced.

A driver's command to another pane is not affected. It carries `AppletCaller(grant: owner.description)`, in
`MainWindowController+Exec.swift` near line 765, which is the same value.

`docs/scripting.md`, near lines 1247 to 1248, says withdrawing the approval in the driver's own pane ends the saves.
If the names differ, that line is wrong too.

## Repro

Not run. The first step is a trace: compare `GroupOwner.description` for a driver with the pane identity its channel
gets. If they are equal, close this bug as not a bug.

If they differ, and a browser pane can host a driver:

1. Start a driver in a browser pane. Have it call `save-tabs` on its own pane.
2. End the run while the Save panel is up.

Expected: the panel closes and the handle ends. Actual, if the names differ: the panel stays.

## Fix

Not estimated. It depends on the trace.

Related: `20261212-a-drivers-wait-save-fails-as-refused-when-its-run-ends.md`. Its regression test should cover a save
from the driver's own pane too.

## Triage 2026-12-16

The trace settles it. No run was needed.

- The two names do differ. A driver's own-pane grant is now `driver <pane identity> run <id>`
  (`ExecDriverChannel.caller(paneIdentity:run:)`). `GroupOwner.description` is `driver <id>`.
- The difference is by design. Each name is ended on its own path. `releaseDriverOwner`, in
  `MainWindowController+Exec.swift`, tells the driven applet that `ownGrant` ended. Then its `ownerEnded` call ends
  the owner's grant for every pane. The browser's `grantDidEnd` ends that caller's saves through `endRun(of:)`.
- A browser pane cannot host a driver in any case. Its control support is `[.disconnected, .remoteControlled]`, in
  `BrowserCommands.swift`, with no exec. `declareExecDriver` refuses an applet without exec support. The support has
  read this way since "Let a controller drive its own browser tabs", before the bug was filed. `save-tabs` exists only
  on the browser, so no driver can save from its own pane.
- The line in `docs/scripting.md` holds. A run's end dismisses the panel of every save the driver made, and
  `ExecDriverReadTests.testADriversWaitSaveIsEndedByTheBrowserWhenItsRunEndsOrIsRevoked` proves it for a member pane.
