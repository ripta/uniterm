# UTERM-091: Read and Write Files in Helpers

**Status:** accepted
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
  uniterm change. Each is amended as a milestone here changes it.
- UTERM-090 M1 — a table that only grew is checked against its old part. That read runs in a helper too.

## ADR Deviations

- ADR-05 P4: on SMB, a helper that uniterm has ended can stay after its pane closes, and after uniterm quits. Nothing
  but the server can end it. The number for each drive is limited, as in UTERM-089. "A save that is stuck at quit is
  dropped" says what a helper that was saving may still do.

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

### A second helper for each drive reads contents

It reads file contents and nothing else, and follows UTERM-089's rules: it ends when it is stuck and nobody waits, and
at most one ended one remains for each drive. A long read never holds a place that a lookup needs, and ending one
helper never cuts off the other's work. It costs one more process for each drive in use. The lookup helper still only
looks things up.

Rejected: letting the lookup helper read, since ending it for a stuck lookup would cut off a read that is still going.
A helper for each file, since a folder of images on a dead drive could leave many behind.

**Decided by:** user, 2026-12-28

### Temporary copies never fill the disk, and always go away

Where uniterm uses a temporary local copy of a file, the copy cannot fill the user's disk, and uniterm cleans up after
itself. At least 10 GB of the disk stays free, since macOS slows to a crawl on a disk that is nearly full.

**Decided by:** user, 2026-12-28

### How a copy stays small and goes away

- The free space is checked again while a copy grows, since other copies and other apps use the disk too. A copy that
  would pass the limit stops and gives back its space.
- A file whose copy would pass the limit still opens. The helper sends it to memory instead, up to the size limit that
  the viewer has.
- A copy loses its name before its first byte is written. macOS gives its space back when the last program that reads
  it closes it, or ends for any reason, a crash included. No cache is kept between two openings of a file.
- The folder that the copies start in is emptied at launch, in case uniterm ended between making a file and taking its
  name away. Such a file holds no bytes.

**Decided by:** new-proposal, 2026-12-28

### A separate helper writes

Each drive that is saved to has a helper for writing. The helpers that read keep a profile that denies writing. The
writer does the whole save: the new file, the compare, and the swap. It takes only the target that uniterm names, and
its profile denies the network and starting programs.

Rejected: one helper that reads and writes, since every read would then run in a process that may write.

**Decided by:** user, 2026-12-28

### A save that is stuck at quit is dropped

The helper checks that uniterm is still there just before the swap. If uniterm is gone, it removes its new file and
leaves the old one. "Stop Saving" then means what it says, and an old save cannot replace a newer one from the uniterm
started since. A swap that is already in the kernel can still finish.

Rejected: finishing the save later, which could overwrite work saved since then.

**Decided by:** user, 2026-12-28

### A save is never left partly written or damaged

The user's file is always whole. It is the old version or the new one.

**Decided by:** user, 2026-12-28

### How a save stays whole

- The new version goes into a new file beside the old one. The old file is never written to.
- The writer flushes the new file to the drive, and checks its size and every result, the close included, before the
  swap. A save today does not flush.
- Any failure before the swap leaves the old file, removes the new one, and is reported.
- The swap is one rename where the drive supports it.

**Decided by:** new-proposal, 2026-12-28

### A save with an unknown outcome says so, on the pane

When a helper goes away part way through a save, uniterm says that it does not know whether the file was saved. The
edits stay unsaved on screen. Once the drive answers, uniterm compares the file with what it was saving and says which
it is. It never repeats a save by itself. A program that asked for the save gets that answer too, and not a plain
failure, as ADR-11 P1 asks.

The message shows as a ribbon on the pane, not only in the status bar. The same holds for other messages of this kind,
such as a save that failed.

Rejected: reporting a failed save, which is sometimes untrue, since the new file may be in place.

**Decided by:** user, 2026-12-28

### Every file call of uniterm's own moves

A call moves when all three hold: uniterm's own code makes it, it touches a file or folder that the user or a program
chose, and the volume is not the startup disk.

