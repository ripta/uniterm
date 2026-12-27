# Reading a driver's package on a dead drive holds one of Swift's shared threads

**Status:** open
**Observed:** 2026-12-27
**Validation:** traced through the code, not run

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

## Repro

Not run. It needs a package folder on a share of a server that stops answering, and a driver pane that declares it.

## Fix

Read the package off Swift's shared threads, with a limit for each drive. The choice is between the turns that viewers'
reads take and a queue of the verifier's own, so it needs a design call. A read of a package opens many files of one
folder, which the viewers' turns do not take as they are.
