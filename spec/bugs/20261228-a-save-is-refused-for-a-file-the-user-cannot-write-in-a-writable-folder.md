# A save is refused for a file the user cannot write, in a folder that allows a replace

**Status:** open
**Observed:** 2026-12-28
**Validation:** reproduced in the test VM against macOS's own SMB server, and on a local disk with a probe.

## Observed

A map on a share belongs to another user, with mode 644, in a folder the mounted user may write. Save fails with "You
don't have permission to save the file". The edits stay on screen, marked as edited, and the file is unchanged.

A plain `rename` of a new file over the same target is allowed there. So the server permits the replace, and uniterm
does not make it. With mode 666, or with the file owned by the mounted user, the save works and writes every byte.

## Cause

`FileReplacement.writeSynchronously` in `Packages/UnitermKit/Sources/AtomicFile/FileReplacement.swift` swaps the new
file in with `FileManager.replaceItemAt`. That call fails with errno 13 when the target is not writable for the user.
`fs_usage` shows an `access_extended` on the target and no rename after it. A local file with mode 444, owned by the
user, is refused the same way.

The call is older than the drive turns for viewers' reads, and they did not change it. Every save that goes through
`FileReplacement` shares it: maps, screenshots, canvas exports, and saved tab files.

## Repro

In a VM, turn on macOS's SMB server and share a folder. Add a second user, mount the share as that user, and put a map
file there that another user owns, with mode 644. Open it, add a pin, and save.

## Fix

It needs a design call, since a file without write permission can be a file its owner wants kept:

1. Keep the refusal, and say in the message that the file is read-only for this user, with Save As as the way on.
2. Ask before replacing such a file, and replace it with a rename when the folder allows it. The new file then belongs
   to the saving user, and the old owner, ACL, and extended attributes are lost unless they are copied by hand.
3. Replace it without asking when the folder allows a rename. A file made read-only on purpose is then overwritten.