| Moves | Helper |
|---|---|
| Opening a file in the text, table, map, and image viewers, and reloading it | Reads |
| Images inside Markdown files and slides | Reads |
| A saved tab file, and an imported block list | Reads |
| A controller's input files | Reads |
| A driver package, and the check of its interpreter | Reads |
| Map Save and Save As, with the read that compares the file first | Writes |
| Saved tab files, screenshots, and canvas exports | Writes |
| A download's folder, its leftover files, and the rename when it finishes | Writes |
| Installing the `uniterm` command | Writes |
| The File Explorer's moves, copies, renames, and Move to Trash, once UTERM-087 builds them | Writes |

A check in `make check` then refuses a new call of this kind outside the helpers. This closes the bug on driver
packages listed in References.

These stay where they are:

- uniterm's own files, such as its settings, saved layout, approvals, and browser data. They are on the startup disk
  unless the home folder is not.
- Calls that AppKit makes in open and save panels, in drops, and in the Apple menu.
- The body of a download, which WebKit writes.
- A driver's start, which changes folder inside uniterm. It has a bug file of its own.
- What shells, drivers, and other programs do in their own processes.

M6 records which of these can still hold uniterm.

Rejected: moving only the viewers and map saves, since any of the others can still keep uniterm from quitting.

**Decided by:** user, 2026-12-28

### Contents arrive in the way each reader needs

- Files read once from start to end arrive in pieces over the helper's socket. That covers text, Markdown, maps, tab
  files, and CSV and JSON tables.
- Images, and PDFs for the decoder, are read from anywhere, so they become a temporary local copy. uniterm makes the
  empty copy and the helper fills it, so the helper needs no right to create files.
- A workbook is read in parts. The helper reads only the parts that uniterm asks for. A copy would bring the whole
  workbook over the network before its first row shows.

A small test program on an Apple M6 read a 1 GiB file that was already in memory. Reading it directly took 0.05 s. In
pieces from another process it took 0.07 s, and through a local copy 0.17 s. These are not uniterm's own times.

Whether the read-only sandbox profile lets a helper write to a file it was handed is not tested. M1 tests it first. If
it does not, uniterm writes the copy from pieces that arrive over the socket.

Rejected: a local copy for everything, since a 10 GB table would first be written to the startup disk in full. Shared
memory for everything, since a 1 GiB image would take 1 GiB of memory.

**Decided by:** user, 2026-12-28

### Files on the startup disk are read in uniterm

They are read and written as today, with no helper and no copy. Every other volume goes through the helpers.

A file that iCloud has not downloaded yet sits on the startup disk, and a read of it waits for the network. A test on
macOS 27 showed that such a wait does not hold a program. A small program read a 200 MB file that had only its iCloud
copy. The first read took 1.2 to 1.5 seconds. Killed after 0.2 and after 0.4 seconds, the program was gone within 0.01
seconds, with the file still not downloaded. A plain exit during the read also ended it, in 0.16 seconds. The test did
not use uniterm, or a network that had stopped answering. The source that Apple publishes for the macOS kernel says that
this wait can be interrupted (`nspace_resolver_req_wait` in `bsd/vfs/vfs_syscalls.c`).

Rejected: the helpers for the startup disk too, which adds a step to every local file for a hang that is not known to
happen there.

**Decided by:** user, 2026-12-28

## Design Decisions (Open)

None.

## Risks

- **A stopped helper damages a user's file** — likelihood: low, impact: high. Mitigation: a save never writes into the
  old file. It fills a new file and swaps it in, as today. M5 ends the helper at each step and checks that the file is
  whole, old or new.
- **Opening files gets slower** — likelihood: medium, impact: medium. The bytes cross one more process. Mitigation: M1
  measures small and large files on a local disk, NFS, and SMB before any viewer moves.
- **Local copies fill the startup disk** — likelihood: low, impact: medium. Mitigation: "How a copy stays small and
  goes away" and the 10 GB limit bound it, and M1 tests a nearly full disk.
