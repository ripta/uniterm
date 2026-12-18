# A driver's wait-save fails as refused when its run ends

**Status:** fixed 2026-12-13
**Fixed:** 2026-12-13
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

The key question is settled by the triage below. See "Triage 2026-12-12".

## Triage 2026-12-12

Confirmed by trace. No test drives it, and the triage ran none.

The trace agrees with "Cause" above. Two points add to it:

- A revoke sets `attachment.revoked`, so `readGrantToken` is nil. A run end calls `resetPowers`, which leaves
  `.granted` and bumps `readGeneration`. Either way `entry.grant()` differs from `grantAtStart`.
  `MainWindowController+Exec.swift:592` runs `revalidatePending` before `releaseDriverOwner` reaches `ownerEnded`.
- `PendingReply.cancel` settles the reply and calls `onCancel`. The save's `onCancel` clears `entry.waiting`. So the
  later `endSaves` finds no waiter to fail as `ended`. The panel is still dismissed.

The earlier "not checked" key is fine for a driver's command to another pane. That command carries
`AppletCaller(grant: owner.description)` (`MainWindowController+Exec.swift:765`), and `ownerEnded` builds the same
value (`MainWindowController+Control.swift:389`).

The contract is the `ended` reply. Three places state it:

- `BrowserApplet+ProgramSave.swift:12-15` says a waiting `wait-save` fails as ended when the run ends or is revoked.
- UTERM-049 says a revocation or run end fails a pending `wait-save` as ended (the Design Decisions bullet and the
  M3 check), and its Decision Log entry of 2026-12-12 adds the `ended` code for it.
- `BrowserProgramSaveTests` checks `ended` for `grantDidEnd`, but it calls the applet directly. It never goes
  through the dispatcher.

`docs/scripting.md` "Saving Tabs" now describes the `refused` answer. That text follows the code. It does not set a
new contract. The general rule at "A reply still pending when the grant ends fails with a `refused` error" stays right
for replies that need the grant.

No external version moves. `ended` landed in place at version 0, and nothing here touches
`spec/declared-stable-versions.md`. A driver reads the error code, so the change is visible to it. That fits a
breaking change in place at 0.

Design decisions, both non-trivial:

1. Where the exemption lives.
   - End the applet's own waits before the grant-ended cancel. This reorders the dispatcher for every applet. No other
     applet's `grantDidEnd` settles a reply today, so the order change would mostly be inert. The next applet that
     does would silently get the same order.
   - Let a reply opt out of `endedGrant`. `endedGrant` says a reply that carries nothing a grant gave it stands, and
     `wait-save` needs only `pane-control`. The opt-out could be a flag on the command's schema entry, next to
     `mayWait`, or a property on `PendingReply`. It leaves every other applet's replies as they are.
   - Neither is clearly better on correctness. They differ in public AppletKit shape and in what a future applet
     inherits.
2. What a read grant that ends alone does to a waiting `wait-save`. This is the withdrawal of a driver package's
   remembered `path-read` approval, with the driver keeping its control. `docs/scripting.md` now says the wait fails
   as `refused` in other panes. An exemption changes that: the wait keeps waiting, as the panel does. Keeping
   `refused` there needs an exemption that applies only at a run end and a revoke. That is a second mechanism.

One more thing the fix needs checked first. A driver's command to its own pane carries
`ExecDriverChannel.caller(paneIdentity:)` (`ExecDriverChannel.swift:726-728`), which is `"driver <paneIdentity>"`.
`ownerEnded` passes `"driver <owner id>"`. For a save in the driver's own pane, `endSaves(of:)` may not match on a run
end. Only `endListings` at `MainWindowController+ExecPackage.swift:635` builds the pane-identity form. Whether a
browser pane can host an exec driver that saves its own tabs was not traced. The fix's test should cover both panes.

## Fix (2026-12-13)

A triage run re-traced the bug against the current code, and the user chose the reply opt-out. Building the fix found a
second cause, for a revoke. The user chose to fix both.

The run end. `AppletMessageSchema` gains `replyNeedsNoReadGrant`, beside `mayWait`. The dispatcher's grant-ended check
skips a pending reply whose command declares it. The browser's `wait-save` declares it, since it answers with a path
the user picked, which is nothing the read grant gave. A run end now leaves the wait to the browser, which fails it as
`ended`. A read grant that ends alone leaves the save and its wait standing.

The revoke. The cause in "Cause" above was only half right. `end(_:revokedFrom:)` marks the attachment revoked before
`endDriverPowers` revalidates. The member command's authority then refuses the wait with "You revoked this driver's
control of other panes", before the grant-ended check runs. A driver with no read grant got the same. The revoke path
now tells every pane's applet `grantDidEnd` before it marks any attachment revoked. That is the order `ownerEnded`
already uses for controllers. A second `grantDidEnd` from the later `ownerEnded` finds nothing left in each applet.

The reorder also changes what a revoked driver hears in two other places. Each now matches what a revoked controller
already hears. Neither has a test:

- A map viewer's waiting pin listing fails as `not-found`, "the caller's grant ended, so the listing ended", where it
  failed as `refused`. Confirmed in `MapViewerPane.grantDidEnd` and `MapPinListings.drop`.
- A browser raw-event wait likely fails as `not-found`, "bridge-ended: the raw session ended (run-ended)". Traced only.

The "driver's own pane" case in the triage notes cannot happen. A browser pane cannot host an exec driver, since
`BrowserCommands.swift` declares no exec combination.

`docs/scripting.md` now states the `ended` contract for drivers again. It drops the `refused` bullets and the own-pane
claim. It adds an exception for `wait-save` to the general read-grant rule.

Tests:

- `ControlDispatcherTests.testAReplyWhoseCommandNeedsNoReadGrantOutlivesTheGrant` failed before the opt-out, with the
  grant-ended refusal.
- `ExecDriverReadTests.testADriversWaitSaveIsEndedByTheBrowserWhenItsRunEndsOrIsRevoked` uses a real driver with a read
  grant and a real browser member. The run-end leg failed before the opt-out with "the dispatcher failed the wait before
  the browser ended it". The revoke leg failed before the reorder with `got error refused`.
- Both pass now. So do 14 WindowKit, AppletKit, and browser classes, 251 tests, and `make check`.
