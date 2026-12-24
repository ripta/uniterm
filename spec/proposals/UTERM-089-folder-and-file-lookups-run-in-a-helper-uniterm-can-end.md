# UTERM-089: Folder and File Lookups Run in a Helper That uniterm Can End

**Status:** draft
**Created:** 2026-12-24
**Updated:** 2026-12-24

## Dependencies

- UTERM-050 — "What a new terminal shows while its directory check waits" and "What an open or save panel does while its
  start folder is checked". Both behaviors stay as they are.
- UTERM-087 — the listings, folder checks, watches, and drag checks that this proposal moves.

## Impacts

- UTERM-087 "ADR Deviations" — the entries on folder checks and listings, on the end of a watch, on eight stuck calls,
  and on stuck drag checks get narrower. The entries on moves and renames, and on the drag's wait on the main thread,
  stay.
- UTERM-050 "Design Decisions (Settled)" — the directory check moves out of the app's process. What the user sees does
  not change.

## Summary

Looking up a folder or a file runs in a helper process, not in uniterm. When a network drive stops answering, the lookup
is stuck in the helper. uniterm ends that helper once no pane is waiting on the drive.

## Motivation

A call on a dead network mount can stay in the kernel until the server answers. The thread that made the call is lost
until then. A thread cannot be ended from outside, but a process often can.

uniterm makes such calls in its own process today. The limits it has keep one dead drive from taking every thread. They
also mean that a dead drive holds back work on healthy ones:

- The File Explorer runs at most 8 listings at once, in `FolderLister.swift`. Eight stuck ones hold every later listing.
- Each directory resolver runs at most 8 checks at once, in `DirectoryResolver.swift`. One resolver serves the explorer.
  The other serves terminals, reopened tabs, scripts, layouts, and panels.
- A drag check allows 4 at once, in `DragCheck.swift`. Four stuck ones refuse every drag until a drive answers.
- Opening a file has no limit. `FileRouter.swift` inspects files on Swift's shared threads, so enough stuck files can
  stall work across the app. It is filed as a bug, traced and not reproduced.

Closing a pane does not free its stuck call. The user accepted that for UTERM-087 for now, on 2026-12-24.

Probes in a macOS 26.6.2 VM show what a helper changes. The report is under References.

- On NFS, SIGKILL ended a stuck helper in 0.1 to 1.2 seconds.
- On SMB, a killed helper stayed until the server answered. uniterm could still start another helper, and could still
  quit.
- Starting a helper took about 3 ms.
- macOS holds uniterm responsible for the helper's file access. This was read from system logs. No prompt was seen.

## ADR Deviations

- ADR-05 P4: on SMB, a helper that uniterm has ended can stay after its pane closes, and after uniterm quits. The kernel
  holds it until the server answers, and no call ends it sooner. The process does no more work once the call returns.

## Design Decisions (Settled)

### The helper does every folder and file lookup

The File Explorer's listings, folder checks, folder watches, and drag checks run in a helper. So do the lookup before a
file opens, and the folder checks that terminals, other applets, scripts, layouts, and panels need.

Reading a file's contents stays in the viewers. A viewer can still get stuck on its own file.

**Decided by:** user, 2026-12-24

### A stuck helper ends when nobody is waiting

uniterm ends a stuck helper once the last pane waiting on that drive closes or moves away. No time limit ends one, so a
drive that is only slow is never cut off. A pane left open keeps waiting, and shows its ways out as it does today.

**Decided by:** user, 2026-12-24

## Design Decisions (Open)

### How work is divided among helpers

One stuck call must not hold back work on a healthy drive. uniterm must also choose a helper without making a call that
can get stuck itself. A link in a healthy folder can lead to a dead drive, so a path alone does not always say which
drive a call will touch.

- One helper for each mounted volume. uniterm picks it by matching the path against the system's mount table, read
  without asking any server. A lookup that follows a link can still get stuck in the helper of the volume that holds the
  link. Whether reading the table can block is not probed.
- One helper for each pane, plus one for work that belongs to no pane. No mount table is needed. A pane's own lookups on
  a healthy drive can wait behind its stuck one. The number of processes grows with the number of panes.
