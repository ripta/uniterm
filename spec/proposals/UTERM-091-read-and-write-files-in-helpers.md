# UTERM-091: Read and Write Files in Helpers

**Status:** draft
**Created:** 2026-12-28
**Updated:** 2026-12-28

## Dependencies

- UTERM-089 M2, M6, M8, and M9 — one lookup helper for each drive, files passed to viewers already open, and reads
  that take turns for each drive. This proposal builds on all three.
- UTERM-089 M10 — a real NAS and a real permission prompt. Its answers apply to the helpers here too.

## Impacts

- UTERM-087 M9, M10, and M13 — moves, copies, and file promises are planned there and not built yet. "Reads, saves,
  copies, and moves leave uniterm" says where their file calls run.
- UTERM-089 "The helper does every folder and file lookup", "The helper passes an opened file to uniterm already
  open", and "Viewers' lookups move too, and their reads get a limit for each drive" — the parts that leave reads in
  uniterm change. Each is amended when this proposal is accepted.
- UTERM-090 M1 — a table that only grew is checked against its old part. That read runs in a helper too.

## ADR Deviations

- ADR-05 P4: on SMB, a helper that uniterm has ended can stay after its pane closes, and after uniterm quits. Nothing
  but the server can end it. The number for each drive is limited, as in UTERM-089. Open question 5 settles what a
  helper that was saving may still do.

## Summary

uniterm reads and writes a user's files in helper processes, not in its own. A drive that stops answering can then tie
up a helper, and never uniterm. uniterm can always quit, and it can start again at once.

## Motivation

UTERM-089 moved lookups into helpers. The contents of files are still read and written inside uniterm. A VM check with
a frozen SMB server on macOS 26.6.2 showed what that costs:

- One stuck read is enough. After Cmd-Q the window goes away, and the process stays until the server answers. A forced
  kill does not end it.
- uniterm cannot be started again meanwhile. Opening it fails with error -600, and a click on its Dock icon does
  nothing.
- "Disconnect All" in the dialog that macOS shows ends the old process. A forced unmount as root does too. A user has
  to know that.
- With only a lookup helper stuck, uniterm quit normally. So a helper is enough to solve this.
- With a frozen NFS server, uniterm quit in less than half a second, with four reads stuck.

A stuck save has not been tried in this way. It makes the same kind of call, so it is expected to do the same.

These calls on a user's files still run in uniterm:

| Work | How it reads or writes today |
|---|---|
| Text documents, Markdown, PDF, maps, saved tab files | The whole file into memory, up to a size limit |
| Images and slides in Markdown | Opened by path in uniterm, then the whole file |
| CSV and JSON tables | In order, in pieces, parsed as they arrive, with no limit on the file's size |
| Workbooks | Pieces from anywhere in the file |
| Images | Through a passed file, or a local copy when the file is not on the startup disk |
| Map saves, saved tabs, screenshots, canvas exports | A new file beside the old one, a compare, and a swap |
| A finished download | A move into its folder |
| Driver packages, imported block lists | Opened and read by path |

## Design Decisions (Settled)

### File reading moves into helpers

Viewers no longer read a user's file inside uniterm. A helper reads it, and uniterm can leave that helper behind when
it quits.

Rejected: keeping the limit and explaining "Disconnect All" in the documentation. Keeping the limit and naming the
drive when the user quits. Under both, one dead SMB drive still keeps the user out of uniterm.

**Decided by:** user, 2026-12-28

### Reads, saves, copies, and moves leave uniterm

Saves run in a helper too. Copies and moves in the File Explorer, which UTERM-087 plans, are built that way from the
start.

**Decided by:** user, 2026-12-28

## Design Decisions (Open)

### 1. Which helper reads

- **1.1 A second helper for each drive, for contents only (recommended).** It follows UTERM-089's rules: it ends when
  it is stuck and nobody waits, and at most one ended one remains for each drive. A long read never holds a place that
  a lookup needs, and ending one helper never cuts off the other's work. It costs one more process for each drive in
  use. It keeps the decision that the lookup helper only looks things up.
- **1.2 The lookup helper reads too.** One process for each drive. Ending it for a stuck lookup would also cut off a
  read that is still going. It changes the user's decision "The helper only looks things up" in UTERM-089.