- **A call is missed, and uniterm still cannot quit** — likelihood: medium, impact: high. Mitigation: the check in
  `make check`, and a VM run in M6 that quits with each kind of work stuck.
- **More helpers are left behind on SMB** — likelihood: high on a dead SMB server, impact: low. Mitigation: a stated
  limit for each drive and each kind of helper. None holds a lock of uniterm's.
- **A program's approval is withdrawn while its read waits** — likelihood: low, impact: medium. Mitigation: uniterm
  checks the approval again when the helper is about to open the file, and drops the read if it is gone.

## Milestones

### M1: The reading helper

**Status:** NOT STARTED

- A test shows whether a helper under the read-only profile can fill a file that uniterm handed to it
- uniterm quits while a read of its own waits for a file that iCloud has not downloaded
- A copy that would leave less than 10 GB free is not made, nothing of it stays on the disk, and the file still opens
- After uniterm or a helper is ended during a copy, its space is free again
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
- A workbook on a slow network drive shows its first rows without the whole file being read, as today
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
- A save whose outcome is not known, or that failed, shows a ribbon on the pane, and is never repeated by itself
- A save on a disk that fills up, or whose flush or close fails, leaves the old file and says so
- On a frozen SMB drive, uniterm quits after "Quit and Stop Saving" and starts again while a save is stuck
- UTERM-087's moves and copies can use the same helper

### M6: The remaining calls

**Status:** NOT STARTED

- Every call in the list of "Every file call of uniterm's own moves" runs in its helper
- A page in `docs/` lists what runs in a helper, what does not, and why, for whoever adds a file call
- `make check` fails for a new call on a user's file outside the helpers
- A VM run quits uniterm with each kind of work stuck on frozen NFS and SMB drives, and starts it again
- The calls of AppKit, WebKit, and a driver's start that can still hold uniterm are recorded

## Decision Log

- 2026-12-28: The user chose to move file reading into helpers, from three options: moving it, keeping the limit with
  a note in the documentation, and keeping it with a message at quit. The option named saves, copies, and moves as
  part of the proposal.
- 2026-12-28 (new-proposal): The File Explorer has no copy or move yet, so there is nothing to move out of uniterm.
  The decision applies to how UTERM-087 builds them.
- 2026-12-28: The user approved 1.1, 4.1, 5.1, and 6.1. With 5.1 they asked that no save is left partly written or
  damaged. With 6.1 they asked that such messages show as a ribbon on the pane. On question 2 they asked that
  temporary copies never fill the disk and are cleaned up. The exact scope of 7.1 is now a list.
- 2026-12-28 (new-proposal): The recommendation on question 3 changed from 3.1 to 3.2. The kernel source says that the
  wait for a file iCloud has not downloaded can be interrupted.
- 2026-12-28 (new-proposal): 2.4 is new. 2.1 had workbooks read from a local copy, which would bring the whole file
  over the network first.
- 2026-12-28: The user approved 7.1 and asked that its list is documented. They approved 2.4, and set the free space
  that must stay at 10 GB or more. The draft had 1 GB. They approved the test of question
  3, whose result is in "Files on the startup disk are read in uniterm".
- 2026-12-28: The user approved 3.2 and accepted the proposal.
- 2026-12-28 (new-proposal): ADR candidate, "An interrupted write never leaves a user's file damaged, and an unknown
  outcome is reported as unknown". Undecided.

## References

- ADR-05 P4, ADR-07 P2, ADR-08 P1, ADR-10 C1 and P2, ADR-11 P1, and ADR-14 P11: what a helper may do, and what the
  design has to state.
- [Reading a driver package on a dead drive holds a shared thread](../bugs/20261227-reading-a-driver-package-on-a-dead-drive-holds-a-shared-thread.md)
- [A drive that stops answering just before a driver starts freezes uniterm](../bugs/20261226-a-drive-that-stops-answering-just-before-a-driver-starts-freezes-uniterm.md)
- [A dead network drive can freeze uniterm when the Apple menu fills](../bugs/20261225-a-dead-network-drive-can-freeze-uniterm-when-the-apple-menu-fills.md)
