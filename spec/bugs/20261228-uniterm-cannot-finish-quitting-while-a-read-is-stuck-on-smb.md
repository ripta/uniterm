# uniterm cannot finish quitting while a read is stuck on an SMB share

**Status:** open
**Observed:** 2026-12-28
**Estimate:** large; no open design decision for the complete fix, which
[UTERM-091](../proposals/UTERM-091-read-and-write-files-in-helpers.md) settles and has not built yet

## Observed

With a viewer's read stuck on an SMB share whose server stopped answering, Cmd-Q closes the windows within 2 seconds.
The menu bar passes to Finder. The process does not end. `ps` shows it as exiting (`?E`), with one lookup helper in
the same state, and the Dock keeps its tile with the running dot. It stays until the server answers or the share is
disconnected. `kill -9` has no effect.

While the old process is there, uniterm cannot be started again. A click on the Dock tile does nothing, and `open`
fails with error -600.

One stuck read is enough. A stuck lookup helper with no stuck read does not hold uniterm: it quit, and only the helper
stayed until the server answered. On NFS, uniterm quit in under half a second with four reads stuck.

Nothing saved was lost. The layout was written during the quit, with every tab, and its locks were free.

## Ways Out

- macOS shows "Server connections interrupted". Its Disconnect All ended the old process while the server stayed
  silent. uniterm then started and restored its windows, and the tab of an unreachable file said it could not be
  checked.
- `sudo umount -f` on the share ended it too. So did `diskutil unmount force` in one run. In another run a plain
  `diskutil unmount` had already hung, and the forced one after it did not end the process.

## Repro

In a VM, mount an SMB share. Open a file from it while the server holds back its READ calls, or drops every packet.
Sample uniterm and see a `uniterm.drive-read` thread in `pread`. Press Cmd-Q. Watch the process with `ps`.

## Cause

macOS does not end a process while one of its threads is inside this SMB read. The reads run in uniterm.

## Fix

It needs a design call:

1. Read viewers' files in a helper process that uniterm can leave behind. uniterm then has no call of its own on the
   share. A stuck lookup helper did not hold uniterm, so a read helper is expected not to either. That is not tried.
   Every viewer's read changes. The user chose this on 2026-12-28, and
   [UTERM-091 "Read and Write Files in Helpers"](../proposals/UTERM-091-read-and-write-files-in-helpers.md) proposes it.
2. Keep the reads, and say at quit that uniterm will not end until the share answers or is disconnected. The user can
   then disconnect first. The restart stays blocked for a user who quits anyway.
3. Keep the behavior and write it down for users, with Disconnect All as the way out.

Closing the stuck descriptors at quit is no option as far as tried: the last `close` of a file blocks on a frozen SMB
share too.

## Triage 2026-12-29

The bug is still there. The reads still run inside uniterm: `DriveReads` in
`Packages/UnitermKit/Sources/SourceAccess/DriveReads.swift` runs each one on an in-process queue,
`uniterm.drive-read`. The 28 `DriveReadsTests` passed in the VM, one of which asserts that queue.

The quit, the failed restart, and the ways out were not run again. They rest on the VM run of 2026-12-28, with an
impacket SMB server on loopback. No code trace can show what macOS does with the process.

### Is it a bug?

Yes. P2 of `spec/adr/ADR-07-failure-isolation.md` says work that can stop answering runs where its failure can be
contained, in a separate process where nothing inside the app can bound it. A user who reads from an SMB share whose
server stops answering, and then quits, cannot start uniterm again until the server answers or the share is
disconnected. Every terminal is out of reach for that time.

The case that it is accepted: the server must stop during a read, macOS offers Disconnect All, nothing saved was lost,
and the system holds the process, not uniterm. UTERM-089 also records the reads in uniterm as an ADR-07 deviation. That
does not make it intended. The entry names UTERM-091 as what moves the reads out, and the carve-out C1 is for work that
cannot be moved.

### What UTERM-091 covers

UTERM-091 covers this bug. Its Motivation describes it. M2, M3, and M4 each require that uniterm quits and starts again
on a frozen SMB drive while their kind of read is stuck, and M6 repeats that for each kind of work. The bug is fixed
for every viewer only once M2 to M4 are built.

One case its checks do not name: uniterm holding an open file of the share with no read stuck, such as a file that waits
for its turn to read. The last `close` of a file blocks on a frozen SMB share, and a process that ends closes its
files. Whether that holds the quit was not tried. The proposal does not say that uniterm ends up holding no open file of
a user's drive.