- **1.3 A helper for each file.** One stuck file never touches another. A folder of images on a dead drive could leave
  many helpers behind, which UTERM-089 rejected.

### 2. How the contents reach uniterm

- **2.1 By what the reader needs (recommended).** Files read once from start to end arrive in pieces over the helper's
  socket. Files read from anywhere, such as images, PDFs for the decoder, and workbooks, become a local copy that has
  no name on disk. uniterm makes the empty copy and the helper fills it, so the helper needs no right to create files.
- **2.2 A local copy for everything.** One way for all viewers. A 10 GB table would first be written to the startup
  disk in full.
- **2.3 Shared memory.** No copy on disk. A 1 GiB image takes 1 GiB of memory, and two processes share pages that
  either can change.

Whether the read-only sandbox profile lets a helper write to a file it was handed is not tested. M1 tests it first. If
it does not, uniterm writes the copy from pieces that arrive over the socket.

### 3. Files on the startup disk

- **3.1 The same way as every other drive (recommended, if the check below shows a hang).** One path for every viewer,
  with no exception to remember. A file that iCloud has not downloaded yet sits on the startup disk, and a read of it
  waits for the network.
- **3.2 Read in uniterm, as today.** Local files open with no extra step.

The recommendation rests on a check that has not been made: whether uniterm can quit while a read waits for such a
download. M1 makes it. If uniterm quits, 3.2 is recommended, since nothing else on the startup disk is known to hang.
M1 also measures what 3.1 adds to opening a local file.

### 4. Which helper writes

- **4.1 A separate helper for writing, for each drive (recommended).** The helpers that read keep a profile that
  denies writing. The writer does the whole save: the new file, the compare, and the swap. It takes only the target
  that uniterm names, and its profile denies the network and starting programs.
- **4.2 One helper that reads and writes.** One process fewer. Every read then runs in a process that may write.

### 5. A save that is stuck when the user quits

Today uniterm waits for a map save when the user quits, and offers "Quit and Stop Saving". A helper can go on after
uniterm has quit.

- **5.1 The helper stops (recommended).** It checks that uniterm is still there just before the swap. If uniterm is
  gone, it removes its new file and leaves the old one. "Stop Saving" then means what it says, and an old save cannot
  replace a newer one from the uniterm started since. A swap that is already in the kernel can still finish.
- **5.2 The helper finishes the save.** The user's edit is kept if the server comes back. It can also overwrite work
  saved since then.

### 6. A save whose helper goes away part way

- **6.1 uniterm says that it does not know whether the file was saved (recommended).** The edits stay unsaved on
  screen. Once the drive answers, uniterm compares the file with what it was saving and says which it is. It never
  repeats a save by itself. A program that asked for the save gets that answer too, and not a plain failure, as ADR-11
  P1 asks.
- **6.2 uniterm reports a failed save.** Simpler, and sometimes untrue: the new file may be in place.

### 7. The other calls on a user's files

- **7.1 Every call that uniterm makes itself moves (recommended).** That adds driver packages, imported block lists,
  screenshots, exports, and the last step of a download. A check in `make check` then refuses a new call on a user's
  file outside the helpers. It closes the bug on driver packages listed in References.
- **7.2 Only viewers and map saves move.** Any of the others can still keep uniterm from quitting.

Some calls cannot move under either option. AppKit makes its own in open and save panels, in drops, and in the Apple
menu. WebKit writes the body of a download. A driver's start changes folder inside uniterm. M6 records which of these
can still hold uniterm.

## Risks

- **A stopped helper damages a user's file** — likelihood: low, impact: high. Mitigation: a save never writes into the
  old file. It fills a new file and swaps it in, as today. M5 ends the helper at each step and checks that the file is
  whole, old or new.
- **Opening files gets slower** — likelihood: medium, impact: medium. The bytes cross one more process. Mitigation: M1
  measures small and large files on a local disk, NFS, and SMB before any viewer moves.
- **Local copies fill the startup disk** — likelihood: low, impact: medium. Mitigation: a copy has a size limit and no
  name, so it is gone when its reader closes it. A disk without room gives a message, not a partial file.
