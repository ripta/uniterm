# Reveal Latest Download can hang uniterm when the download's drive stops answering

**Status:** open
**Estimate:** small to medium; open design decision: what the user sees while the drive has not answered, or when the
file could not be checked

## Observed

The user runs Reveal Latest Download, from the Browser menu or the palette. The finished file's path leads to a drive
that has stopped answering. uniterm stops responding until the call returns.

## Cause

`revealLatestDownload` in `Packages/UnitermKit/Sources/BrowserApplet/BrowserApplet.swift` (line 1889) calls
`FileManager.default.fileExists` on the main thread. The call follows links. The path is the downloads folder plus the
file's name, so a `~/Downloads` that is a link leads the call to the link's drive.

## Who hits it

The file's drive must first take the finished download, or `~/Downloads` must be linked elsewhere after it. It must
then stop answering. This is rare.

A Mac's SMB share is an unlikely way in. It has no exclusive rename (UTERM-087 M1), so a download to it fails before
there is anything to reveal. See
[A download to an ExFAT drive cannot finish](20261224-a-download-to-an-exfat-drive-cannot-finish.md).
No download to any network share has been run. NFS shares and other SMB servers have not been probed.

## Is it a bug?

Yes. P1 of `spec/adr/ADR-08-ui-responsiveness.md` (line 14) says the main thread never waits on work whose duration
uniterm does not bound. C1 (line 20) allows a wait only with a named bound, and nothing bounds this one.

The case against: the check is there to say that a file was moved or deleted, it usually answers at once, and the way
in is narrow. That makes it rare, not intended. No contract allows the wait.

## Repro

Traced through the code, on 2026-12-29. A stuck drive was not run. The two package tests of the command passed in the
test VM. They cover a present file and a removed one, on the local disk.

Not checked: whether `NSWorkspace.activateFileViewerSelecting`, which runs next on the main thread, reads the file
itself. If it does, a drive that stops between the check and the reveal can still hold uniterm.

## Fix

Ask for the file through the lookup helper, as UTERM-089 "The helper does every folder and file lookup" does. It is
built, so the fix does not wait for UTERM-091. A check on another thread of uniterm would free the main thread, but it
would leave a call that may be stuck inside the process.

UTERM-091 does not name this check. Its list in "Every file call of uniterm's own moves" has a download's folder,
leftover files, and rename, and it leaves lookups to the lookup helper.

The open decision is what the user sees. An open that waits shows a notice with Cancel, after a short wait
(UTERM-089 "A file open that waits shows a notice with Cancel"). A reveal could do the same, with its own words and a
message for a file that could not be checked. It could instead stay silent until the drive answers, and Finder would
then come forward long after the command.

A fix touches `BrowserApplet.swift`, `BrowserServices.swift`, `Package.swift`, the wiring in `App/AppDelegate.swift`,
and `BrowserDownloadTests.swift`.
