# A closed terminal tab's waiting directory check still starts once a slot frees

**Status:** fixed 2026-12-26
**Fixed:** 2026-12-26
**Validation:** not confirmed by a run; traced through the code. The same pattern failed a test in File Explorer, which
now withdraws its waiting checks.
**Observed:** 2026-12-23

## Observed

A terminal tab waits for its directory check in line when the resolver's bound is full, as it can be with folders parked
on dead mounts. Closing the tab, or its pane, leaves that check in line. It starts once a slot frees, and calls the
kernel for a tab that no longer exists. The answer is dropped. On a dead mount the call holds a thread and one of the
resolver's slots, which every other terminal, panel, script, and layout shares. Nothing shows it, and ADR-05 P4 asks
that work kept alive after a close be bounded and visible.

"Start in Home Folder" leaves the replaced check in line the same way.

## Cause

`beginCheck` in `Packages/UnitermKit/Sources/TerminalApplet/TerminalApplet.swift` keeps a task that calls
`DirectoryResolver.resolve` in `pendingStarts`. Closing a tab and `startSelectedTabInHome` drop the task from
`pendingStarts` without cancelling it, and `close` leaves it there. A waiting `DirectoryResolver.check` stays in line
even when its task is cancelled.

`DirectoryResolver.panelStart` has the same shape, traced only. It cancels its check's task once the panel opens in the
home folder, and a waiting check still starts.

## Repro

Not run. A test would build a resolver with a bound of one over a `DirectoryGate`, park one check, start a terminal tab
on a second folder so its check waits, close the tab, start a third folder's check, and open the gate once. The paths the
gate saw should be the first and the third. The trace says they are the first and the second. The same steps with
`startSelectedTabInHome` cover the button. `testAClosedPanesWaitingCheckNeverStarts` in `FileExplorerAppletTests` is
the model.

## Fix

Keep the task, cancel it when the tab closes, the pane closes, or the button replaces it, and ask through
`DirectoryResolver.checkUnlessCancelled`. The reported, then starting, then home order has to stay. A cancelled walk
ends at home, so the reply must still be dropped for a closed tab or a replaced generation, as `finishCheck` does today.

No design call.

## Fix note

The resolver keeps no line and no bound, so no check waits to start. A terminal cancels its check when the tab or pane
closes, when "Start in Home Folder" replaces it, and when Try Again replaces it. A cancelled check is withdrawn from the
lookup helper once nothing else waits on it. `panelStart` withdraws its lookup when its caller is cancelled and when it
stops waiting. The tests in `TerminalUncheckedTests` and `DirectoryResolverTests` pin this.