- **A call is missed, and uniterm still cannot quit** — likelihood: medium, impact: high. Mitigation: the check from
  question 7, and a VM run in M6 that quits with each kind of work stuck.
- **More helpers are left behind on SMB** — likelihood: high on a dead SMB server, impact: low. Mitigation: a stated
  limit for each drive and each kind of helper. None holds a lock of uniterm's.
- **A program's approval is withdrawn while its read waits** — likelihood: low, impact: medium. Mitigation: uniterm
  checks the approval again when the helper is about to open the file, and drops the read if it is gone.

## Milestones

### M1: The reading helper

**Status:** NOT STARTED

- A test shows whether a helper under the read-only profile can fill a file that uniterm handed to it
- A test shows whether uniterm can quit while a read waits for a file that iCloud has not downloaded
- The time to open a small and a large file is recorded for a local disk, NFS, and SMB, before and after
- A helper that crashes, sends a malformed message, or speaks another version fails its reads with a message, and
  uniterm goes on
- With reads stuck on one drive, reads and lookups on every other drive go on, and so do lookups on the same drive
  until the drive itself holds them

### M2: Text, Markdown, PDF, and saved tab files

**Status:** NOT STARTED

- Each opens and reloads through a helper, with the size limits and messages it has today
- Images in Markdown and slides are found and read in a helper, and never outside what the document or program may
  read
- On a frozen SMB drive, uniterm quits within a second and starts again while each of these is stuck

### M3: Tables, workbooks, and maps

**Status:** NOT STARTED

- A large CSV file shows its first rows before the whole file is read, and stays within the memory limit it has today
- A workbook opens from a local copy, and the copy is gone when the table closes
- On a frozen SMB drive, uniterm quits within a second and starts again while each of these is stuck

### M4: Images

**Status:** NOT STARTED

- Single images, folder steps, slideshows, and images loaded ahead are read in a helper
- The decoder still gets only what uniterm hands it
- On a frozen SMB drive, uniterm quits within a second and starts again while an image is stuck

### M5: Saves

**Status:** NOT STARTED

- Map saves, saved tabs, screenshots, and canvas exports run in a helper, and keep a file's attributes as they do
  today
- With the helper ended at each step of a save, the user's file is whole, and is either the old one or the new one
- A save whose outcome is not known is reported as question 6 settles it, and is never repeated by itself
- On a frozen SMB drive, uniterm quits after "Quit and Stop Saving" and starts again while a save is stuck
- UTERM-087's moves and copies can use the same helper

### M6: The remaining calls

**Status:** NOT STARTED

- The calls that question 7 settles run in helpers
- `make check` fails for a new call on a user's file outside the helpers
- A VM run quits uniterm with each kind of work stuck on frozen NFS and SMB drives, and starts it again
- The calls of AppKit, WebKit, and a driver's start that can still hold uniterm are recorded

## Decision Log

- 2026-12-28: The user chose to move file reading into helpers, from three options: moving it, keeping the limit with
  a note in the documentation, and keeping it with a message at quit. The option named saves, copies, and moves as
  part of the proposal.
- 2026-12-28 (new-proposal): The File Explorer has no copy or move yet, so there is nothing to move out of uniterm.
  The decision applies to how UTERM-087 builds them.
- 2026-12-28 (new-proposal): ADR candidate, "An interrupted write never leaves a user's file damaged, and an unknown
  outcome is reported as unknown". Undecided.

## References

- ADR-05 P4, ADR-07 P2, ADR-08 P1, ADR-10 C1 and P2, ADR-11 P1, and ADR-14 P11: what a helper may do, and what the
  design has to state.
- [Reading a driver package on a dead drive holds a shared thread](../bugs/20261227-reading-a-driver-package-on-a-dead-drive-holds-a-shared-thread.md)
- [A drive that stops answering just before a driver starts freezes uniterm](../bugs/20261226-a-drive-that-stops-answering-just-before-a-driver-starts-freezes-uniterm.md)
- [A dead network drive can freeze uniterm when the Apple menu fills](../bugs/20261225-a-dead-network-drive-can-freeze-uniterm-when-the-apple-menu-fills.md)
