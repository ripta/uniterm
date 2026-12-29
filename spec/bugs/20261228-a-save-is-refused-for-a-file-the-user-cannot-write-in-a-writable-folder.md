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

## Checked 2026-12-29: may be by design

**Is it a bug?** Probably not. The refusal reproduces, but a test asserts it for a locked file, and no doc or recorded
decision promises a save over a file the user cannot write.

Contract:

- `Packages/UnitermKit/Tests/AtomicFileTests/FileReplacementTests.swift:345`,
  `testAnUnreadableFileIsReplacedOnlyWhileItStaysAsSeen`. It fails with "replaced a locked file" when a mode 000 file is
  replaced, and expects the system's error to reach the caller. It does not cover mode 444 or another user's 644 file.
- `spec/proposals/UTERM-016-map-pin-editing.md:168`: "a failed write leaves the old file whole and says why".
  This holds.

Ran in the test VM, on the local disk, with temporary package tests that were removed afterwards:

- Refused with errno 13, file unchanged and no temporary file left: own file at mode 444 or 400, root's file at 644,
  own file with an ACL that denies write, and a file locked with `chflags uchg`.
- A plain `rename` over the same target worked for all of these but the locked one.
- Root's file at mode 666 saved. It then belonged to the saving user, so a replace already changes the owner today. The
  mode and an extended attribute survived.
- A map at mode 444: Save returns false, the tab stays edited, and an error says "“places.geojson” could not be
  saved: You don’t have permission to save the file “places.geojson” in the folder “...”."
- The test above passed.

Not run: the SMB server, and the screenshot, canvas export, and tab file saves. Those three were
traced to the same write.

For intended: the permission says this user may not write the file, and uniterm does not get around it. Nothing is lost,
and Save As writes the edits elsewhere. Against: the folder allows a rename, and some tools replace such a file that
way. The message is macOS's own. It names the folder and does not mention Save As. Neither point breaks a contract.

The refusal comes from inside `replaceItemAt`. uniterm has no check of its own for it. The commit "Key a file's save
lock by the name it was given" does not change this path.