- One helper for all lookups, with several threads. When it has a stuck call and is ended, every other lookup in it is
  lost and sent again. The stuck calls still share a limit with the healthy ones until then.
- One helper at a time takes new work. When a call in it has not answered for a short time, new work goes to a fresh
  helper, and the old one keeps only what it already had. No mount table is needed. Each new lookup on the dead drive
  can make one more stuck helper.

### What counts as waiting on a drive

The settled rule ends a helper when nobody is waiting. Some work has no person looking at it.

- Any lookup that a pane, a script call, or an open request has not withdrawn. A folder watch counts only while it is
  being set up. Hidden tabs and windows count.
- Only lookups that something on screen shows as pending. A hidden tab's lookup is withdrawn and sent again when the tab
  is shown.
- Every lookup and every watch. A pane that finished its listing still counts while it shows the folder, so a stuck
  helper stays longer.

### What happens to helpers that cannot be ended

On SMB, an ended helper can remain. Each new try on the dead drive can leave another.

- Limit the number that remain for each drive. At the limit, a new lookup on that drive is refused, with a message that
  the drive is not answering. Other drives are not affected. It needs a way to tell drives apart.
- Limit the number that remain across the app. At the limit, a new lookup on any network drive is refused. Local work
  goes on.
- Start no second helper for a drive while an ended one remains. A pane that asks waits for the drive, with its ways
  out. At most one process for each drive remains.
- Set no limit, and show the number in the app. Processes can pile up until the server answers.

Whether anything tells the user that such a process remains after uniterm quits is part of this question.

### How other panes recover when a helper goes away

A helper can crash, or be ended. Its lookups and its folder watches are lost.

- uniterm starts a fresh helper, sends each waiting lookup again, sets up each watch again, and lists those folders
  again. A lookup that crashes the helper is sent again at most once, then fails with a message.
- Each affected pane shows that its folder stopped responding, with a way to try again. Nothing is sent again by itself.
- Watches stay in uniterm, and only lookups move. Lookups are sent again. The end of a watch can then still block a
  thread in uniterm, which UTERM-087 accepted for now.

The settled scope names watches as helper work. The last option would need the user to change that.

### How the helper returns an opened file

A lookup before a file opens checks the file. The viewer must then open the file that was checked, not one that took its
place.

- The helper opens the file and passes the open file itself to uniterm. The viewer reads from it. A later read in
  uniterm can still block. Closing it in uniterm can too.
- The helper returns the file's identity with its real path. The viewer opens the path, compares the identity, and
  refuses on a mismatch. That open runs in uniterm and can block.
- The helper opens the file for lookups that a read scope limits, and returns an identity for the rest.

### What bounds a helper that is not sandboxed

ADR-10 keeps helpers sandboxed. This one must read any folder that the user can.

- The helper takes requests only from uniterm, over its private socket. It offers only the lookups named here, and never
  writes, moves, or runs anything. uniterm applies every permission and read-scope check itself.
  `scripts/check-sandbox-off.sh` names the helper and the reason.
- The same, and the helper also runs under a sandbox profile that allows reading and denies writing, network, and
  starting programs. Whether such a profile leaves the user's folder permissions as they are is not probed.
- The helper is sandboxed as the others are, and uniterm passes it each folder already open. uniterm then makes the open
  call itself, and that call can get stuck.

## Risks

- **An ended SMB helper outlives uniterm** — likelihood: high on a dead SMB server, impact: low. The process is stuck in
  one call, holds no lock of uniterm's, and exits when the server answers. Mitigation: "What
  happens to helpers that cannot be ended" settles its limit.
- **macOS shows a permission prompt under the helper's name, or refuses the helper** — likelihood: low, impact: high.
  System logs show that uniterm is held responsible. No prompt was seen. Mitigation: M1 checks a real prompt before
  other work builds on it.
- **Real servers behave differently from the probes** — likelihood: medium, impact: medium. The probes used loopback
  servers on macOS 26.6.2. A real NAS, AFP, NFSv4, and macOS 27 were not tried. Mitigation: the user tries a real NAS on
  macOS 27 when M3 is done.
