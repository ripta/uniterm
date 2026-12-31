# Reading a driver's package on a dead drive holds one of Swift's shared threads

**Status:** open
**Observed:** 2026-12-27
**Estimate:** large for the planned fix in UTERM-091; small to medium for a fix ahead of it. Open design decisions:
whether to fix this now, or leave it to UTERM-091; and, for a fix now, what the pane says while the read waits. A
second reading on 2026-12-30 added two for a fix now: what Run does when the package folder's lookup gets no answer,
and where the interpreter check goes. See "Critique 2026-12-30"
**Purpose:** Run reads a driver's package once, off the main thread, verifies a copy of it, and starts that copy, per
`docs/scripting.md:507-521`
**Reach:** a user whose pane declares a driver package, or a script package's interpreter, on a network drive that
stopped answering, and who presses Run or Restart on the pane's strip. A layout names the package
(`docs/scripting.md:514`), and the user types the interpreter's path (`docs/scripting.md:582`). Traced through the code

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

## Triage of 2026-12-30

The code still does what "Cause" says, by a trace. `verifyDriverPackage` calls `verifyPackage` from `Task.detached`
(`MainWindowController+ExecPackage.swift:384-386`), which reaches `PackageSource.read`
(`DriverPackageVerifier.swift:79`). The interpreter check is another detached task
(`MainWindowController+Exec.swift:440`). The VM run above was not repeated. No test asserts which thread either runs
on. `testThePackageLaunchPathHasOnlyItsLocalCallers` in `ExecLaunchIsolationTests.swift:94` checks only who calls the
launch path.

What is recorded about the fix:

- UTERM-091, "Every file call of uniterm's own moves" (lines 163-197, decided by the user on 2026-12-28), moves a
  driver package and its interpreter check into the reading helper, and says this closes this bug. It settles where the
  reads end up. It says nothing about a fix before M6, and neither M1 nor M6 is in the queue. The same entry keeps
  startup-disk files in uniterm, per "Files on the startup disk are read in uniterm".
- UTERM-089 line 1817 (run best guess, 2026-12-27) keeps package reads out of M9. Line 1226 is an As built note that
  says the same.

No ADR or Decision Log entry settles either open decision:

- Fix now or leave it to UTERM-091. The recommendation is to fix now. It ends the stall before two unscheduled
  milestones, and the cost is code that UTERM-091 M6 later replaces.
- What the pane says while a read waits for its drive's turn. The recommendation is to name the drive, as a waiting
  viewer does.

A fix now covers both the package read and the interpreter check.

## Critique 2026-12-30

A second reading upheld the report, by reading the code. Neither a dead drive nor Run in the app was tried.

No contract covers the stall. ADR-07 P2 applies, and no carve-out is stated. UTERM-089, lines 1226 and 1817, leaves the
read out of M9 and files it as this bug.

The reach is narrow. Run on a dead drive holds one thread. `isBusy` blocks a second Run on the same attachment. Closing
the pane, or declaring again, lets the user repeat it, and the old read stays. A stall of the pool takes about as many
stuck reads as the Mac has cores.

Two design calls for a fix now, which the lists above leave out:

- What Run does when the package folder's lookup gets no answer. A fix needs a helper lookup first, so on a dead drive
  that lookup comes before any turn. The folder resolver asks as `.noPane`, at line 28 of `LookupFolderResolver.swift`.
  That request is refused as "drive not answering" while a delayed ended helper remains, at lines 677-679 and 1566-1572
  of `LookupPool.swift`. So Run can end with Restart, where today the strip stays at "is being verified". The other
  choice keeps waiting, as a pane does. `docs/scripting.md` ends a launch folder with the reason.
- Where the interpreter check goes. It is a `stat` and an `access` on another path, which may sit on another drive. It
  can be a helper lookup or a read turn. Line 174 of UTERM-091 settles its last place only.

The "names the drive" entry in UTERM-089, lines 1823-1824, covers viewers and is a run best guess.

A fix now is a medium change at most.

One trap for the fix, with one answer. Closing the pane cancels the held task, at line 772 of
`MainWindowController+Exec.swift`. `DriveReads` then drops the late result, at lines 515-527 of `DriveReads.swift`.
`ControllerSnapshot` is a struct with no cleanup, so its run folder would stay until the next launch. Today's code
releases it, at lines 413-418 of `MainWindowController+ExecPackage.swift`. The fix needs a test for that.
