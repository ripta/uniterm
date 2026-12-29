# Reading a driver's package on a dead drive holds one of Swift's shared threads

**Status:** open
**Observed:** 2026-12-27
**Estimate:** large for the planned fix in UTERM-091; small to medium for a fix ahead of it. Open design decision:
whether to fix this now, or leave it to UTERM-091

## Observed

A driver's declaration names a package folder on a network drive that stopped answering. Pressing Run leaves the pane
verifying until the drive answers, and uniterm's thread for the read is one of Swift's shared ones. Enough such reads
would stall unrelated work across the app. The limits on viewers' reads do not cover it, since no viewer reads it.

## Cause

`verifyDriverPackage(for:in:proceed:)` in
`Packages/UnitermKit/Sources/WindowKit/MainWindowController+ExecPackage.swift` runs the check in `Task.detached`. There,
`DriverPackageVerifier.verify` resolves the path and `PackageSource.read` reads every file of the folder, through the
opens and reads in `ControllerPackage/PackageFiles.swift`. None goes through a lookup helper, and nothing limits how
many run.

Controller packages and declared script files are read by the `uniterm` command in its own process, with the same
functions and with `ControllerPackage/DeclaredFile.swift`. A dead drive holds that command, and no thread of the app.

The check of an interpreter entry has the same hole. `interpreterProblem()` in the same file calls `stat` and
`access` on the path the user chose, from another `Task.detached` in `MainWindowController+Exec.swift`.

## Is it a bug?

Yes, a narrow one. P2 of `spec/adr/ADR-07-failure-isolation.md` says work that can stop answering runs where its failure
can be contained. P1 says one part's failure never ends another part. A driver's stuck read can stop other parts'
background work. No C1 carve-out is stated for it. The choice to leave this read out of the viewers' turns is recorded
in UTERM-089 as a run's best guess, which the user has not ruled on. The same proposal calls the read a bug.
UTERM-091 lists it among the calls that move into a helper.

The case that it is harmless is strong for one read. One stuck read holds one thread, and the app goes on. Only the
user's Run or Restart starts a read, and a pane that is verifying takes no second one. It takes as many presses as the
machine has cores, on different panes or after a new declaration, to use up the threads. That case fails only there:
closing a pane does not end its read, so the stuck threads add up until the drive answers.

The stall is also narrower than first filed. In the run below, work at the default priority stopped. Work started at
user-initiated or utility priority still ran. By the code, default priority work includes a script caller's sandbox
check, a clipboard read for a script, and the trust store reads. Those callers were not run.

One stuck read on SMB also keeps uniterm from quitting. That is
[its own bug](20261228-uniterm-cannot-finish-quitting-while-a-read-is-stuck-on-smb.md).

## Repro

The pool stall was run on 2026-12-29 in the test VM, with a temporary package test that was removed afterwards. It
called `DriverPackageVerifier.verify` from `Task.detached`, as the window does, with a path reader that blocked in place
of a dead drive. It then started one more detached task and waited 3 seconds for it. The VM has 6 cores.

| Stuck reads | Default priority | User-initiated | Utility |
|-------------|------------------|----------------|---------|
| 1           | ran              | ran            | ran     |
| 5           | ran              | ran            | ran     |
| 6           | did not run      | ran            | ran     |

A real dead drive, and Run in the app's window, were not tried. The rest of this file was traced through the code.

## Fix

The planned fix is in [UTERM-091](../proposals/UTERM-091-read-and-write-files-in-helpers.md), accepted on 2026-12-28.
Its table of calls that move puts a driver package, and the check of its interpreter, in the reading helper. It says
this closes this bug. M6 builds it, after the helper of M1. It is not in the queue.

A fix ahead of that would read the package on a thread of its drive's own, with a limit for each drive. UTERM-091 would
then replace it. It does not let uniterm quit on a dead SMB drive. `DriveReads.run(onDriveOf:as:)` already takes a body
that opens its own files, so the viewers' turns can be used. The package folder's drive has to be learned from a lookup
helper first. A read that waits for a place also needs words in the pane.
