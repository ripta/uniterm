# A driver's wait-save fails as refused when its run ends

**Status:** open, not confirmed
**Validation:** not confirmed. Traced through the dispatcher's order at a run end. No test drives an exec driver
that holds a read grant through a waiting `wait-save`.
**Observed:** 2026-12-12, in the final review of the browser's program save

## Observed

An exec driver that holds a read grant calls `save-tabs` on a browser pane, then waits with `wait-save`. The run
ends, or the user revokes it. The waiting reply fails with the grant-ended `refused` error.

The contract says otherwise. The proposal's check for the program save, and "Saving Tabs" in `docs/scripting.md`
before this was found, say a wait fails as `ended` when its run ends. A script or a controller with no read grant
does get `ended`.

A program that tells the two apart reads a run end as a lost power.

The docs now describe what the code does, so they are no longer wrong. The contract is still broken.

## Cause

- A run end reaches `endDriverPowers`, which calls `revalidatePending` in `AppletKit/ControlDispatcher.swift`.
- `endedGrant` there cancels every pending reply of a driver whose read grant ended, with the grant-ended error.
  It does not know which replies the applet ends itself.
- `ownerEnded` reaches the browser's `endSaves` only after that. The wait is already gone, so `ended` is never sent.

One case does give `ended`. Withdrawing a driver package's remembered path-read approval, in the driver's own pane,
calls the browser's `grantDidEnd` first.

## Repro

Not run. The expected steps:

1. Start an exec driver that asks for a read grant, and allow it.
2. Have it call `save-tabs` on a browser pane, then `wait-save` on the handle.
3. Revoke the run while the panel is up.

Expected: the wait fails as `ended`. Actual, by the trace: it fails as `refused`, with the grant-ended text.

## Fix

Both fixes change the dispatcher's order for every applet. That is a design call.

- End the applet's own waits before the grant-ended cancel. Every applet's pending replies then see the applet's
  ending first.
- Let `endedGrant` skip a reply the applet says it ends itself. The grant-ended error then stays for replies that
  need the grant.

Not checked: the browser's `grantDidEnd` is keyed by the grant owner's description. Whether that key matches the
save entry's caller was not tested.