- **Every lookup gets slower** — likelihood: medium, impact: medium. Each one crosses a socket, and a folder of 50,000
  entries sends all of them. Mitigation: M3 measures a large folder before and after.
- **A path is changed while it crosses to the helper** — likelihood: low, impact: high. A repaired name can lead to
  another file. Mitigation: names and paths cross as raw bytes, and M1 tests bytes that are not valid text.
- **A message is lost, and a pane waits forever** — likelihood: low, impact: medium. Mitigation: when a helper's socket
  closes, every lookup it held gets an answer or is sent again. M2 tests it.
- **The drag can still freeze uniterm** — likelihood: low, impact: high. AppKit reads each dragged file on the main
  thread after uniterm's own check. The user accepted this for UTERM-087. This proposal does not change it.

No one-way door was found. The messages between uniterm and its helper are not used by anything outside the app, and a
build carries both sides.

## Milestones

### M1: The helper and its messages

**Status:** NOT STARTED

- The app bundle holds the helper. The build fails when it is missing, and the sandbox check names it with its reason.
- Both sides compare versions when they connect, and a mismatch is refused with a message.
- A name that is not valid text crosses in both directions with its bytes unchanged.
- A malformed message from either side ends the connection and crashes neither.
- A lookup in Desktop, Documents, or Downloads prompts under uniterm's name, or uses the access that uniterm already
  has.

### M2: Starting, ending, and leaving helpers

**Status:** NOT STARTED

- A stuck lookup on one drive does not delay a lookup on another.
- When the last waiting pane closes, uniterm ends the stuck helper. A slow lookup that somebody still waits on is never
  ended.
- When an ended helper does not exit, uniterm goes on, stays within the settled limit, and can quit.
- When a helper crashes, each lookup it held is answered or sent again.
- No helper on a healthy drive remains after uniterm quits or crashes.

### M3: Explorer listings and folder checks

**Status:** NOT STARTED

- A folder's entries and its real path come from one open folder, in one reply.
- A listing still arrives in batches, can be cancelled, and lets the selected tab go first.
- A folder of 50,000 entries lists without a visible delay added, by a recorded measurement.
- Eight stuck folders on one drive no longer hold back a listing on another.

### M4: Folder watches

**Status:** NOT STARTED

- A watch starts before the first entry is read, so no change is missed.
- After a helper goes away, its watched folders are watched and listed again as settled.
- Closing a tab on a dead drive leaves no thread waiting in uniterm.

### M5: Drag checks

**Status:** NOT STARTED

- A drag waits no longer than it does today.
- Stuck drag checks on one drive do not refuse a drag from another.

### M6: Opening files

**Status:** NOT STARTED

- Files stuck on a dead drive do not delay a file from another drive, and hold none of Swift's shared threads.
- A file swapped between the check and the open is refused.
- Every read-scope check still runs in uniterm, on what the helper opened.

### M7: Folder checks for terminals and other applets

**Status:** NOT STARTED

- A new terminal on a dead drive waits with no time limit, and starts in the home folder only when the user asks.
- An open or save panel still falls back to the home folder after 2 seconds, with its notice.
- A new terminal on a healthy folder starts while other checks are stuck.
- The check that only a resolver can produce a launch folder still holds.

## Decision Log

- 2026-12-24: Created from the idea "File explorer: run folder calls in a helper process" and its probes.
- 2026-12-24: The user chose the scope, every folder and file lookup. It is wider than the idea, which covered the
  explorer only.
- 2026-12-24: The user chose that a stuck helper ends when nobody is waiting, with no time limit.

## References

- [Folder helper process probes](../reports/20261224-folder-helper-process-probes.md)
- [Opening files on a dead mount can park every shared
  thread](../bugs/20261224-opening-files-on-a-dead-mount-can-park-every-shared-thread.md)
- ADR-05: P2 and P4, who ends a pane's work and when
- ADR-07: work in one pane does not end work in another
- ADR-08: a result arrives later, and the main thread does not wait on it
- ADR-10: helpers are sandboxed
- ADR-14: P7 and P11, a program's reach is judged at the effect
- ADR-19: uniterm acts on exactly what was meant, or on nothing
