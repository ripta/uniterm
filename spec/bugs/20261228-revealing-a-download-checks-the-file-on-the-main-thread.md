# Show Latest Download can hang uniterm when the download's drive stops answering

**Status:** open
**Validation:** not confirmed by a run. Traced through the code.

## Observed

The user runs Show Latest Download in a browser pane. The downloads folder leads to a drive that stopped answering, such
as a `~/Downloads` that is a link to a network share. uniterm stops responding until the drive answers.

## Cause

`revealLatestDownload` in `Packages/UnitermKit/Sources/BrowserApplet/BrowserApplet.swift` calls
`FileManager.default.fileExists` on the main thread, to say that a file was moved or deleted. The file is on whatever
drive the downloads folder leads to, which `BrowserServices.downloadsDirectory` takes from the system.
`scripts/check-resolved-directory.sh` does not allow this call on purpose. That script checks only the directories of a
terminal launch and who builds the directory resolver.

## Repro

Not run. It needs a downloads folder on a drive that can be stopped from answering after a download has finished.

## Fix

UTERM-091, which is accepted, moves uniterm's own file calls out of the process, a download's among them. The check
belongs with that work. No design call is open here beyond the proposal's own.
