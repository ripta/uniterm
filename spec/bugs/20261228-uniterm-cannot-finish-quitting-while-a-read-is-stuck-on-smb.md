# uniterm cannot finish quitting while a read is stuck on an SMB share

**Status:** open
**Observed:** 2026-12-28
**Validation:** reproduced in the test VM, with an impacket SMB server on loopback.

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
