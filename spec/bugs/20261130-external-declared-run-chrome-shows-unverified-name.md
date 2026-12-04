# Pane chrome names a declared file started outside uniterm by its self-declared name, with no verified ID

**Status:** fixed 2026-11-30
**Fixed:** 2026-11-30
**Estimate:** small; no open design decisions

## Observed

A declared Janet file started from Terminal.app or launchd runs as an external program. Its pane chrome, the control
badge, and every other place that uses the controller's chrome name read "<name>, external (PID n)". The name is the
`:name` the file declares for itself. The verified controller ID does not appear.

The same file started from a uniterm tab reads "<name>, declared file <id> (PID n)", with its verified ID.

UTERM-022 "Requester chrome" says a declared file shows its verified ID, "since the descriptor's display name proves
nothing". So a script that declares `:name "Wi-Fi"` reads as "Wi-Fi, external (PID 412)" in chrome uniterm draws.

## Cause

`ScriptHost.controllerName(_:)` takes the external branch first
(`Packages/UnitermKit/Sources/ScriptHost/ScriptHost.swift:984-987`). It returns `"\(label), external (PID n)"`, where
`label` is `controllerRuns[id]?.name`. For a declared file, that is the declared name, or the file's name when the file
declares none (`ScriptFiles.swift:24-25`). The branch that adds the kind and the verified ID (`:990-995`) is never
reached for an external run.

A declared file started outside uniterm is admitted with no window and no source root
(`ScriptControllers.swift:415-420`), so `isExternalProgram` holds for it (`ScriptSources.swift:103-114`).

## Repro

From Terminal.app, run `uniterm run` on a declared Janet file that declares `:name "Wi-Fi"` and pane control. Approve
it, and have it open a pane.

- Expected: the pane's badge names the file by its verified ID, as a declared file started from a uniterm tab is
  named.
- Actual, by trace: the badge reads "Wi-Fi, external (PID n)".

## Fix

Decided by the user on 2026-11-30: show the kind and the verified ID, and keep "external". A declared file started
outside uniterm reads "<name>, external declared file <id> (PID n)". An external program with no verified identity
keeps "<name>, external (PID n)".

The design call was which rule wins for an external run that has a verified identity:

- Show the kind and the verified ID, and keep "external": "<name>, external declared file <id> (PID n)". This follows
  UTERM-022's rule. UTERM-069 M1's as-built line "The badge names an external program as "<name>, external (PID n)""
  then holds only for external programs with no verified identity.
- Keep UTERM-069's format for every external run. Only the user can close the bug as by design on that reading.

UTERM-076's menu bar header, and its icon's tooltip and accessibility label, use the same chrome name. A file that
declares `:name "Wi-Fi"` and shows the `wifi` symbol would get the tooltip "Wi-Fi, external (PID 412)". UTERM-076's M1
tooltip check and M2 header check wait on this fix.

## Fix note

Fixed on 2026-11-30 in "Name an external declared file by its kind and ID".

- The regression test is `DeclaredFileRunTests.testADeclaredFileStartedOutsideUnitermIsNamedByItsKindAndID`. It
  removes the test's session root, so the run has no tab to bind to, as one started from Terminal.app has. It failed
  before the fix with "Wi-Fi, external (PID n)" and passes after it.
- A direct client keeps "<name>, external (PID n)". `ExternalApprovalTests` and `ExternalSourceTests` still pin that.
- The name was checked through the host only, not in the running app's badge.
