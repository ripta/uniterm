# UTERM-089: Folder and File Lookups Run in a Helper That uniterm Can End

**Status:** accepted
**Created:** 2026-12-24
**Updated:** 2026-12-28

## Dependencies

- UTERM-050 — "What a new terminal shows while its directory check waits" and "What an open or save panel does while its
  start folder is checked". Both behaviors stay as they are.
- UTERM-087 — the listings, folder checks, watches, and drag checks that this proposal moves.

## Impacts

- UTERM-087 "ADR Deviations" — M3 and M4 change the entries on folder checks and listings, on the end of a watch, and
  on eight stuck calls. Each gets narrower in one way and wider in another, and carries a Pending override line that
  says how. M5 changes the entry on stuck drag checks, the decision on picking several rows, and a check of its drag
  milestone. Each carries a Pending override line. The entries on moves and renames, and on the drag's wait on the main
  thread, stay. The ADR-07 entry says "No other applet is affected". That stops being true for one drive. See "ADR
  Deviations". Amended 2026-12-25; see Decision Log.
- UTERM-050 "Design Decisions (Settled)" — the directory check moves out of the app's process. A folder that could not
  be checked is a new answer. A terminal then says why and offers Try Again, and the reported, then starting, then home
  order stops there. Amended 2026-12-26; see Decision Log.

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

- A stuck call does not always last. An NFS call ended by itself after 78 seconds, with the options that NetFS set. An
  SMB call mounted with `soft` ended after 25.5 seconds. An SMB call with default options had not ended after 150
  seconds. Which options Finder uses is not known.
- On NFS, SIGKILL ended a stuck helper in 0.1 to 1.2 seconds.
- On SMB, SIGKILL did not end a stuck process until the server answered. A small C program could still start another
  helper, and could still exit.
- Starting a helper took about 3 ms.
- macOS holds uniterm responsible for the helper's file access. This was read from system logs. No prompt was seen.

Limits for each drive, kept inside uniterm, would meet part of the goal without a helper. A dead drive would then hold
back no other drive. The stuck threads would stay in uniterm. On SMB, the probes suggest more: a process with a stuck
call cannot be ended, so uniterm itself might not quit until the server answers. That was seen on a small process, not
on uniterm. A helper takes that call out of uniterm, for the lookups it does.

## ADR Deviations

- ADR-05 P4: on SMB, a helper that uniterm has ended can stay after its pane closes, and after uniterm quits. The
  kernel holds it until the server answers, and no call ends it sooner. The process does no more work once the call
  returns. When uniterm crashes, nothing sends the kill. Each helper then finds its socket closed, and exits. In
  the VM that ended a helper stuck on NFS in about 2 seconds, while the server still did not answer. A helper stuck
  on SMB stayed until the server answered, as after a kill. A helper of the local disk that does not exit is not
  limited, and a fresh one can start beside it, which the user accepted on 2026-12-24. Nothing shows the user such
  a helper, by "uniterm says nothing about a helper that remains after it quits", so it is neither bounded nor
  visible.
- ADR-05 P4: a viewer's read that is stuck in the kernel returns after its tab has closed, or never, with nothing that
  shows it. It keeps its place in its drive's limit until it returns.
- ADR-07 P1, no carve-out: on one drive, listings, folder checks, drag checks, and opens share one helper's calls, for
  every applet. Today the explorer's stuck checks take no place from a terminal's. Stuck calls on a drive, as behind one
  permission prompt on the local disk, can so hold back a new terminal on that drive. M2 keeps places for a terminal's
  folder check, which narrows this and does not remove it.
- ADR-05 P4: a call that a closed pane leaves stuck in a helper stays there while another lookup waits on that drive,
  since such a helper is not ended. A drag check that runs out of time leaves such a call too, while its pane is still
  open. The user decided that a helper somebody waits on is never ended, by "A stuck helper ends when nobody is
  waiting". The call keeps one of its drive's places, so the places bound how many there can be. Nothing bounds how long
  it lasts, and nothing shows it. Once nobody waits on the drive, the helper is ended as stuck. Run best guess,
  2026-12-25, which the user has not ruled on.
- ADR-05 P4: the end of a folder's watch runs in its helper after the pane has closed, and nothing waits for it or
  shows it. At most 8 ends run at once in one helper. Should 8 hang, later ends on that drive wait, and their streams
  stay open with their changes dropped, until the helper ends. A hung end does not make a helper stuck, so it can stay
  in a live helper until uniterm quits. No end was seen to hang. A watch's start is part of its listing's call, so the
  entries on a stuck call cover it. Run best guess, 2026-12-25, which the user has not ruled on.
- ADR-07 P1: a folder whose watch ends its drive's helper takes the other watches on that drive with it each time. They
  are set up again. A watch that ends the helper more than about 8 seconds after each setup cannot be told from the
  others. A faster one is not told apart either while any other lookup on that drive is out at each crash. After 8
  crashes with no request from the user, and no 10 minutes of running without one, every watch on that drive is given
  up, healthy ones too, and each pane says so and offers Try Again. A text tab or a map tab offers Reload instead.
  Without a limit, uniterm would start and crash helpers without end. The crashes count against healthy lookups that
  are out each time too. A crash is laid to a lookup only when no other call is out and no watch but its own runs or is
  being set up. While a lookup sent again is unanswered, no new watch is set up in its helper for up to 8 seconds, so
  those watches and listings wait. A drag check sent again keeps no watch out. A healthy lookup that answers within
  that time is not failed for a watch that ends the helper. One that takes longer can have watches beside it at each
  crash, and then fails at its eighth. Run best guess, 2026-12-25, which the user has not ruled on.
- ADR-05 P4: uniterm checks a file that a helper passed it with `fstat`, and closes it, on queues that nothing waits
  on. Each drive has one queue for checks and one for closes, and one more queue closes the descriptors that no reply
  named a drive for. A check or a close that a dead drive holds keeps its thread after its tab has gone, with nothing
  that shows it. So one dead drive holds at most one thread in a check, one in a close, and one in the shared queue.
  Up to 32 later files of that drive wait behind the check, open, and so their opens are not answered until it
  returns. A file past those is closed unchecked, and its open says that the drive is not answering. A
  withdrawn open whose check hangs ends its helper as stuck only once nobody waits on that drive, and another helper
  then answers the drive's later lookups. While another lookup waits there, the helper stays, and the withdrawn call
  keeps its place. The thread that reads a helper's replies touches no passed file, so a hung check never hides a
  helper's end. Run best guess, 2026-12-25, which the user has not ruled on.

- ADR-15 P2: a script's `reload` of a tab whose file could not be checked keeps to the wait before a new helper, where
  the user's own Reload skips it. The reason is the "Retries" section of `CLAUDE.md`, which lets only a user's own Try
  Again start at once. Run best guess, 2026-12-26, which the user has not ruled on.
- ADR-15 P1: a failed `open-file` call goes back to the program, and offers no Try Again in the banner, where the user's
  failed open offers one. Run best guess, 2026-12-26, which the user has not ruled on.
- ADR-07 P1: saved tab files take turns with viewers' reads, so four stuck reads on a drive hold back the saved tab
  files after them on that drive, in every window. Each read holds one thread of that drive and no shared thread. Each
  waiting file shows in the banner with Cancel, which takes it out of the line before its read starts. Nothing bounds how
  long a stuck read lasts. Run best guess, 2026-12-26, which the user has not ruled on. Amended 2026-12-28; see Decision
  Log.
- ADR-07 P2 and P1: viewers' reads stay in uniterm, so one read stuck on SMB holds the quit and the restart of the whole
  app. The reads stay by the user's decision "Viewers' lookups move too, and their reads get a limit for each drive".
  The bound is the four places of each drive, and closing every tab does not free a place that a stuck read holds.
  UTERM-091 moves the reads out of uniterm. Found in the runs of 2026-12-28.
- ADR-07 P1: the viewers of all panes and windows share the four places of a drive, the startup disk included. Four
  stuck reads in some panes so hold back every other pane's reads on that drive.
- ADR-07 P2: where the disk has no room for a local copy, a decoder gets the drive's own file. A drive that stops
  answering can then hold that decoder, outside every place and limit. Run best guess, 2026-12-28, which the user has
  not ruled on.
- ADR-07 P1: a lookup that keeps crashing its drive's helper delays every other lookup on that drive by the growing wait
  before each new helper. The longest wait is 8 seconds. Other drives do not wait. Run best guess, 2026-12-26, which the
  user has not ruled on.

- ADR-11 P2 and P3: `save-tabs` is a command with an effect, and its reply can now be pending while the panel's folder
  is looked up. The reason behind the rule still holds. The effect is the panel and the turn of its questions, and it
  happens in the same step on the main thread as the reply. A pane that closes, or an authority that ends, while the
  reply is pending withdraws the lookup before any panel shows, so the error still means that nothing ran. Run best
  guess, 2026-12-26, which the user has not ruled on.
- ADR-15 P1: the user's New Tab leaves a waiting tab when its folder could not be checked. A program's `open-tab` with
  no directory fails and leaves no tab. A program has nobody to press Try Again, and it can call again. Run best guess,
  2026-12-26, which the user has not ruled on.
- ADR-08 P1: a driver's start changes into its folder inside the spawn, on the main thread. The folder is checked just
  before, and a drive that stops answering after that check still freezes uniterm. See
  [the bug](../bugs/20261226-a-drive-that-stops-answering-just-before-a-driver-starts-freezes-uniterm.md). Run best
  guess, 2026-12-26, which the user has not ruled on.
- ADR-07 P1: the watches of viewers' files share their drive's helper with folder watches, under the same crash rules.
  One watch that keeps ending the helper can so give up healthy watches of both kinds on that drive. Run best guess,
  2026-12-26, which the user has not ruled on.
- ADR-15 P1: a script's `reload` of a text tab whose watch was given up reads the file again and leaves the watch given
  up, where the user's Reload follows the file again. Following again skips the wait before a new helper, which the
  "Retries" section of `CLAUDE.md` lets only a user's own action do. Run best guess, 2026-12-26, which the user has not
  ruled on.

- ADR-07 P1: a viewer's bookmark lookups, and the image viewer's listings, link lookups, and opens, those of the images
  of a run's folder included, share their drive's helper and its calls with other panes' lookups. Enough of them stuck on
  one drive hold back other panes' lookups on that drive. Run best guess, 2026-12-27, which the user has not ruled on.
- ADR-15 P1: after a folder is renamed or replaced, an image tab that the user opened lists it again and follows it. A
  tab that a program opened only says that the folder moved, with no Try Again, even when the user steps. Finding the
  folder again could widen what the program may read. Run best guess, 2026-12-27, which the user has not ruled on.
- ADR-05 P4: after a viewer's tab has closed, the end of its file watch can still close descriptors, or finish a look at
  the file, in the helper, and nothing shows it. At most 8 closes run at once in one helper, and each watch holds at most
  one look. Neither is bounded in time. Such a call does not make a helper stuck, so it can stay until the helper ends.
  None was seen to hang. Run best guess, 2026-12-27, which the user has not ruled on.

## Design Decisions (Settled)

### The helper does every folder and file lookup

The File Explorer's listings, folder checks, folder watches, and drag checks run in a helper. So do the lookup before a
file opens, and the folder checks that terminals, other applets, scripts, layouts, and panels need.

Reading a file's contents stays in the viewers. A viewer can still get stuck on its own file.

**Decided by:** user, 2026-12-24

### A stuck helper ends when nobody is waiting

A helper is stuck when a lookup that was withdrawn has not returned after a short stated wait. uniterm ends a stuck
helper once nobody waits on it: the last pane waiting on that drive has closed or moved away. The wait starts only then.
No time limit ends a helper that somebody waits on, so a drive that is only slow is never cut off. A helper with no work
keeps running. A pane left open keeps waiting, and shows its ways out as it does today.

Amended 2026-12-25; see Decision Log.

**Decided by:** user, 2026-12-25
**Correctness fix:** the helper of a drive that is no longer mounted is ended at the next lookup, when it has no work,
and its watches are then lost, although "A helper with no work keeps running". No path leads to that drive again, since
a share that is mounted again is another drive. Each unmount would otherwise leave one more process running until
uniterm quits. A VM check saw NFS and SMB shares get a new identity at every mount. Applied by work-queue, 2026-12-25.

### Each drive has its own helper, and a link is looked up by the drive it leads to

Each mounted volume gets a helper of its own, with a stated number of calls at once. uniterm picks the helper from the
system's mount table, which it reads without asking any server. A mount point inside a folder is found in the mount
table first, since even a look at it asks the mounted server. A dead drive then ties up only its own helper, and never
the local disk's.

A link's target goes whole, with what follows it, to the helper of the drive that the mount table says holds it. That
helper follows no link. A link on the way sends uniterm back to one step at a time, and each step goes to the helper of
the volume it leads to. A target that passes through a mount inside another mount, or under an automount, is always
stepped.

A path's walk can so pass from one helper to the next. "uniterm checks each step of a path that a read scope limits"
fits that.

Rejected: following links inside a volume's helper, since a link on the local disk to a dead drive would tie up the
local helper. One helper for each pane, since a pane's healthy lookups would wait behind its stuck one. One helper that
is replaced when stuck, since each new try on a dead drive could leave one more stuck helper.

Amended 2026-12-25; see Decision Log.

**Decided by:** user, 2026-12-25

### A pane waits on a drive while one of its lookups is pending

A helper is ended once no pane, script call, or open request still waits for an answer from it. Hidden tabs and windows
count. A folder watch counts only while it is being set up. A pane that shows a finished listing on that drive does not
hold the helper. Its watch is lost when the helper ends, and a fresh helper sets it up again. "Panes recover by
themselves when a helper goes away" settles when.

Rejected: counting every watch, since a stuck helper would stay for as long as any pane shows a folder on that drive.

**Decided by:** user, 2026-12-25

### At most one ended helper remains for each drive

On SMB, an ended helper can remain until the server answers. At most one remains for each drive. A drive is told apart
by its mount, not by its path, so a share that is mounted again starts fresh. While one remains, a pane that asks for
that drive waits for it, with its ways out. A request with no pane, such as a file open or a script call, is refused
with a message that the drive is not answering. The local disk is never held back.

Rejected: a small limit for each drive that refuses panes too, one limit for the whole app, which would refuse healthy
network drives, and no limit.

**Decided by:** user, 2026-12-25

### Panes recover by themselves when a helper goes away

A helper can crash, or be ended. uniterm then starts a fresh helper when one is next needed, and sends each waiting
lookup again.

After a crash, it sets up each folder watch again at once, and lists those folders again. The lookups are sent again one
at a time, so one that crashes the helper again fails alone, with a message.

Retries have a limit. A lookup that was out for 8 crashes fails, even when another lookup or a watch was beside it each
time and it may have done no harm. Without a limit, uniterm would start and crash helpers without end. uniterm also
waits between retries, and the wait grows exponentially with each further crash.

After uniterm ends a helper on purpose, a pane that only showed a finished listing sets its watch up again when it is
next focused or asks for something, and lists again then. Until then it does not notice changes in its folder. A watch
set up at once on a dead drive would stick in the fresh helper, and its pane would then hold that helper for as long as
it showed the folder.

Four rules narrow this:

1. After a watch's second crash without 10 seconds of running in between, the folder watches are set up one at a time and
   not all at once, so the one that ends the helper can be found.
2. A watch is given up, with a message, when its helper ends with it alone on it on such a second or later crash. It is
   also given up after 8 crashes that no lookup explains, which takes healthy watches with a slow crasher.
3. The focused pane's watch is set up again by itself after uniterm ends a helper, at once or 60 seconds after it last did
   so, and not only when the pane is next focused.
4. While a lookup sent again after a crash is unanswered, no new watch is set up in its helper for up to 8 seconds. A
   watch then cannot end the helper and have the lookup fail in its place.

Rejected: an error with a way to try again in each pane, since one crash of the local disk's helper would mark every
local pane. Keeping watches in uniterm, since the start of a watch can block there.

Amended 2026-12-27; see Decision Log.

**Decided by:** user, 2026-12-27

### A listing shows its rows at once, and a link takes its kind when its drive answers

The explorer sends a folder's rows without waiting for what its links lead to. A link shows as a link until the helper
of its drive answers. It then takes its kind, folder or file, and its place among folders or files. A row can move after
it is shown. A mount point is listed from the mount table, and never waits for its server. A folder that holds a link to
a dead drive, or its mount point, then lists like any other.

Rejected: a link that never moves, which leaves a link to a folder among the files. Never following links in a listing,
which changes how every link looks. No change, which leaves such a folder with no rows at all.

**Decided by:** user, 2026-12-25

### A lookup that could not be done says so, and nothing guesses

A lookup has a third answer beside yes and no: it could not be checked. A limit, a crash, a helper that cannot start,
and versions that do not match all give it. A terminal that gets it keeps waiting, with its Start in Home Folder button,
and never starts in the home folder by itself. The explorer and a file open show a message with a way to try again. When
no helper can start at all, as after the app was replaced while it ran, each pane says so and names a relaunch as the
fix.

Rejected: doing the lookup in uniterm when no helper can start, since a dead drive could then tie up uniterm again, and
the old code path would have to be kept and tested. A spare helper started at launch, which only delays the same case.

**Decided by:** user, 2026-12-25

### A file open that waits shows a notice with Cancel

An open looks at its file before any pane exists. When the lookup has not answered after a short wait, a notice names
the file and offers Cancel. Cancel withdraws the lookup, so its helper can be ended under "A pane waits on a drive while
one of its lookups is pending".

Rejected: a waiting pane, which takes space before the file's applet is known. No notice, which leaves the open unseen
and its helper stuck until the drive answers.

**Decided by:** user, 2026-12-25

### The helper passes an opened file to uniterm already open

The lookup before a file opens checks the file. The helper then opens it and passes the open file itself to uniterm, for
the user's opens and for a program's alike. The viewer reads from it, so it reads the file that was checked, and the
open cannot block in uniterm. A later read or close there still can. The socket code keeps at most 4 passed files
unclaimed, so a large batch is paced.

Rejected: passing the open file only for reads that a scope limits, which leaves the user's own opens to block in
uniterm. No change, which lets a file swapped after the check be shown.

**Decided by:** user, 2026-12-25

### The helper only looks things up, under a read-only sandbox if one works

ADR-10 asks a helper with its own file access to say why, and what bounds it. This helper must read any folder that the
user can. It takes requests only from uniterm, over its private socket. It offers only the lookups named here, and never
writes, moves, or runs anything. `scripts/check-sandbox-off.sh` names the helper and the reason.

It also runs under a sandbox profile that allows reading and denies writing, network access, and starting programs. The
profile stays on until a test shows that folder permissions or file-type lookups fail under it. M10 tests folder
permissions on a real Mac. When they fail there, the helper ships with the first bound alone.

Rejected: the App Sandbox with each folder passed in open, since uniterm would then make the open call that can get
stuck.

Amended 2026-12-25; see Decision Log.

**Decided by:** user, 2026-12-25

### uniterm checks each step of a path that a read scope limits

A program can be limited to some folders. uniterm approves each name on the way to a file before any helper looks it
up, as it does today in its own process. Nothing outside the allowed folders is touched, by a helper or by uniterm. The
decision stays in uniterm, and each step goes to the helper of the volume it leads to. A deep path takes one message for
each step.

Rejected: a walk inside the helper that uniterm checks again, since the check would then live in two places, and a path
that crosses volumes would be handed from helper to helper.

**Decided by:** user, 2026-12-25

### Viewers' lookups move too, and their reads get a limit for each drive

A viewer's watch on its file, its lookup of a saved bookmark, and the image viewer's listing of a folder move to the
helper. Reading a file's contents stays in the viewers. Those reads move off Swift's shared threads to a queue of their
own in uniterm, with a limit for each drive, so stuck reads on a dead drive stall no viewer on another drive. A viewer
on the dead drive can still wait on its own file.

Copies, moves, and renames change files, so they stay with UTERM-087.

Rejected: moving the lookups and leaving reads alone, since enough stuck reads can still stall every pane. Leaving the
viewers alone.

**Decided by:** user, 2026-12-25

### uniterm says nothing about a helper that remains after it quits

On SMB, one ended helper for a drive can stay after uniterm quits, until the server answers. It does no work and exits
by itself, and the user could do nothing about a message. So uniterm shows none.

**Decided by:** user, 2026-12-25

## Design Decisions (Open)

None.

## Risks

- **An ended SMB helper outlives uniterm** — likelihood: high on a dead SMB server, impact: low. The process is stuck in
  one call, holds no lock of uniterm's, and exits when the server answers. Mitigation: "At most
  one ended helper remains for each drive" sets its limit.
- **macOS shows a permission prompt under the helper's name, or refuses the helper** — likelihood: low, impact: high.
  System logs show that uniterm is held responsible, and the running system names uniterm as the responsible process of
  the shipped helper. No prompt was seen, so folder permissions under the sandbox profile are unproven, and M2 to M9
  build on a helper that runs under it. Mitigation: M10 has the user check a real prompt under the shipped profile, and
  the helper ships without the profile if permissions fail under it.
- **Real servers behave differently from the probes** — likelihood: medium, impact: high. The probes used loopback
  servers on macOS 26.6.2. A real NAS, AFP, NFSv4, and macOS 27 were not tried. The answer can change how much a helper
  is worth. Mitigation: M10 has the user try a real NAS on macOS 27. Until then, later work builds on the probes.
- **A helper stuck behind a permission prompt cannot be ended** — likelihood: unknown, impact: medium. It was not
  probed, since the test VM shows no folder prompt. Mitigation: M10 has the user probe it.
- **A viewer on a dead drive still waits on its own file** — likelihood: medium on a dead drive, impact: low. Reading a
  file stays in the viewers. Mitigation: M9 gives reads a limit for each drive, so no other drive's viewers wait.
- **uniterm still cannot quit while a call of its own is stuck on SMB** — likelihood: unknown, impact: high. Viewer
  reads, copies, moves, and AppKit's drag lookups stay in uniterm. The probe saw a small process that SIGKILL could not
  end, not uniterm. Mitigation: M9 records whether uniterm quits with a read stuck on a frozen SMB share. A finding
  that it cannot goes to the user. M9 found that it cannot: see [the
  bug](../bugs/20261228-uniterm-cannot-finish-quitting-while-a-read-is-stuck-on-smb.md).
- **An app replaced while it runs gets no new helper** — likelihood: medium, at each update in place, impact: medium. A
  drive that needs a fresh helper then gets "could not be checked" until a relaunch. A new terminal there waits with
  its button, where today it starts. Mitigation: the two sides compare the version of their messages, not the build, so
  a helper from a newer build that speaks the same messages still serves.
- **Ended helpers pile up on the local disk** — likelihood: unknown, impact: medium. "The local disk is never held back"
  sets no limit there. The user accepted this on 2026-12-24, also for a helper that cannot be ended behind a
  permission prompt. M10 records whether it can be.
- **Every lookup gets slower** — likelihood: medium, impact: medium. Each one crosses a socket, and a folder of 50,000
  entries sends all of them. Mitigation: M3 measures a large folder before and after.
- **A path is changed while it crosses to the helper** — likelihood: low, impact: high. A repaired name can lead to
  another file. Mitigation: names and paths cross as raw bytes, and M1 tests bytes that are not valid text.
- **A message is lost, and a pane waits forever** — likelihood: low, impact: medium. Mitigation: when a helper's socket
  closes, every lookup it held gets an answer or is sent again. M2 tests it.
- **The drag can still freeze uniterm** — likelihood: low, impact: high. AppKit reads each dragged file on the main
  thread after uniterm's own check. The user accepted this for UTERM-087. This proposal does not change it.

No one-way door was found. The messages between uniterm and its helper are not used by anything outside the app. An app
that is replaced while it runs can start a helper from the newer build, so both sides compare versions.

## Milestones

### M1: The helper and its messages

**Status:** DONE

- The app bundle holds the helper. The build fails when it is missing, and the sandbox check names it with its reason.
- Both sides compare the version of their messages when they connect, and a mismatch is refused with a message. A
  helper from another build with the same message version serves.
- A name that is not valid text crosses in both directions with its bytes unchanged.
- A malformed message from either side ends the connection and crashes neither.
- macOS holds uniterm responsible for the helper's file access, as read from the running system.
- Reading the mount table returns at once while a mounted server does not answer.
- Under a sandbox profile that allows only reading, the helper lists Desktop, Documents, Downloads, and a network
  share, reads file types, starts a folder watch and a file watch, resolves and makes a bookmark, and passes an open
  file. The helper ships under it, or the finding is recorded and it ships without.

Amended 2026-12-24; see Decision Log.

**As built:**

- The helper ships under the sandbox profile. **Folder permissions under it are unproven**, since the test VM raised no
  permission check. M2 to M9 build on a helper whose access to Desktop, Documents, and Downloads under the profile has
  not been shown on a Mac that asks. M10 tests it. See "The helper only looks things up, under a read-only sandbox if
  one works".
- The profile allows by default. It denies writing files and preferences, the network, starting programs, opening apps
  and documents, Apple events, launchd jobs, signals to other processes, and looking up any system service except the
  file events daemon, Launch Services' type database, and Core Services' daemon. Without the preference denial,
  `defaults write` succeeded from inside the sandbox.
- Core Services' daemon is allowed because without it the helper could not follow a bookmark to a network share, a disk
  image, or any other volume than the data volume. What else it would do for the helper was not surveyed.
- What stays reachable: reading every file and preference file the user can read, the three services, the traffic the
  kernel does for a network share, signals to the helper itself, and each operation the profile does not name, such as
  opening an IOKit driver, shared memory, and asking about other processes.
- The denials of opening apps, Apple events, and launchd jobs are tested by asking the kernel what it would answer.
  Nothing attempts them, since an attempt would open an app, ask for consent, or leave a job behind.
- Every operation in the profile check worked under it in a macOS 26.6.2 VM, on loopback NFS and SMB shares too. A
  helper that had not made a bookmark followed it there, on the shares and on a disk image.
- No lookup follows a link. A link is reported as itself, with the bytes it holds, and a link on the way to a path fails
  the lookup with `ELOOP`. So uniterm gives the helper paths with their links already followed, `/tmp`, `/var`, and
  `/etc` included. Two things follow by their nature: resolving a bookmark, and a folder watch's stream, whose path is
  checked first.
- The system's bookmark calls decompose a name. A resolved bookmark's name is read back from the file as it is stored,
  and a bookmark that does not lead back to its file is not given out. No volume that tells the two forms apart was
  tried.
- The test VM has System Integrity Protection off. The debug app started a probe in its child guard's place, and the
  probe started the shipped helper, under the profile before it denied service lookups. The helper listed Desktop,
  Documents, and Downloads with no prompt, and no folder request reached TCC. `launchctl procinfo` named uniterm as the
  helper's responsible process.
- With loopback NFS and SMB servers frozen, a read of the mount table returned in under 1 ms, while `stat` and `ls` on
  those mounts did not return.
- SIGKILL ended a helper stuck in a listing on the frozen NFS share within 2 seconds.
- At most 8 watches end at once, so ends stuck on a dead mount leave threads for lookups.
- APFS refuses a name that is not valid UTF-8, so those names are tested through the messages and a stand-in for the
  filesystem, not through a real folder.
- For a path that is not valid UTF-8, no file type is looked up, and a folder watch and the making of a bookmark fail
  with `EILSEQ`.
- No message withdraws a lookup yet.
- Nothing in the app starts the helper yet.

### M2: Starting, ending, and leaving helpers

**Status:** DONE

- A stuck lookup on one drive does not delay a lookup on another.
- When the last waiting pane closes and a withdrawn lookup has not returned after the stated wait, uniterm ends the
  helper. A slow lookup that somebody still waits on is never ended.
- A helper with no work keeps running, and so does one whose withdrawn lookup returns within the wait. Leaving a slow
  folder part way through a listing disturbs no other pane on that drive.
- When an ended helper does not exit, uniterm goes on, stays within the settled limit, and can quit.
- When a helper crashes, each lookup it held is answered or sent again.
- No helper on a healthy drive remains after uniterm quits or crashes. A helper stuck on NFS when uniterm crashes is
  gone once its call returns.
- An ended helper that has not exited holds no thread in uniterm.
- A lookup that crashes its helper twice fails alone, with a message, and the other lookups finish. A lookup that
  sticks while lookups are sent again holds back none of the others.
- While an ended helper remains for a drive, a pane that asks waits, and a request with no pane is refused with the
  message. A share that is mounted again starts fresh.
- Listings, drag checks, and opens never take the last places of a terminal's folder check on the same drive.
- Whether a helper stuck on NFS exits when uniterm crashes is tested, and the ADR-05 entry is corrected to the result.

**As built:**

- uniterm owns one pool of lookup helpers. No applet asks it anything yet.
- A drive is a mount. The volumes of the startup disk count as one drive, and only that one is the local disk that is
  never held back. An external disk or a disk image is a drive like a share.
- uniterm follows links and `..` itself, one lookup for each step, so each step goes to the drive it leads to. No new
  message reports a link. M5 has since sent a link's target whole where one helper can be asked about it.
- A message withdraws a lookup, and every lookup gets exactly one final reply. A listing stops between two names when it
  is withdrawn. The message version is 2.
- The wait before a helper counts as stuck is 2 seconds. A drive's helper has 8 calls at once, 2 of them kept for a
  terminal's folder check.
- After a crash, only a crash with one lookup out is laid to that lookup. A lookup sent again has the helper to itself
  for half a second, and the time doubles with each further crash it was out for, up to 8 seconds. So a lookup that
  crashes its helper slowly can crash it more than twice before it does so alone. A lookup that sticks holds the next
  one back for that long at most.
- The lookup sent last before a crash goes first. A terminal's check goes right after it, and a new terminal's check
  joins at once, so neither waits behind the rest. While a new helper waits to be started after repeated crashes, the
  terminal's check waits with them.
- Once a lookup fails for crashing its helper alone, the crashes before it no longer count against those that wait.
- A lookup that was out for 8 crashes and was never alone fails. See "Panes recover by themselves when a helper goes
  away".
- A helper that stops before its first reply answers every lookup with "cannot start", and is not sent them again.
- A lookup that waits counts as waiting even before it has a place. A new lookup behind stuck calls so keeps the helper
  from being ended, as "A stuck helper ends when nobody is waiting" says.
- A bookmark is resolved by the helper of the drive its hint leads to, with the hint's links followed. Where a name is
  missing, the drive the walk had reached is asked. With no hint, or for a file that has since moved to a share, the
  call can still go to a helper of another drive than the file's, and stick there.
- A bookmark is "not there" only when the system says that there is no such file and its volume is mounted. In the VM
  the system said the same for a deleted file, an unmounted share, a detached disk image, and a folder with no
  permission, so the last still reads as not there. On a frozen share the system answered from its cache on SMB and on a
  soft NFS mount, and did not answer on a hard NFS mount.
- A helper whose exit is not reported in 2 seconds counts as one that did not exit. From then on a request with no pane
  is refused.
- A watch that loses its helper says whether the helper crashed or was ended. Setting it up again is M4.
- uniterm reports a helper's closed socket apart from its exit, and waits for the exit with no thread held. The image,
  document, and list converter helpers use the same code.
- Checked in the macOS 26.6.2 VM with loopback NFS and SMB servers frozen, through a test host that drives the pool. A
  lookup on the local disk answered at once. A withdrawn lookup's helper was killed 2 seconds later. It exited on NFS
  about 2 seconds after that. On SMB it did not exit until the server answered, and meanwhile a pane waited, a request
  with no pane was refused, and no second helper started. uniterm quit with such a helper left. It was gone 4 to 8
  seconds after the server answered. After SIGKILL of the host, a helper stuck on NFS was gone in 2 seconds with the
  server still frozen, and one stuck on SMB 2 to 4 seconds after the server answered. NFS and SMB shares got a new
  identity at every mount.
- A real server, NFSv4, AFP, and macOS 27 were not tried.

### M3: Explorer listings and folder checks

**Status:** DONE

- A folder's entries and its real path come from one open folder. The real path is sent first, and the entries follow in
  batches. Amended 2026-12-25; see Decision Log.
- A listing still arrives in batches, can be cancelled, and lets the selected tab go first.
- A folder of 50,000 entries lists without a visible delay added, by a recorded measurement.
- No change is missed between the listing and its watch, while the watch still runs in uniterm.
- A folder that holds a link to a dead share, or its mount point, lists its rows at once. The link takes its kind and
  its place once its drive answers.
- Eight stuck folders on one drive no longer hold back a listing on another.
- A listing that could not be done shows a message with a way to try again. When no helper can start, the pane says so
  and names a relaunch.

**As built:**

- The File Explorer's listings, folder checks, link kinds, and permission hint go through the lookup pool. The explorer
  has no directory resolver of its own, and reads no folder in uniterm. The message version is 3.
- A listing is held after its real path until the watch is set up. uniterm still starts each watch, on at most 8 threads
  for each volume. A watch start that sticks keeps its thread until it returns. Its listing keeps one of its drive's
  calls only while the listing is still wanted.
- The selected tab's folder check goes ahead too, and selecting another tab moves a check or listing that waits.
- A mount point shows no modified time. A link that has not answered shows as a link, and opening it is refused with a
  message.
- A folder that could not be checked keeps its tab, says why, and offers Try Again. The View menu has Reload Folder on
  Cmd-R. A new pane still starts in the home folder when its folder is found to be gone.
- A link that was changed since its drive answered shows as a link until the drive answers again. A change is told by
  the link's own modified time and size.
- Links that have answered take their places among the rows off the main thread. Leaving a folder with many lookups
  waiting takes each out of its queue without moving the others.
- A listing read again after a crash shows nothing new until it holds more rows than the pane already shows.
- A read that fails with an input or output error, among others, now reads as "could not be checked", not as a folder
  that cannot be read.
- The explorer's rule in `check-resolved-directory.sh` is gone with its resolver. The explorer's module still depends on
  `DirectoryResolution`, for the type of the home folder, so the compiler would let it build a resolver. Check 4 of that
  script is what prevents it.
- Listing cost, measured before and after, is in the Decision Log. No first row came more than 7 milliseconds later.
  Every link's kind among 1,000 links is known after about 110 milliseconds, where the whole listing took 22.
- Checked in the macOS 26.6.2 VM with loopback NFS and SMB servers frozen, through explorer panes in a test host and not
  the app. A folder holding both mount points and a link to each share listed in 33 milliseconds. Both links stayed
  links while the servers were frozen, and took their kind 1.8 seconds after they answered. With 8 panes stuck on one
  share, a local folder of 200 entries listed in 24 milliseconds on SMB and 15 on NFS. The stuck panes kept their
  folders, and listed once the server answered. No helper remained afterwards.
- A real server, NFSv4, AFP, and macOS 27 were not tried.

### M4: Folder watches

**Status:** DONE

- A watch starts before the first entry is read, so no change is missed.
- After a crash, the helper's watched folders are watched and listed again at once. After uniterm ends a helper, a pane
  that only showed a listing watches and lists again when it is next focused or asks for something.
- After uniterm ends a helper, a pane that nobody returned to never holds a helper. At most one live helper is held for
  the drive, and closing or leaving the pane that holds it lets it go. Helpers never end and start in a loop.
- A pane that has the focus when uniterm ends its drive's helper watches again at once, and does not stay stale until
  the user leaves and returns.
- A folder whose watch or repeat listing crashes the helper again fails alone, with a message.
- Closing a tab on a dead drive leaves no thread waiting in uniterm.

**As built:**

- A listing and its folder's watch are one request. The helper watches the folder it opened before it reads a name, and
  says whether the watch runs. The message version is 4. A listing is no longer held, and uniterm starts no folder
  watch.
- A tab has one watch, which every listing of its folder names. A running watch holds no helper alive. A tab that is
  closed or moves stops its watch without waiting.
- The checks above stand as accepted. The build falls short of or differs from them in these ways.
  - "Watched and listed again at once" holds for a watch's first crash, when it is also its drive's first in a row. A
    later crash in a row is followed by a wait for the new helper, as M6 built it. A watch with a second crash, with
    less than 10 seconds of running between the two, takes a turn of its own, with a longer wait each time. A folder is
    also not listed again at once while a lookup sent again is unanswered. It waits for at most 8 seconds.
  - "Watches again at once" holds for a focused pane only when it has not recovered by itself in the last 60 seconds.
    Otherwise it waits until those 60 seconds are over, and recovers then if it is still focused.
  - "Fails alone" does not hold for every watch. One that ends its helper more than about 8 seconds after each setup
    cannot be told from the others. After 8 such crashes, every watch on the drive is given up, healthy ones too.
- A watch is given up when its helper ends with it alone on it, with no other watch and no lookup out, and that is its
  second or later crash without 10 seconds of running in between. It is also given up after 8 crashes that no lookup
  explains. The count of 8 starts over when the user asks for the folder, or once the watch has run for 10 minutes
  without a crash. The pane then says the folder could not be watched or checked, and offers Try Again.
- A crash is laid to a lookup only when it was the one call out, and no watch but its own ran or was being set up. No
  new watch is set up beside a lookup sent again until it answers, or for 8 seconds. New listings that watch wait too.
  A lookup that ends its own helper beside healthy watches fails at its second crash, and the watches stay. It fails at
  its third when a listing was sent again ahead of it and that listing's watch then ran beside it. One that takes 8
  seconds or more to end the helper can have watches beside it each time, and fails at its eighth.
- While watches take turns, what a user asked for goes ahead of the next turn, and so waits for one turn at most. The
  turn waits for it, for half a second at most. A terminal's folder check does not wait.
- After uniterm ends a helper, the focused pane lists again, at most once in 60 seconds by itself. Another pane does so
  when it is next focused or asks. A recovering listing, and one that follows it for a change that came meanwhile, is
  withdrawn when its pane loses the keyboard.
- A watch of a drive that is no longer mounted is lost, and its helper ends. A folder below a volume's root gets no
  event from an eject, so its pane keeps its rows until it is focused or any pane's lookup finds the drive gone. It then
  says the folder cannot be found.
- A UI test ends the app's own lookup helper and expects a new file to show with no click or key.
- Listing cost in the VM, under one hold of its lock. Four runs of the final tree alternated with four of the tree
  before the review fixes, and each run gives a median. With 50,000 files the listing ended after 180 to 184
  milliseconds on the final tree and 178 to 187 before the fixes. With 45,000 files and 5,000 folders it ended after 189
  to 192, against 189 to 208. First rows showed after about 3 to 4 milliseconds in both. M3 recorded 184 and 191. Three
  earlier runs of the tree with the review fixes had read 191 to 195 and 211 to 226. The alternating runs did not repeat
  them, so they are taken as noise in the VM.
- Checked in the macOS 26.6.2 VM with loopback NFS and SMB servers frozen, through explorer panes in a test host and not
  the app. A new pane on a frozen share showed the waiting view. The focused NFS pane listed again by itself about 2.7
  seconds after it was closed, and said it was reading again. After the thaw it finished, and showed a file added
  then, with no click. The focused SMB pane said the same. Its ended helper had not exited, so no new one started until
  the server answered. It then recovered with no click. The other pane listed again only when focused.
- In the same VM, leaving the pane on NFS let its helper go, and on SMB left only the ended helper that the kernel held.
  With every tab closed, a sample of the test process showed no thread in a file call or a watch. An eject of a watched
  disk image succeeded without force.
- A real server, NFSv4, AFP, and macOS 27 were not tried in these frozen checks.
- In the same VM, an ended helper stuck on a frozen SMB share was polled until it was gone. After a freeze of about 70
  seconds it was gone 13 seconds after the thaw, both with no lookup after the thaw and with an `ls` on the share, which
  returned at the same time. After a freeze of about 30 seconds it was gone 3 seconds after the thaw, in both cases.

### M5: Drag checks

**Status:** DONE

- A drag waits half a second at most, as it does today. A healthy drag of many links may take longer than it does today,
  since a helper looks each link up before the drag starts.
- Stuck drag checks on one drive do not refuse a drag from another.

Amended 2026-12-25; see Decision Log.

**As built:**

- The folder and the dragged names go to the helper of the folder's drive in one new message, and the message version is
  5. The helper looks at the folder and then at each name. It follows no link and touches no mount point. It answers
  which rows are links or mount points, and uniterm looks each of those up on the drive it leads to. A name it cannot
  look at is told apart in its reply, and the popover names that row.
- A link's target goes whole, with what follows it, to the helper of the drive that holds it, so a deep target costs no
  more lookups than a shallow one. A link on the way sends uniterm back to one step at a time, up to that link. A target
  inside a mount that is inside another mount, or under an automount, is stepped all the way. Listings and folder checks
  follow links the same way.
- A path under an automount whose share is not mounted yet is stepped too, also when it has no link. The automount's
  drive is asked about one name in the share, which mounts it, and the share's own helper is asked from then on.
- One deadline is fixed before the first lookup starts, and the main thread waits once. A drive already known not to
  answer refuses the drag at once.
- Drag checks share each drive's 4 places for background calls and go ahead of them. With 4 stuck checks on a drive, a
  further drag there is refused at once. A drag from another drive starts.
- A drag does not wait while lookups are sent again after a crash, or while watches take turns. A crash with a drag
  check beside another call is laid to neither. While a new helper waits to be started after repeated crashes, a drag on
  that drive is refused, as M6 built it.
- A refusal names the folder, or the first row that did not answer and how many more. A drag whose files cannot be
  checked is refused, and the popover says why.
- The half-second limit is unchanged, but a healthy drag of many links takes longer than it did, since a helper looks
  each link up. 500 links to a sibling took under 1 millisecond before and take about 55 now. 500 links to targets 12
  names deep, in one folder or each in its own, take about 60, and about 73 with every core busy. Where the target's
  path goes through a link 8 names deep, they take about 270, and with every core busy 1 or 2 drags in 50 passed half a
  second. Such a drag is refused where it started before. That cost grows with how deep the link on the way is. A target
  under `/tmp` has its link at the first name, and was not measured. Only links to a sibling were measured before M5.
- The wait is on a dispatch group. A dispatch semaphore's timed wait ran up to 84 milliseconds past the deadline in the
  VM.
- Measured in the VM, 50 drags each, median and worst, before and after. 1 file: 0.0 and 0.0 milliseconds, then 0.1 and
  0.3. 500 files: 0.4 and 0.6, then 1.0 and 1.1. 500 links to a sibling: 0.5 and 0.9, then 55 and 66. With every core
  busy, the worst runs of those three were 17, 0.6, and 0.8, then 32, 1.5, and 62, and none passed half a second. A
  first drag with no helper running took 11 milliseconds.
- Checked in the macOS 26.6.2 VM with loopback NFS and SMB servers frozen, through explorer panes in a test host and not
  the app. A drag on the frozen share was refused after 503 to 512 milliseconds, against 504 to 512 before. On NFS, a
  fifth drag was refused at once and a drag from the local disk then started. Before, that local drag was refused. On
  NFS, the ended helper stayed until the thaw, and drags on the share were refused at once until it exited. A repeat
  drag after the thaw started on both.
- On SMB, drags in the first seconds of a freeze started, from the client's cache, as they did before. AppKit then reads
  the same files on the main thread.
- A real server, NFSv4, AFP, and macOS 27 were not tried.
- A UI test stops the app's own lookup helper, sees the drag refused, and sees the next drag start once the helper has
  been replaced.
- A test of a linked folder pressed Return before the link's kind had arrived, and failed once in a package run. It now
  waits for the kind.

### M6: Opening files

**Status:** DONE

- Looking up files on a dead drive does not delay a file from another drive, and holds none of Swift's shared threads.
  The viewers' own reads are not covered here.
- An open whose lookup has not answered shows a notice with Cancel, and Cancel withdraws the lookup.
- A viewer reads the file that the helper checked and opened, also when another file takes its path in between.
- A name outside a read scope is never looked up, by the helper or by uniterm. A test records each lookup. A folder
  swapped for a link between two steps leads no lookup outside the scope, also where the path crosses to another
  volume.
- A path clicked in a terminal is checked through the helper, shows the same notice, and parks no thread in uniterm.
- A saved tab file is prepared from the file that was checked, not from its path, and its lookup runs in the helper.
- An open that could not be checked shows a message with a way to try again, and names a relaunch when no helper can
  start.
- After a drive's helper crashes again and again, the wait before each new helper grows exponentially, up to a stated
  longest wait. Other drives do not wait.
- Following a link takes no more helper calls when its target lies deeper, also when the target's path goes through
  another link.

Amended 2026-12-25; see Decision Log.

**As built:**

- M6 was built in five parts: the wait before a new helper, the groundwork for opening files in the helper, routing,
  the viewers' first read, and the opens that still went by path. Routing is the lookup that picks a file's applet,
  batches, and the waiting notice.
- Every open now looks at its path through the helper, and one way of routing is left. A program's `open-file`,
  applet commands that name paths, and exec driver reads under a read scope walk the path through the helper. A path
  clicked in a terminal and a saved tab file do too.
- Where the checks are not met as written:
  - "A path clicked in a terminal ... parks no thread in uniterm" is not met. Its lookup parks none. The viewer's own
    read, and the two looks it makes before its first read, can still park one. M8 and M9 cover those.
  - "A name outside a read scope is never looked up, by the helper or by uniterm" is not met for the home folder, as
    the second point below says.
  - The test that records every lookup sees what goes to the helpers. It would not see a lookup that uniterm made
    itself. The code of the walk calls no file function, and no check holds it to that.
  - A clicked folder, or a folder a program opens, is checked, and then listed or started in by its path. So it can be
    another folder by then.
  - The home folder: uniterm asks a helper about it, with its links followed, to know what the protected places cover.
    No path a program gave is in that lookup, and it can lie outside the scope.
- The text, image, data, and map viewers make their first read from the file the helper opened, also when its path
  holds another file by then, or none. A saved tab file is prepared from that file too. That covers a program's
  `open-file` and a path clicked in a terminal. It covers the first read only. After a swap, the text and map viewers
  show the checked file, then see another file at the path and load it, so a link's target can still end up on screen.
  The bug "A path clicked in a terminal is opened again after its check" stays open with the choices.
- Every later read goes by the path. That covers a reload, a restore, a step to the next image, and another sheet of a
  workbook. What each viewer does when the path holds another file than the one it first read:
  - The text viewer compares the path with the file it read once its watch is on, and shows the new file as it does any
    change.
  - The map viewer does the same, by its rules for a change on disk. A save still compares the file's bytes with the
    ones the pins came from, so it writes over no file the tab never showed.
  - The data viewer watches nothing. Its status line says that the file was replaced and that the table shows it as it
    was opened. Another sheet of a workbook is read from the new file, and the line then says so.
  - The image viewer watches no file either. It posts one message that the file was replaced as it opened. A later
    replacement goes unnoticed until the image is read again, as before.
- A batch holds at most 64 checked files between their look and their viewer's read. A file past that is let go, and
  looked at again when its viewer reads. It is then read from what the second look opened, under the applet the first
  one picked.
- The text, data, and map viewers make that second look before the tab waits its turn to read, so a drive that does
  not answer holds no other file's turn. What it opens is kept while there is a place among the 64. Past that it is
  let go, and the viewer looks once more at its turn. A drive that stops answering between those two looks still holds
  that turn.
- A second look that gets no answer shows in the viewer with its reason and Try Again. The user's Try Again or Reload
  asks a helper at once. A script's `reload` of a text tab asks again too, and keeps to the wait before a new helper.
  No banner lists it. The data and map viewers gain a Reload command in the View menu, on Cmd-R, which is on only while
  the pane offers Try Again. The text viewer's Reload does the same. The image viewer's button says Try Again,
  and Reload Folder does the same there. A map says the reason on the pane also while its tiles load, since a map with
  nothing on it reads as an empty file.
- Pins added to a map after its failed second look are unsaved work. Its Try Again asks the discard question before it
  drops them. A no keeps the pins, and Try Again stays.
- Another file that takes over a tab, loaded aside or sent by a program, is the only one the tab asks for again. The
  old file gives back its place among the 64.
- A map that a save wrote, to its own file or another, drops what it said about the file it could not check, and the
  offer to ask for it again.
- A second look has no half-second notice and no Cancel. Closing its tab withdraws the lookup at once. Only the
  helper's own call stays out, until the drive answers or the pool gives the helper up.
- A drop on a viewer's pane, a viewer's Open in This Pane, and its Open button look through the helper, and wait and
  fail in the window's banner as a routed file does. A file that opens takes the tab's selection by the same rule on
  focus. A pane closed during the wait takes nothing. Try Again after its pane closed opens the file as File > Open
  would. A file the helper may not open gets a tab that says why.
- A table that stopped for low memory says that its file was replaced only once it shows the new file's rows.
- A batch of several hundred files opens in the data viewer with its default limit of 256 open files. The text, map,
  and image viewers keep descriptors of their own for each tab, to watch or to hold the image, as before. This change
  adds none to a tab, and no batch of them that large was tried.
- The looks of a batch run at once. Files that answer within half a second open in the order asked. A later file opens
  when it answers, so later files open in the order their answers arrive, one at a time. A file that does not answer
  delays no other.
- The question about a batch over 10 files counts the files still being looked at, and says how many there are. A No
  cancels their looks, and a Yes is not asked again as they answer.
- The user has moved on once a key was pressed, or the pane, field, or window with the keyboard is another one, since
  the open was asked for. All of that is recorded as the open is asked for. A pane that replaces its own view counts
  too, so a doubt goes toward leaving the keyboard alone. The answer to a question that was shown does not count.
- A file that opens late takes the focus only when nothing of its open had opened and the user has not moved on. A file
  that is read before its pane opens takes none once the user moved on, however quickly its look answered. A file that
  answers within half a second and needs no read takes the focus as any open does.
- A late file that does not take the focus leaves the first responder where it is. It joins a viewer or the File
  Explorer as a tab that is not selected, or opens in a new pane, or in a new window behind the key one. A window closed
  while a file was looked at gets nothing, and the file goes where an open made then would go.
- A late Open With does not show its chooser to a user who moved on. The banner says the file is ready and offers Open
  With.
- A prepared file's question, such as a saved tab file's, is not shown to a user who moved on. It is decided after the
  file is read. The banner says the file is ready and offers Open, which asks the question.
- A window that opens behind the one being typed in is named in that window's status bar.
- A window too short for both the banner and its panes grows while the banner shows, as far as the screen allows. It
  grows downward, and upward where the screen ends below it. Once the banner goes it takes its old frame again. A window
  the user only moved keeps its top edge where they put it and gets its old height back. A resized window is left as it
  is. A saved layout and the place of a new window use the frame without the added room. A full-screen window, or one
  already as tall as the screen, cannot grow, so its panes overflow by the banner's height until it goes.
- A look that has not answered after half a second shows in a banner above the panes of the window that would take the
  file. The banner has space of its own, so it hides nothing, and a terminal is resized once when it appears and once
  when it goes. One banner and one Cancel cover every waiting file of the window. Closing the window cancels them. A
  batch's files join it as one change, with one VoiceOver announcement. With no window, one opens with a launcher to
  hold the banner. The launcher is closed when the file's pane lands beside it, and the window is closed when its files
  are canceled or dismissed, unless the user typed in the launcher or moved or resized the window. A layout saved while
  it waits holds that window.
- A file that could not be checked stays in the banner with the reason, Try Again, and Dismiss. Try Again repeats the
  open that failed: the failed files of a batch as one batch, with the same placement and the same rule on focus, and
  Open With with its chooser. Failures of files that waited and that arrive within half a second post one status
  message. Try Again does not wait for a new helper. When no helper can start, the reason asks for a relaunch. A file
  that may not be read is still
  routed by its facts, and its viewer says why it cannot show it, as before.
- A program's open of files with no prompt counts against the queue's limit of waiting opens while any of its files is
  still being looked at. `uniterm open` already answers when its open is queued, so no caller waits for a canceled one.
- A question that follows the user's own Open With choice waits in the banner when the user moved on after the choice,
  while the file was read. The chooser between applets that claim a type equally can also come up over what the user
  types. The app does not pass one to routing today.
- The regression test for the dead drive could not run on the old code, since the types it uses did not exist. So it
  pins the fix.
- Each drive runs 8 lookups at a time, and further ones wait their turn in the pool. At most 32 checks of passed files
  wait for a drive. A file past that is let go unchecked, and its open says the drive is not answering.
- Each drive counts the crashes of its helpers. The first has no wait. The second waits 0.5 seconds, and each further one
  doubles that, up to 8 seconds. The count starts again once a helper has run for 10 seconds after its first reply
  without a crash. So a lookup that fails at its eighth crash has waited 23.5 seconds in all for new helpers, when the
  drive's count was zero at the lookup's first crash and no helper ran for 10 seconds in between. With a count that was
  already high, it can have waited up to 56 seconds. This follows the project's rules on retries in `CLAUDE.md`.
- The wait runs from the crash. A new helper starts only once the wait is over and the old one has exited, and only when
  something waits for the drive.
- Only a crash of a helper that had answered its greeting counts. A helper that uniterm ends, as stuck or for a drive
  that is gone, starts no wait and leaves the count as it was. A drive that is gone usually drops its count with it.
- The local disk waits too. It is still never held back by an ended helper that has not exited, which is what "At most
  one ended helper remains for each drive" says of it.
- A pane's lookup, a terminal's check, and a request with no pane all wait, and none is refused for the wait. A lookup
  that is withdrawn and asked again waits the same.
- A drag does not wait. From the second crash in a row it is refused at once, with a message that the lookup helper is
  restarting, and so is a drag that was already out or waiting for a place. After a first crash it is sent again.
- Reload Folder and Try Again start the helper at once, and the count stays, so the next crash waits longer still. What
  else waits for that drive goes to that helper too. A focus or a move to another folder does not end the wait.
- A drive that is unmounted during a wait holds nothing back. Nothing watches for unmounts, so what waited for it is
  routed again when another lookup is next placed, or at the latest when the wait ends.
- A helper that runs for 10 seconds or more before each crash starts the count again every time, so it never waits. That
  costs at most one helper process every 10 seconds for such a drive. The limit of 8 crashes still ends the lookup or
  the watch that causes it, but nothing slows a crash that no lookup or watch causes.
- The reply to an open carries the file's facts, read from the descriptor it passes: kind, size, dates, content type,
  real path, and whether its volume tells case apart. The content type is asked by the path that was opened, and left
  out when that path no longer names the same file. A regular file is passed. A folder is answered with its facts and
  no descriptor, unless the request asks to hold it. A plain open of a folder is for search, which asks no right to
  read it, and has no real path when it may not be searched. A held folder is opened for reading, for a scoped open
  that lists it. What is a FIFO, a socket, or a device when the helper looks at its name is not opened. A name swapped
  for one between the look and the open is opened without blocking, then refused. The message version is 7.
- uniterm takes a passed file only when it is a regular file, or a held folder, on the drive and with the inode that the
  reply names. Size
  and dates are not compared, since a file that is being written changes them. Any other descriptor, a missing one, or
  one beside another message ends the connection. Each descriptor is taken with its own message, so many opens in a row
  need no pacing under the limit of 4 unclaimed files.
- The check runs on a queue of the drive's own, and not on the thread that reads the helper's replies. A reply with a
  file is delivered once its file passes, so it can follow replies sent after it. A check that hangs holds back the
  later replies that pass a file of the same drive. It holds back no other reply, nor the helper's end.
- A passed file closes on a queue that only closes use, one for each drive. A refused file closes on the queue of the
  drive its reply names. A descriptor that no reply names a drive for goes to one shared queue. Such a descriptor comes
  from a helper that misbehaves, or from a connection that ends before its reply is read. So a drive that stops
  answering holds at most one thread in a check, one in a close, and the shared queue's one. Past that bound, its later
  files stay open until the stuck call returns, and so do the shared queue's later descriptors, whatever their drive.
  No file of another drive that a reply named waits.
- Whether opening a file that is only in the cloud starts its download, or only a read does, is not known. The SDK's
  headers and man pages do not say. `open(2)` documents only that a folder on the path that is not downloaded can fail
  with `EDEADLK`, when the process's I/O policy forbids downloading it. uniterm's viewers open such a file for
  reading today too, and then read it. The difference is that the helper now makes the open. The viewers' open paths
  should not assume that an open is quick for such a file.
- A passed file is read at an offset, so two readers share no file position. Whoever hands the descriptor to other code
  must read it the same way.
- A request that fails because of a link on its path is answered with the link's place among the path's names and what
  the link holds, and uniterm goes straight there. The helper looks at the names in order, follows none, skips mount
  points, and stops at the first link. It gives no place for a path that holds `..`, passes an automount, or crosses a
  mount inside another, and uniterm then steps the path as before. In the VM, a drag of 500 links to targets 12 names
  deep behind another link took 291 milliseconds in the middle before this and takes 123 now. With every core busy it
  took 432, past half a second in 3 of 50 drags, and takes 192, past it in none.
- A lookup can be asked to follow no link. It reports the first link and what it holds, and sends no path but the one
  asked about and its beginnings. It refuses `..` and bookmarks. Scoped opens and clicked paths use it.
- A scoped open asks about one name at a time, after the scope allows it. It approves a link's target before anything
  looks at it, and never sends a target whole. After the final open it compares the real path with the approved one.
  The scope's folders that the path needs are asked about first, with their links followed.
- A lookup that could not be completed is `could not be checked`, never `not in the scope`. It names no place outside
  the scope, since only names inside the scope and the scope's own folders are asked about. A path outside the scope can
  get it too, when a folder of the scope does not answer or the walk limit is reached, whatever is at the path. A walk past the limit of 4
  for a connection or a driver says that too.
- A program's open that takes more than half a second shows in the window's banner with Cancel. A failed `open-file`
  call offers no Try Again, since the program gets the error. `uniterm open` and an allowed Launch Services sender have
  no call waiting, so their failures show in the banner with Try Again. A command that names a path shows as an
  `open-file` call does. The window keeps the task of each such call, and cancels it when the connection closes or its
  authority ends.
- A question that follows a read of a program's open waits in the banner once the user has moved on since the program
  asked, and an `open-file` call waits with it. Every question of one open takes its turn, so no two are up at once. No
  file of the open is placed while one is up, since a window with a sheet takes no new pane.
- A read that takes longer than a look may, such as a tab file's, waits in the banner where Cancel ends the wait. Reads
  of passed files run on one queue for each drive. A call stuck in such a read cannot be ended, and later reads of that
  drive wait behind it.
- A clicked path must be the file or folder itself: no link on the way, and the opened file's real path equals the
  shown one, apart from the `/private` aliases.
- The tests of the scoped open record what uniterm sends its helpers. The helper's own looks in that mode are covered
  by the tests of following no link. The clicked-path test and the Open With test fail with their protection removed.
  The other new tests pin the fix, since the types they use did not exist. Each protection was removed once, and a test
  failed.

### M7: Folder checks for terminals and other applets

**Status:** DONE

- A new terminal on a dead drive waits with no time limit, and starts in the home folder only when the user asks.
- An open or save panel still falls back to the home folder after 2 seconds, with its notice.
- A new terminal on a healthy folder starts while other checks are stuck.
- A folder that could not be checked never starts a shell in the home folder.
- A script or layout that names a folder which could not be checked gets a different error from one that is not a
  folder.
- Closing a waiting terminal withdraws its check, and so does a panel that stopped waiting.
- The check that only a resolver can produce a launch folder still holds.
- A read scope and a launch folder that a program names are resolved through the helper.
- When no helper can start, a waiting terminal says so and names a relaunch.

**As built:**

- M7 was built in two parts. The first covers terminals, reopened tabs, scripts, layouts, exec drivers' layouts,
  panels, Save Screenshot, and Save Tabs. The second covers read scopes and launch folders.
- A folder check answers a folder, not a folder, or could not be checked, with a reason. The resolver takes its lookup
  as a closure, keeps no bound or line of its own, and shares one lookup among callers that ask the same question. A
  lookup is withdrawn once its last caller is cancelled. The app's one resolver asks the helpers.
- A terminal's check asks in the places kept for terminals on its drive. Every other check asks as a request with no
  pane.
- A terminal whose folder could not be checked keeps its waiting view. It names the folder and the reason, and offers
  Try Again and Start in Home Folder. Reload Folder on Cmd-R does what Try Again does, and is offered only then. The tab
  also checks again when it gains the keyboard, at most once in a wait that grows to 8 seconds. No shell starts, and
  the next folder of the order is not tried.
- A check that the tab makes by itself never starts a shell in the home folder. When no folder of the order is there,
  the view says that the folder is gone and keeps its buttons.
- A failure in a pane without the keyboard is read to VoiceOver when the pane gets it, in terminals and in the File
  Explorer.
- The start folder of a picked or dropped file is looked up by the helper too. A file that could not be checked is not
  opened, and the pane says why.
- A reopened tab whose folder could not be checked comes back waiting, with its earlier output, and the window says why.
- A script or layout that names such a folder fails with `failed` and the reason. `bad-argument` stays for what is not a
  folder. An `open-tab` that names no folder gives the reason and no path.
- A check is withdrawn when its tab or pane closes, when its button replaces it, when a program's connection or
  authority ends, when a driver's run ends, when its window closes, and when a panel stops waiting.
- A panel opens at once in the home folder when its folder could not be checked, and the status bar says why. It still
  waits 2 seconds for a folder that has not answered.
- Save Screenshot and Save Tabs look their folder up under the same 2 seconds, in place of a check on the main thread.
  Save Screenshot falls back to the Desktop folder. A program's `save-tabs` now answers after that lookup, and its
  command is marked as one that may wait.
- Where the checks fall short:
  - A drive that stops answering between a folder's check and the shell's start can still start the shell in the home
    folder, by the fallback that the terminal library takes.
  - Two places of a drive's 8 are kept for terminals. Once stuck lookups fill all 8, a new terminal on that drive waits
    too.
  - A withdrawn check that is stuck stays in its helper while another lookup waits on that drive. See "ADR Deviations".
- A driver's read request, a package's read gate, its listed and start folders, a bare driver's launch folder, a live
  run's read folders, the startup review, Controllers & Permissions, the home folder, and an input folder's case rule
  are now looked up by a helper. A folder that could not be checked is never remembered, and uniterm grants nothing
  for it by itself. A request or a review does not keep that answer: the next one looks again. A live run's read folder
  is looked up again at its next use.
- The user's own answer to a controller's review still grants as written. Allow for This Run grants the whole read
  scope as written, a folder that could not be checked included. Allow Once grants no read scope, except to a program
  that only asks questions, which gets it the same way. Both answers grant an input folder that could not be checked, as
  written.
- Such a folder matches no remembered approval, with one exception. A controller's remembered path-read approval is
  compared by the path as written, as before this change. See
  [the bug](../bugs/20261226-a-remembered-path-read-approval-follows-a-folder-that-became-a-link.md).
- A driver's read request that needs such a folder fails with `failed` and asks nothing. A startup review names each
  one, of a read scope or of a host launch, and offers no remembered choice. A package that lists one is still asked
  about, with no trust choices, and its run's remembered powers leave that folder out until the next Run. A launch
  folder that could not be checked ends the launch before the launch is asked about, and Run tries again. A driver that
  needs environment values asks for those first.
- Every launch looks its folder up before a grant, an approval, or a prompt judges it. The prompt names where the folder
  leads, a grant or a controller's approval covers that folder, and the driver starts there. A relative path the driver
  sends starts there too. A controller that ends takes its unstarted launches with it.
- At the start, a controller's approval is judged first, which waits for every folder it names. The launch folder is
  looked up last, and nothing is waited for after it. The folder, the pane's owner, the pane's grant, and the
  controller's approval are then checked at once, and a launch that fails a check ends. An approval that lost a host
  launch in the meantime fails. A launch folder that led elsewhere while an approval judged it is not covered.
- An approved folder can still be replaced while the launch folder's last lookup runs. The driver then starts in the
  folder that the approval covered when it was judged, as it would had the folder been replaced just after the start.
- A run that loses its tab is approved again against the home folder and the input folder as they are looked up then. A
  run that joins a waiting review replaces the review's answer about the input folder. A trust choice reads that answer
  again after its last lookup, so a run that joins meanwhile with an unchecked folder is not remembered. One that joins
  while the policy is saved keeps waiting. No test holds a save by itself, so none proves this last part.
- A lookup that waits for a script's run, its launch, or a review's trust choice is withdrawn when the connection
  closes or is revoked, or the review goes.
- A terminal that runs a program is started only by the user's Run or Try Again. A check that uniterm makes by itself
  says that the folder answers again.
- The helper's real path and `realpath` agree for links, another letter case, other Unicode forms, a linked home
  folder, and a volume that tells case apart. They differ for a path written under `/System/Volumes/Data`, and for a
  folder the user cannot search that is named in another case. A saved approval spelled that way asks again. It matches
  no other folder, so no saved version changed.
- A drive can still stop answering between a launch folder's last check and the spawn, which changes into it on the main
  thread. See [the bug](../bugs/20261226-a-drive-that-stops-answering-just-before-a-driver-starts-freezes-uniterm.md).
- The `uniterm` command still looks its own input file and folder up in its own process. A package's files and its
  interpreter are still read off the main thread, not by a helper.
- Many new tests pin the fix, where the types they use did not exist. The tests of asking again, of a joining run, of
  a review's host-launch folder, of the waits before a start, of a run that joins during a trust choice's lookup, of the
  withdrawals, and of a restored program failed before their fixes. The tests of an approval that is revoked, narrowed,
  or judged elsewhere, and of a real path that is not UTF-8, pin the fix. Protections were removed one at a time or in
  groups, and a test failed for each. Cancelling a save's lookup at the end of the save is covered twice, so removing
  one of the two fails no test.
- The UI classes prove the waiting view and Try Again against a debug hook, not a dead drive. A scratch test in the VM
  repeated the terminal checks against frozen NFS and SMB servers. A new terminal on the dead share waited, one on the
  local disk started at once, Start in Home Folder started a shell, and closing a waiting terminal withdrew its check.
- On NFS the stuck helper was gone 3 to 4 seconds after its last terminal let go. On SMB it stayed until the server
  answered, and was gone 12 seconds after. A second terminal on that share waited on the same ended helper.

### M8: Viewers' watches, bookmarks, and folder listings

**Status:** DONE

- A viewer's watch on a file on a dead drive holds no thread in uniterm, and its stop does not wait.
- After a crash, a viewer's watch on its file returns at once. After uniterm ends a helper, it returns when the pane is
  next focused or asks for something, as a folder watch does. A change made meanwhile is noticed then.
- Viewers' watches, bookmark lookups, and folder listings never take the places kept for a terminal's folder check.
- A moved file is still found through its bookmark, and a map still tells a file in the Trash from one moved elsewhere.
- The image viewer steps through a folder's images as before, and a dead drive delays no other folder's.

**As built:**

- M8 is built in four parts. The first moves a viewer's lookups of its stored path and bookmark, and its Trash check,
  to the helper. The third moves the watches of the text and map viewers. The fourth moves the image viewer's folder
  listings and its opens.
- All four viewers find a file again through the helpers, and no viewer falls back to a lookup of its own. The message
  version is 8.
- The helper says whether what a bookmark found is in a Trash, and judges it before it opens the file. The read-only
  profile needed no change. In a macOS 26.6.2 VM, under the shipped profile, the system called a file in the user's
  Trash and one in a disk image's Trash contained in a Trash, and ordinary files not, with the same answers as without
  the profile. That VM has System Integrity Protection off, so a Trash that macOS protects from the helper was not
  tried. A file that the helper may not open is answered with the path the system gave.
- A bookmark of a link names the link. The pool refuses an empty bookmark and one over 64 KiB, and the viewers treat
  either as no bookmark.
- A bookmark is asked of the drive of the volume it names, while something is mounted there. Otherwise the stored path
  says which drive. That reading the volume from the bookmark asks no file system was not tried against a frozen share.
- A viewer whose file could not be checked says why and offers Try Again, also for a restored tab. It keeps its stored
  path and bookmark, and follows nothing.
- A stored bookmark is kept unless it is known to name another file. When nothing says so and no new one can be made,
  the stored one stays.
- A lookup made by a viewer asks as a pane's, outside the places kept for a terminal's folder check. A map's renewal of
  its bookmark waits in the background.
- A map that finds its file in a Trash asks about the stored path's folder, to tell a move from a path that already led
  there. When that folder could not be checked, the answer is "could not be checked".
- A moved file is stored under the path the helper gave.
- A lookup of a viewer is withdrawn when its load is replaced or its tab closes. A map also withdraws the lookups of
  its change check and its bookmark renewal when another file takes the tab. The check itself goes on to that file.
- A path that is there is shown at once. Its stored bookmark is looked at and renewed afterwards, so a bookmark that
  names a dead drive holds no file back. A viewer waits for the bookmark before it shows a file only when the path is
  missing, or when an image's path now holds a folder where it held a file, or the reverse.
- A bookmark that the system cannot read leads nowhere. It is made again when the path is there, and a missing file is
  reported as missing. A bookmark on a volume that is not mounted still could not be checked.
- `make check` refuses a file URL built from a path without its kind in the viewers, WindowKit, and SourceAccess,
  since the system then looks at the path to learn it.
- The second part gives the helper the watches that the viewers will use. Nothing in the app asks for one yet. The
  message version is 9.
- A watch of a name holds the folder and what stands at the name, each through a descriptor, and tells of a name that
  comes, goes, or changes, its mode and owner included. A link at the name is watched as itself. A folder that goes and
  leaves none at its path ends the watch, and the helper says so. So does a shortage of descriptors at a new open of
  the name.
- macOS refuses even an event-only open of a file that may not be read, and nothing then says that its mode changed. So
  a watch looks again at a name that is there and that it could not hold. The waits start at half a second and double up
  to 5 seconds.
- Both kinds of watch follow one set of crash rules, with a count, turns, and a limit. The first part's separate file
  watches are gone.
- A watch's descriptors close on a bounded queue of the helper's own for such closes, and each watch looks on a queue
  of its own. A folder's stream still ends on its own queue.
- The helper raises its soft limit on open files to 10240, or to less when the hard limit or the system's limit for one
  process is lower. A process is otherwise started with 256. Its profile denies starting programs, so nothing inherits
  the raised limit.
- In a macOS 26.6.2 VM, a helper started with a limit of 256 held 5118 watches of files in one folder, at two
  descriptors each, and refused the next with `EMFILE`. It then used 27 MB of memory.
- Each change in a folder makes every watch in that folder look at its name once. With thousands of watches in one
  folder, setting them up while files were added there took too long to finish in two minutes.
- The third part moves the watches of the text and map viewers to the helper. uniterm no longer opens or looks at a file
  to watch it, and no viewer falls back to a watcher of its own. The message version is 10.
- In the VM, a text tab and a map tab held no open descriptor under the folders of their files. By the code, each held
  two before, or three through a link into another folder. This was not measured before the change.
- A watch follows each link on the path, up to 32. Each link and the file are watched as names of their own, and each is
  watched before it is looked at. A rename of a folder above a watched one is still not seen.
- A folder that is not there, or a name that could not be watched, is tried again after waits that double from half a
  second to 5 seconds, for as long as the tab watches it. The waits start over once every name has been watched for 10
  seconds. The first try after a watch is lost this way is at once.
- After a crash, a watch is asked again at once, and after a second crash soon after it takes turns as a folder watch
  does. After uniterm ends a helper, it returns when its tab is put in the pane, when the pane gains the keyboard with
  the tab shown, or when the user asks for the file. That is a text tab's Reload or Try Again, a map's Reload or Save,
  or the Revert that a save offers. A map's Reload is on while its watch is ended. A window that only comes back on
  screen does not bring it back.
- A user's selection of a tab also starts the pace of its recoveries and its count of crashes over. A tab that a close
  or an open puts in the pane, such as after a script closes the one before it, gets its watch back and resets neither.
- While the pane has the keyboard, the ended watch of the tab it shows also returns by itself, at most once in 60
  seconds. A hidden tab's does not. This extends the Pending override on "Panes recover by themselves when a helper goes
  away" to the viewers. The user has not answered it.
- A watch that the system refuses with a permission error is given up at once, and the tab says so. A folder that may be
  searched and not listed is watched like any other. Any other failure to watch is tried again, and the tab says nothing
  meanwhile.
- A file replaced by a link that loops, or by a chain of more than 32 links, reads as "Moved or deleted", as before.
- A program's reload does not start the count of crashes or the pace of recoveries over.
- The map's box behind its explanation had no size, so the text and its buttons drew straight on the map. That held for
  Try Again before this part. The box now holds them.
- A watch that returns is compared with what was last seen, and a difference is reported. A look that could not be
  checked reports nothing, so it never reads as a removal.
- A load waits until the watch is set up, or could not be. A file that cannot be watched yet still shows. A map that
  holds bytes read before its watch was set up checks its file once more after it. The check before a save is unchanged.
- A change of a file's mode, owner, or group now counts as a change, which closes
  [the bug on permissions](../bugs/20261225-a-change-of-permissions-alone-is-not-noticed-by-a-file-watch.md). An extended attribute or an access list alone still does not.
- A watch that is given up says so as "Not following changes" in the status bar. A text tab also warns, and names Reload
  in the View menu. A map says why on its pane, with a Reload button, and keeps its pins and edits. A script's reload
  reads a text file again and does not follow it again.
- A tab that loads while nobody sees it asks for its watch in the background. A restored tab that is not selected does
  not load until it is, so it asks nothing before that.
- A check of a file URL's kind now reads inside string interpolations too. A look for calls of
  `appendingPathComponent` that ask the disk found one, in the image viewer.
- With a frozen NFS server in the VM, a text tab and a map tab on the share waited, and a change to a local file showed
  in another tab in 0.2 seconds. Closing the two tabs took 0.03 seconds, and the share's helper was gone 4 seconds later.
  A frozen SMB server was not tried.
- The fourth part lists an image folder through the helper, and the helper opens the first image, each step, and each
  prefetched image. It passes each file open. The message version is 11. The image viewer watches no folder and no file,
  as before, so it had no watch to move.
- A listing and each open of an image name the folder that was listed, and the helper refuses another folder at that
  path. A listed name that is a link is followed, by the drive it leads to.
- A folder that was renamed or replaced is listed again. What stands at its path is listed first. The bookmark is
  followed only when no folder is there, and never into a Trash. While the list is made, the shown image stays, and the
  last step asked for wins once it ends. A list that fails keeps the image, names it, and offers Try Again, which starts
  over. A program's folder is never listed again, so its message offers no Try Again. A program's folder that is gone is
  reported once, and its images are not dropped from the list one at a time.
- A step that could not be checked keeps the shown image, stays on the name that was asked for, and offers Try Again in
  a bar over the image. A slideshow stops there. Reload Folder tries the image again. A program's next, previous, first,
  or last that meets such a step ends with an error.
- A step that has shown nothing for half a second names the image it is opening in the status bar, and says it once to
  VoiceOver. A slideshow and a hidden tab do not announce it.
- A step onto an image that is being prefetched asks for it again at the usual priority.
- The images of a program's run folder, which a slide shows, are found through the helpers too. Their contents are read
  in uniterm. Each lookup of them asks as a pane's. A folder of the run must still be its own real path, compared as its
  approval compared it.
- A list that waits on a link delivers what it knows after half a second.
- Before this part, a tab that stepped onto a prefetched or cached image kept the file of an earlier image open. It no
  longer does. A test found it.
- A load of a chosen or sent image asked the decoder for two decodes when its queue was idle, and its time bound did not
  start at the send. A refused decode asked again without end and crashed uniterm. Both predate this milestone, and a
  test that failed once under load led to them.
- How each check above is met:
  - A watch on a dead drive: the third part, for the text and map viewers. The data and image viewers watch nothing.
  - A watch after a crash or an end: the third part.
  - The places kept for a terminal's folder check: every lookup of a viewer asks as a pane's, the image viewer's
    listings and opens included.
  - A moved file and the Trash: the first part.
  - Stepping: "steps through a folder's images as before" is not fully met, its words stand, and the user has not
    ruled. A dead drive delayed no step in another folder in the frozen checks below. Images step in the same order, with
    the same filter, hidden files, and limits. Stepping differs from before in five ways. A folder that was renamed or
    replaced is listed again. A link is listed once it has been looked up, or by its name after 2 seconds with no answer.
    A step that could not be checked keeps the image shown, where a failed open used to drop the image from the list. A
    held or slow step shows no new image until its open ends. A slideshow waits for the open under way.
- In a macOS 26.6.2 VM, a window held a text tab, a map tab, and an image folder on a frozen share, with a second image
  folder and a text tab on the local disk. NFS was mounted hard. With the NFS server frozen, a step in the local folder
  showed within 0.6 seconds, a change to the local text file showed, and Escape and the arrow keys were taken. A step in
  the share's folder to an image that was not prefetched kept the shown image and was still waiting after 15 seconds,
  with no message. Stepping back showed at once.
- Closing the three panes of the share took 0.1 seconds each, and the share's helper was gone 8 seconds after the last.
  Quitting took 0.2 seconds, and no helper was left.
- With the SMB server frozen, the same steps, closes, and quit behaved the same. The share's helper, which uniterm had
  ended, stayed after its panes closed and after uniterm quit. It was gone 7 to 14 seconds after the server answered.
- With the share mounted soft over NFS, a step said after 6 seconds that the image could not be checked, and kept the
  image shown. Try Again showed the image once the server answered.
- With the NFS server frozen under a hard mount, a step that waited said "Opening c.png" in the status bar, in light and
  dark. A slideshow waited the same way for 25 seconds. Escape and the arrow keys were taken, and a step back to a held
  image showed. After the server answered, the last image asked for showed.
- A message that a restored tab posts for information goes to the message history and not to the status bar, by the
  existing rule for restored tabs. That holds for the message that a folder was listed again, so a user who steps in a
  restored tab sees the list change and no message on the bar.
- In the VM, an image tab that had just opened its folder held one descriptor in uniterm, for the shown image, and none
  for the folder. After a step to a prefetched image it held none. By the code it held two before. This was not measured
  before the change. [The bug on open files](../bugs/20261225-about-a-hundred-viewer-tabs-can-use-up-the-open-file-limit.md)
  stays open for many image tabs.
- Left for M9, which are all reads, and the file facts that come with them:
  - The image decoder's read of the passed file, and uniterm's `fstat` and path lookup on a passed or checked file.
  - A text tab's and a map's reload of its file, a workbook's sheets, the map's read of its file before a save, and the
    data viewer's table load.
  - The read of an image in a program's run folder, and the reads of saved tab files.
  - The looks by path that the data viewer and other viewers make of a file that they have read.

### M9: Viewers' reads take turns for each drive

**Status:** DONE

- With reads stuck on a dead drive, a viewer opens a file from another drive at once.
- No viewer's read runs on Swift's shared threads.
- A waiting read that is cancelled, or whose tab closes, leaves the line at once. A running one keeps its place until
  its call returns, so closing and opening tabs on a dead drive never passes the limit.
- A saved tab file's read takes its turn here too.
- Whether uniterm quits with a read stuck on a frozen SMB share is recorded.

**As built:**

- M9 is built in six parts. The first builds the limit: the queue that gives reads their turns. No viewer reads through
  it yet, so a user sees no change, and no check above is met for a viewer.
- A file's drive comes from the device number of its open file, matched with the first half of each mounted volume's
  identifier. In a macOS 26.6.2 VM the two were equal on NFS, SMB, APFS, HFS+, ExFAT, and FAT. Only the mount point
  `/` reports another number, the data volume's, as it also does on macOS 27.0. Both volumes are the startup disk.
- In the same VM, each mount of an NFS export took a new device number. An APFS disk image attached again took its old
  number, so such a mount shares the places of reads still stuck on it.
- In the VM, with the server frozen, `fstat` of an open file blocked on NFS, mounted hard, and on SMB. The last `close`
  of a descriptor blocked on SMB and not on NFS. `F_GETPATH` blocked on neither. Each was tried once on each mount, on
  a file opened a few seconds before, or 75 seconds before on a second NFS mount with its attribute cache on.
- So a reader uses the facts that the helper read as it opened the file. A checked file now carries them. A passed file
  already closes on a queue that only closes use.
- Reading a driver's package is not a viewer's read and stays outside M9.
  [Reading a driver's package on a dead drive holds one of Swift's shared
  threads](../bugs/20261227-reading-a-driver-package-on-a-dead-drive-holds-a-shared-thread.md) is filed.
- The second part moves saved tab files, PDFs, Markdown text, RTF and Word files, and the page index of a program's PDF
  to the queue. A later read asks a helper to open the file. Tables, maps, and images still read as before.
- The page index also asks what kind of file it was passed inside the drive's turn, so the host no longer calls `fstat`
  on the main thread.
- The third part moves every table read to the queue, and the app-wide limit of four table loads is gone. Maps and
  images still read as before.
- A memory warning or a released lease already ended a load at its next full page. A cancel now stops it at its next
  chunk, asked of the read's turn, since no task runs the read.
- Measured with an optimized build in the test VM, on its local disk: a 200 MB CSV file of 6.9 million rows loaded in
  0.8 s. With three such loads running, a small table opened after them showed after 0.84 to 0.91 s, when the first of
  the three ended. It would have said what it waits for after half a second. A larger file or a slower drive lengthens
  that wait in proportion.
- Try Again in the data viewer keeps the sort, the filter, and the sheet the user has at that moment. A sheet the
  user just picked starts with no sort and no filter.
- A resumed load that cannot check its file keeps its rows, says why in a line above them, and offers Try Again and
  Reload. They read again in place. The line uses a bar that the image viewer had, now shared as `NoticeBar`.
- The helper says whether a handed-over file is still at its path. It is asked once the load has its place, beside the
  read, so a file replaced while the load waits is noticed and no rows wait for the answer. The notice may come after
  the rows. No answer says nothing, and a newer read or a closed tab drops it.
- A read stuck on a drive lets go of the pages it had parsed when its load is cancelled. It keeps the page being
  filled and the chunk being parsed, and a workbook keeps its shared strings. Nothing is counted for any of this, so a
  dead drive cannot use up other loads' memory.
- The fourth part moves every read of a map's file to the queue: the load, the read before a save, and the disk checks.
  Images still read as before.
- A read of the file answers with its bytes, missing, unreadable, could not be checked, or withdrawn. Only the file
  system's own refusal counts as missing or unreadable.
- A check that could not be done shows nothing by itself. Reload stays available while one is owed.
- A save over a named pipe waited for a writer and never ended. A save now reads only a regular file.
  [The bug](../bugs/20261226-a-save-over-a-named-pipe-never-ends.md) is fixed.
- A refused save, and a Reload that still could not check the file, show in a `NoticeBar` above the map with Try Again.
  A reload that could not check its file leaves the map as saved as it was, and the check stays owed.
- A Save As that succeeds ends any save of the old file that is still under way. A later Save joined it and wrote
  nothing.
- Up to four files for each drive may hold their bytes while they wait for the decode gate. That is accepted.
- The fifth part moves every read of an image's contents to the queue: a shown image, a step, a slideshow, a reload,
  a prefetch, a Markdown page's images, and a run folder's images. An image on the startup disk takes no turn, since
  uniterm reads nothing of it and the decoder gets the file itself. A file there that a sync service has not
  downloaded can still make the decoder wait for the download.
- An image of another drive is copied to this Mac before the decoder gets it, up to 1 GiB, where the disk has room
  for the copy. It is read whole before
  anything shows, and takes local disk space of its size for as long as the decoder or the tab holds it. A prefetched
  neighbor takes its size too. Before this part the decoder mapped the file on the drive. The cost on a network drive
  was not measured. On a mounted disk image in a VM, in a debug build, three rounds each: the first picture of a
  201 MB uncompressed file took 0.55 to 0.66 seconds before this part and 0.18 to 0.24 after it. Ten steps through
  50 MB files, each taken as soon as the last showed, took 1.49 to 1.62 seconds before and 0.58 to 0.62 after.
- The copies that one uniterm makes, however many at once, never leave less than 10 GB free on the disk. Each counts
  what it has yet to write before it writes it. The free space is read from the copy's own file, before the
  first byte and again every 16 MiB, so no call is made on the user's drive. A file whose copy would leave less opens
  without one, and so does one whose copy reaches that point part way, whose bytes are given back first. The decoder
  then gets the file itself, as for a file on the startup disk, and can wait on its drive. The size limit still holds.
  The drive's place is held while the file is checked and copied, and not while the decoder reads it. It cannot be: the
  helper keeps an image's source for as long as it shows, so four shown images would hold all the places of a drive.
  A document, a Markdown page's images, and the PDF page index are handed over the same way. A launch removes the
  copies' names that an ended uniterm left. A copy being made holds a lock from its creation, so another running
  uniterm's stays.
- A limit of that handover: a pane's images share one helper. On a disk with no room for a copy, a file of a drive
  that stopped answering can hold that helper. An image that is healthy, or already on screen, can then be reported as
  one that "took longer to decode than uniterm allows". Nothing is built for this.
- A step onto a prefetched neighbor whose copy has started waits for that copy. One whose prefetch still waits for its
  turn withdraws it and asks again. A dropped prefetch ends its copy. A step back to a cached image holds no file in
  uniterm. The helper still holds its source, so a zoom past fit there copies nothing.
- A stopped slideshow takes back the slide it was opening. A step taken back, a closed tab, and a new source do the
  same.
- An open that waits or gives up now names the drive where uniterm knows it. The name is the last name of the mount
  point, with the middle cut from one over 40 characters. A lookup's failure names the drive that did not answer. So
  does a read or a copy in a drive's turn that fails with one of the errors the lookups take for a silent drive.
- A drive behind a link is known once a lookup or a read has reached it. A viewer draws its opening words and its
  status line once more after half a second. The banner of a program's open follows the step the open is on. The view
  that waits for a folder asks again after half a second and then at doubling waits, four times, and when it comes into
  sight. Telling it from the pool instead was more than a small change.
- Shortfalls remain. A lookup that first reaches the drive after that half second leaves a viewer's words as they were.
  A user's open in the banner is named once, as its row appears. Until a link has been followed, the words name the
  drive of the path as written, which for a link from one share into another is the link's drive.
- The sixth part ran the app in a VM against a frozen NFS server and a frozen SMB server, with every packet dropped and
  with only reads held back. Both servers were on loopback. The SMB server was impacket's, except where a line says
  Apple's. The runs and their times are in [the report](../reports/20261224-uterm-089-m1-m9-lookup-helper.md).
- With a drive's 4 places filled, a sample showed only that drive's threads in a read on the share, and neither a shared
  thread nor the main thread. SMB runs sometimes showed one more thread closing a lookup. A file of each type on the
  startup disk opened in 0.1 to 0.3 seconds. A first Markdown view took 1.2 to 1.7 seconds, the same as before M9, since
  WebKit starts for it. 20 tabs opened and closed on the frozen share left 4 threads blocked.
- A reload, a save, a Revert, or a Try Again that keeps the content on screen showed nothing while it waited. It now says
  which drive it waits for, after half a second.
- A table, a workbook, and a map have no Reload that is on while their file is unchanged and was read, so nothing waits
  there. Try Again reads a failed table again, and Revert reads an edited map again.
- With one read stuck on a frozen SMB share, Cmd-Q closed the windows and the process did not end until the server
  answered or the share was disconnected. uniterm could not be started again meanwhile. macOS's Disconnect All ended
  it. Nothing saved was lost. On NFS it quit in under half a second. A stuck lookup helper alone held nothing but
  itself. [The bug](../bugs/20261228-uniterm-cannot-finish-quitting-while-a-read-is-stuck-on-smb.md) is filed.
- A 200 MB image opened in 1.18 to 1.26 seconds from the healthy NFS share and 1.71 to 1.98 seconds from the SMB one.
  Before the image part it took 0.88 to 0.91 and 1.51 to 1.70 seconds, three rounds each.
- A map save on Apple's SMB server wrote every byte of a file the user could write. It was refused for another user's
  file of mode 644 in a writable folder, as before this work.
  [The bug](../bugs/20261228-a-save-is-refused-for-a-file-the-user-cannot-write-in-a-writable-folder.md) is filed.
- Shortfalls of the runs. After a short drop of the SMB server, 4 reads were still stuck about 10 seconds after it
  answered again, and the first new open said that the drive was not answering. A later open worked. A restore while
  reads were stuck was not run. Real servers and hardware are M10's.
- A review changed when the words end. A map's save holds one wait from its read to its write, ends it while it asks
  the user, and ends it when the save is stopped, replaced by a Save As, or left by a closed tab. A Save As now says it
  waits while the chosen name is looked at. The words of a text reload and of a map's Revert end once the file is read.
  Those of the data viewer's Try Again did not change: it reads and parses the file in one pass.

### M10: The user's check

**Status:** NOT STARTED

- With a real NAS on macOS 27, unplugged, the time that a stuck call lasts and what SIGKILL does are recorded.
- On a Mac with System Integrity Protection on, and under the sandbox profile that the helper ships under, a lookup in
  Desktop, Documents, or Downloads prompts under uniterm's name, or uses the access that uniterm already has. A helper
  stuck behind that prompt is ended, or the finding is recorded. When folder permissions fail under the profile, the
  helper ships without it.

## Decision Log

- 2026-12-24: Created from the idea "File explorer: run folder calls in a helper process" and its probes.
- 2026-12-24: The user chose the scope, every folder and file lookup. It is wider than the idea, which covered the
  explorer only.
- 2026-12-24: The user chose that a stuck helper ends when nobody is waiting, with no time limit.
- 2026-12-25: The user kept the helper over limits for each drive inside uniterm, with the probe times for calls that
  end by themselves in view. Those limits would leave the stuck calls in uniterm.
- 2026-12-25: The user settled three questions. Each drive has its own helper, and a link is looked up by the helper of
  the drive it leads to. A pane waits on a drive while one of its lookups is pending. At most one ended helper remains
  for each drive, and a request with no pane is then refused.
- 2026-12-25: The user settled four more questions. Panes recover by themselves when a helper goes away. A lookup that
  could not be done says so, and a terminal never starts in the home folder for it.
- 2026-12-25 (addition): a listing shows its rows at once, and a link takes its kind when its drive answers. The
  explorer waits for each link today, with or without a helper.
- 2026-12-25 (addition): a file open that waits shows a notice with Cancel. Today it shows nothing.
- 2026-12-25: The user settled four more questions. The helper passes an opened file to uniterm already open. The helper
  only looks things up, under a read-only sandbox when M1 shows that one works. uniterm checks each step of a path that
  a read scope limits. Viewers' watches, bookmark lookups, and folder listings move to the helper.
- 2026-12-25 (addition): viewers' reads move to a queue of their own, with a limit for each drive.
- 2026-12-25: The user chose that uniterm says nothing about a helper that remains after it quits.
- 2026-12-25 (override pending): a critique of the settled design found that "A stuck helper ends when nobody is
  waiting" does not say what stuck means, and that setting watches up again at once undoes "A pane waits on a drive
  while one of its lookups is pending". Each decision carries a pending override.
- 2026-12-25: Pending override answered by the user, on "A stuck helper ends when nobody is waiting". The text said
  "uniterm ends a stuck helper once the last pane waiting on that drive closes or moves away." The user chose the
  override: a helper is stuck when a withdrawn lookup has not returned after a short stated wait, and a helper with no
  work keeps running.
- 2026-12-25: Pending override answered by the user, on "Panes recover by themselves when a helper goes away". The text
  said uniterm "sets up each folder watch again, and lists those folders again" whenever a helper goes away. The user
  chose the override: after uniterm ends a helper on purpose, a pane sets its watch up again when it is next focused or
  asks for something. After a crash it does so at once.
- 2026-12-25 (run best guess, addition): each drive's helper keeps places for a terminal's folder check, so listings,
  drag checks, and opens on that drive cannot take them all. It stands in for the separate resolver the explorer has
  today. "ADR Deviations" and M2 carry it.
- 2026-12-25: After the same critique, "ADR Deviations" gained entries for ADR-05 P4 and ADR-07, Risks gained three
  entries, and the milestones gained checks for promises that had none. Clicked terminal paths, saved tab files, read
  scopes, and launch folders are named in M6, M7, and M9, since the settled scope covers them.
- 2026-12-25: The user accepted the proposal, with the places kept for a terminal's folder check in each drive's
  helper.
- 2026-12-24: Scheduled as UTERM-089 M1-M9 in queue.md.
- 2026-12-24: The user confirmed that the local disk is never held back, even if a helper stuck behind a permission
  prompt cannot be ended, and accepted that stuck helpers may pile up there.
- 2026-12-24 (run best guess): M1's last check, "With a real NAS on macOS 27, unplugged, the time that a stuck call
  lasts and what SIGKILL does are recorded", moved unchanged to a new M10, since it needs a person with the hardware.
  M10 has its own queue row after M1-M9, as the user's own check.
- 2026-12-24 (run best guess): M1's check said "A lookup in Desktop, Documents, or Downloads prompts under uniterm's
  name, or uses the access that uniterm already has. A helper stuck behind that prompt is ended, or the finding is
  recorded." The test VM has System Integrity Protection off and raised no folder prompt. M1 now checks which process
  macOS holds responsible, and the check with a real prompt moved to M10.
- 2026-12-25 (run best guess, override pending): on "The helper only looks things up, under a read-only sandbox if one
  works", the run recommends shipping under the profile with folder permissions under it unproven, until M10 proves
  them. The decision's text is unchanged.
- 2026-12-25 (run best guess): M10's permission check now runs under the profile the helper ships under, and says that
  the helper ships without the profile when permissions fail under it. It said neither before.

- 2026-12-25 (run best guess, correctness fix): on "A stuck helper ends when nobody is waiting", the helper of a drive
  that is no longer mounted is ended once it is idle. The decision's text is unchanged.
- 2026-12-25 (run best guess, override pending): on "Panes recover by themselves when a helper goes away", the run
  recommends failing a lookup after 8 crashes it was never alone for, since one that crashes its helper very slowly
  beside another lookup would otherwise go round without end. The decision's text is unchanged.
- 2026-12-25: "ADR Deviations" said of a crash of uniterm that "nothing sends the kill, so a stuck helper on any drive
  may stay until its call returns. M2 tests whether it does." M2's VM check showed that a helper stuck on NFS exits by
  itself, and one stuck on SMB stays until the server answers.
- 2026-12-25 (run best guess): M3's check said "A folder's entries and its real path come from one open folder, in one
  reply." One open folder is now answered in several messages, since a listing also arrives in batches, and its watch
  has to be set up between the real path and the first entry.
- 2026-12-25 (run best guess): a mount point shows no modified time, since reading one asks the server mounted there.
- 2026-12-25 (run best guess): opening a link whose kind is not known yet is refused with a message. It may lead to a
  folder, which would open in a tab, or to a file, which would open in another pane.
- 2026-12-25 (run best guess, addition): the File Explorer has a Reload Folder command on Cmd-R, the menu form of Try
  Again that the interface guidelines ask for. The browser and the text viewer use Cmd-R for the same action, and no
  command uses it for another.
- 2026-12-25 (run best guess, addition): `docs/interface-guidelines.md` gained a rule that binds every applet. A view
  whose folder or file could not be checked says why and offers Try Again, whose action is also a Reload command in the
  View menu. The user has not ruled on it.
- 2026-12-25 (run best guess): the explorer's directory resolver is removed now, and the terminal's stays until M7.
- 2026-12-25 (run best guess): the permission hint names no System Settings switch when its lookups cannot be done, or
  take more than a second.
- 2026-12-25 (run best guess): a listing read again after a crash is shown once it holds more rows than the pane shows,
  or is complete, so the rows on screen do not shrink and grow back.
- 2026-12-25: M3's listing cost, medians of repeated listings in a debug build in the VM, in milliseconds, before and
  after the change.

  | Folder | First rows | Listing end | Link kinds known | Longest main thread gap |
  |---|---|---|---|---|
  | 50,000 files | 2.0, 2.8 | 241.8, 184.1 | 241.8, 185.0 | 3.3, 2.9 |
  | 45,000 files and 5,000 folders | 2.7, 3.4 | 309.5, 191.1 | 309.5, 192.0 | 4.1, 3.4 |
  | 1,000 links | 11.0, 17.5 | 22.0, 33.4 | 22.0, 108.3 | 7.1, 5.7 |
  | 20 entries | 0.2, 0.4 | 0.2, 0.4 | 0.2, 0.4 | 0.2, 0.4 |
- 2026-12-25: A review of M3 found two costs of links that the table does not show. Medians in the VM, before and after
  the fix. In a pane listing 40,000 files and 10,000 links, the first rows came after 19.4 and 18.8 milliseconds, and
  every kind was placed after 1,086 and 1,064. The longest main thread gap was 14.0 and 12.3 milliseconds, at most 24.0
  and 14.7, and 5.5 and 5.3 on a refresh. Placing the links among 50,000 rows took 1 to 3 milliseconds by a probe, and
  is now done off the main thread. Leaving a folder with 10,000 lookups waiting held the main thread for 266.8 and 4.3
  milliseconds.
- 2026-12-25 (run best guess): "ADR Deviations" gained an entry for ADR-05 P4, on a call that a closed pane leaves stuck
  in a helper that another lookup still waits on.
- 2026-12-25: ADR candidate (cuts across the system): uniterm concludes nothing from a question it could not answer,
  not that a thing is gone, allowed, or refused, and it substitutes no default. Two points are open. One is the user's
  own explicit answer, such as Allow for This Run on an unchecked folder. The other is a bookmark into a folder without
  permission, which still reads as "not there". Undecided. Found in UTERM-089 M3.
- 2026-12-25 (run best guess): a focused pane waits out 60 seconds since it last recovered by itself, so a drive that
  sticks each time cannot end and start helpers in a tight loop. The recovery is delayed, never dropped. It runs only if
  the pane is still focused then. M4's check says such a pane "watches again at once". The check's text stands, and the
  As built block says where the build differs.
- 2026-12-25 (run best guess): "leaving the pane that holds it" means the pane losing the keyboard, or its window
  ceasing to be key. Only a listing that recovers a lost watch is withdrawn then. A listing the user asked for stays.
- 2026-12-25 (run best guess, override pending): on "Panes recover by themselves when a helper goes away", a first crash
  sets every watch up again at once. A watch with a second crash, with less than 10 seconds of running between the two,
  is set up in a turn of its own, as lookups are sent again. A watch is given up when its helper ends with it alone on
  it, and that is its second or later crash without 10 seconds of running in between. It is also given up after 8
  crashes that no lookup explains. The focused pane also sets its watch up again by itself after uniterm ends a helper.
  The decision's text is unchanged.
- 2026-12-25 (run best guess): the count of 8 is forgotten when the user asks for the folder, or once the watch has run
  for 10 minutes without a crash. 10 seconds of running forgets only the crashes counted toward a turn. Without the 10
  minutes, unrelated crashes days apart would give a healthy watch up. A watch that crashes less often than that costs
  at most one helper each 10 minutes.
- 2026-12-25 (run best guess): while watches take turns, what a user asked for goes ahead of the next turn, and the turn
  waits for it for half a second at most. It so stays alone when it ends its helper. A watch that is being set up again
  by itself does not go ahead, since one more watch in the helper would keep the bad one from being found.
- 2026-12-25 (run best guess): M4's last two checks on crashes say nothing of a watch that crashes slowly. "Fails alone"
  holds only when the watch ends its helper within about 8 seconds of its setup. A crash during a turn is not laid to
  that turn's watch, since a slower crasher would then take a healthy watch's name. The checks' text stands.
- 2026-12-25 (run best guess): a crash beside a watch is laid to no lookup, since the watch can have ended the helper.
  So that a lookup that does end it is still found, no new watch is set up beside a lookup sent again for up to 8
  seconds, the longest wait between two sends. Without it, watches set up again at once would be beside every retry. A
  healthy lookup had failed at its second crash, when it was slower than half a second and a bad watch ran beside it.
- 2026-12-25 (run best guess): a running watch does not keep its drive's helper from being ended as stuck, and it does
  not count as a pane waiting on the drive.
- 2026-12-25 (run best guess): a watch and its listing are one request. The helper watches the folder it opened before
  it reads a name, and replies whether it watches. The message version is 4.
- 2026-12-25 (run best guess): a drive is told apart by its mount, not its path, so a share mounted again at the same
  path gets a fresh helper and watch.
- 2026-12-25 (run best guess, correctness fix): on "A stuck helper ends when nobody is waiting", a watch of a drive that
  is no longer mounted is lost, and the drive's helper is ended, once a lookup next finds the drive gone. M3 ended such
  a helper only when it held no watch. The decision's text is unchanged.
- 2026-12-25 (run best guess): "Impacts" said the UTERM-087 entries "get narrower". After M4 each is narrower in one way
  and wider in another. "ADR Deviations" gained entries for ADR-05 P4, on the end of a watch in a helper, and ADR-07 P1,
  on a watch that ends its helper.
- 2026-12-25: Pending override answered by the user, on "The helper only looks things up, under a read-only sandbox if
  one works". The profile stays on until tests show that it breaks a lookup, and M10 tests folder permissions. The text
  said that the helper runs under the profile "when M1 shows that folder permissions and file-type lookups still work
  under it", and ships without it otherwise. The test VM never asked for a permission, so M1 could not show it.
- 2026-12-25: Pending override answered by the user, on "Panes recover by themselves when a helper goes away". Retries
  have an upper limit, so a lookup fails after 8 crashes even when it may have done no harm. The text set no limit. The
  override on folder watches still waits for an answer.
- 2026-12-25 (addition): the user recommended an exponential wait between retries, and the decision now says so. After
  M4 a new helper starts at once after a crash. Only the time that a lookup sent again has the helper to itself doubles.
- 2026-12-25 (run best guess): M6 gained the check on the wait, since M2 and M4 are finished. It lands before the rest
  of M6, in a commit of its own.
- 2026-12-25 (run best guess): the wait's numbers, for each drive. The first crash has no wait. The second waits 0.5
  seconds, and each further crash in a row doubles that, up to 8 seconds. The count starts again once a helper has run for
  10 seconds without a crash. There is no random part, since uniterm is the only client.
- 2026-12-25 (run best guess): a drag check is one message with the folder and its names, and only links and mount
  points are looked up on their own. A lookup for each of 500 files would take every place of a drive.
- 2026-12-25 (run best guess): drag checks share the 4 places of a drive's background calls, and a stuck check counts
  until its helper has answered or gone. A fifth stuck drag is refused at once, so it never waits in a queue past its
  half second.
- 2026-12-25 (run best guess): a drag check is sent while lookups are sent again after a crash, and ahead of a watch's
  turn. A drag has half a second, and a turn can take longer. A crash with a drag check beside another call is laid to
  neither, so finding a watch that ends its helper can take one crash more.
- 2026-12-25 (run best guess): an input or output error, a stale file handle, and any other failure that says nothing
  about the file now refuse a drag that started before. The popover says what happened. A file that is gone or refused
  still counts as answered.
- 2026-12-25 (run best guess): a drag that runs out of time withdraws its lookups, and a repeat drag looks again. It
  does not join the check still out, as it did before.
- 2026-12-25 (run best guess): the check "A drag waits no longer than it does today" is not fully met, and its words
  stay. The half-second limit is unchanged. A healthy drag of many links takes longer than it did: measured with links
  to a sibling, to absolute targets 12 names deep, and to such targets through a link.
- 2026-12-25 (run best guess, override pending): a link's target goes whole to the helper of the drive that holds it,
  against "A link is resolved one step at a time". One step for each name made 500 links to targets 12 names deep take
  about 320 milliseconds, and past 500 with every core busy in 17 of 100 drags. A target that passes through a mount
  inside another is still stepped, so no helper reaches a drive through another's. A later lookup limited by a read
  scope must still go a step at a time.
- 2026-12-25 (run best guess): a name a drag check cannot look at gets a reply of its own, so the popover names the row
  and not the folder. A refusal for it is worded as a pane words the same failure.
- 2026-12-25 (run best guess): a refused drag has no Try Again button. The user drags again, and the interface rule on
  Try Again is for a view that could not be checked.
- 2026-12-25 (run best guess): "Impacts" said that M5 "is planned to change the entry on stuck drag checks". It now says
  which texts of UTERM-087 M5 changed.
- 2026-12-25 (run best guess): a path under an automount is stepped until the table lists its share, whether it came
  from a link or not. Sent whole, it would take the automount's helper into the share, and a share that does not answer
  would hold up other lookups there.
- 2026-12-25 (run best guess): a target whose path goes through another link still costs more lookups the deeper that
  link is. M6 fixes it and not M5, since M6 changes the helper's messages and its scoped opens need the same walk. M6
  gained a check for it.
- 2026-12-25 (run best guess): a drag is refused during a wait for a new helper, also a drag that was out when the wait
  began. Every wait is at least the half second a drag may take, so keeping the drag would hold the main thread for
  nothing. After a first crash, which has no wait, drags are sent again as before.
- 2026-12-25 (run best guess): the user's own Reload Folder and Try Again end the wait in force and keep the count. The
  project's rule in `CLAUDE.md` says that a user's own Try Again starts at once. A focus does not end the wait, since
  nobody asked for anything.
- 2026-12-25 (run best guess): the local disk waits as every drive does. The wait is set for each drive. The user's
  decision that the local disk is never held back is about ended helpers that have not exited.
- 2026-12-25: Pending override answered by the user, on "Each drive has its own helper, and a link is looked up by the
  drive it leads to". A link's target goes whole to the drive that holds it. The text said "A link is resolved one step
  at a time, and each step goes to the helper of the volume it leads to."
- 2026-12-25: Pending override answered by the user, on M5's first check. It said "A drag waits no longer than it does
  today." The user accepted that a healthy drag of many links takes longer. A drag of 500 links takes about 55
  milliseconds. M6 still has the check on a target whose path goes through another link.
- 2026-12-25 (run best guess): the helper answers an open of a folder with its facts alone, and does not open what
  its look finds to be a FIFO, a socket, or a device. Opening one can wait or act on the device. A folder that turns
  into a regular file between the look and the open is refused, to be asked again. A regular file that turns into a
  folder is answered as a folder.
- 2026-12-25 (run best guess): a folder is opened for search. An open for events only asks the right to read, so a
  folder that may only be searched had no real path.
- 2026-12-25 (run best guess): a passed file is checked on a queue for its drive. On the thread that reads replies, a
  check that hung kept uniterm from learning that an ended helper had exited, so no new helper started for that drive.
  Checking at the first read instead would let a viewer meet a wrong file, and would not end the connection.
- 2026-12-25 (run best guess): a passed file is matched to its reply by kind, drive, and inode. A match on size or dates
  would refuse a file that is being written.
- 2026-12-25 (run best guess): passed files close on one queue for each drive. A single queue would let one dead drive
  keep every other drive's files open, and a thread for each file would let it hold threads without bound.
- 2026-12-25 (run best guess): any request that names a path and fails for a link says where that link is, and not only
  an open. The pool follows links for every kind of lookup.
- 2026-12-25 (run best guess): a lookup that follows no link treats every name of the path it was given as approved. A
  link's place is always within that path, so finding it looks at nothing unapproved. `..` would take a name lexically
  past one that nothing looked at, and the system follows links while it resolves a bookmark, so both are refused.
- 2026-12-25 (run best guess): files that answer within half a second open in the order asked, and later ones in the
  order they answer. Holding later files for a stuck one would let one dead drive delay a healthy file.
- 2026-12-25 (run best guess): the question about a large batch counts the files still being looked at. Asking again as
  each answers would ask many times for one open.
- 2026-12-25 (run best guess): a late file takes the focus only when the user did nothing since asking. Taking it from
  someone typing would send their keys to another pane.
- 2026-12-25 (run best guess): a window has one banner with one Cancel, however many files wait. It has space of its own
  above the panes. A first choice laid it over them, to avoid resizing a terminal twice. Review showed that it then hid
  a fresh terminal's prompt, tab bars, and a pane's own banner with its buttons for as long as a drive was dead. Hiding
  a prompt or a button is worse than a resize, which any change to the window's size causes.
- 2026-12-25 (run best guess): a late file that may not take the focus joins a pane as a tab that is not selected. A
  selected one would replace what the user looks at or types in.
- 2026-12-25 (run best guess): a late Open With waits in the banner for a user who moved on. A sheet would come up over
  their typing, and Return would answer it.
- 2026-12-25 (run best guess): one rule decides that the user moved on, for a late file and for one that had to be
  read: a key press, or another pane, field, or window. A read has no time limit, and Return would answer a sheet.
- 2026-12-25 (run best guess): a window too short for the banner grows while it shows. Laying the banner over the panes
  would hide a prompt, and leaving the window would cut off the last pane.
- 2026-12-25 (run best guess): a grown window the user only moved gets its height back where it is. Keeping it tall
  would leave a change the user did not make, and the old frame would undo their move.
- 2026-12-25 (run best guess): a window opened behind the key one is named in the key window's status bar. Nothing else
  shows that it opened.
- 2026-12-25 (run best guess): a file whose window closed goes where an open made then would go, or into a new window
  for a program's `open-file`. Dropping it would lose an open the user asked for.
- 2026-12-25 (run best guess): with no window, one opens with a launcher to hold the banner. The launcher goes when the
  file's pane lands, and the window goes when its files are canceled or dismissed. Either stays once the user typed in
  the launcher or moved or resized the window.
- 2026-12-25 (run best guess): a file that may not be read is routed by the facts of its path, so its viewer says why,
  as before the helper.
- 2026-12-25 (run best guess): routing lets the helper's open file go at once. No viewer reads it yet, and keeping it
  would hold a descriptor for each file of a batch.
- 2026-12-25 (run best guess): at most 32 checks of passed files wait for a drive, and a file past that is let go
  unchecked. With no limit, each file that waits behind a hung check holds a descriptor.
- 2026-12-25 (run best guess): the viewers now read the helper's open file, which replaces the entry above on letting
  it go at once. A batch holds at most 64 such files, well under the limit of 256, which panes, watches, and helpers
  share. A file past that is looked at again at its turn. Holding every file would run out of descriptors, and reading
  the path would show a file nobody checked.
- 2026-12-25 (run best guess): only a viewer's first read takes the checked file. Later reads go by path until M8 and
  M9 move them, so each viewer compares or says what it can when the path holds another file.
- 2026-12-25 (run best guess): an open from inside a pane waits in the window's banner, not in a notice of the pane. The
  file has no tab yet, and one banner keeps one Cancel for every waiting file of the window.
- 2026-12-25 (run best guess): a file from inside a pane that could not be checked gets no tab. The banner keeps it
  with Try Again, as for a routed file.
- 2026-12-25 (run best guess): a pane closed while its file waited takes nothing. Opening the file somewhere else would
  put up a pane the user did not ask for. Try Again is a fresh request, so it does open the file.
- 2026-12-26 (run best guess): the second look of a text, table, or map file runs before the viewer's load queue. A
  file it opens is kept only within the limit of 64, so a file past it is looked at once more at its turn. Holding it
  anyway would open a file for every waiting tab of a large batch.
- 2026-12-26 (run best guess): a viewer that could not look at its file again offers Try Again on its pane, and Reload
  in the View menu is the same action. In the data and map viewers Reload is on only then. A general Reload there was
  not asked for.
- 2026-12-26 (run best guess): a script's `reload` asks again for a file that could not be checked, and keeps to the
  wait before a new helper, as does a retry uniterm makes on its own. Only a user skips the wait, so a script cannot
  start helpers on a drive that crashes them as fast as it asks.
- 2026-12-26 (run best guess): a walk past a caller's limit is answered "could not be checked", not as a path outside the
  scope. The path may be inside it, so the other answer would be false.
- 2026-12-26 (run best guess): an `open-file` call that waits has Cancel in the banner and no Try Again. The program
  gets the error and can ask again.
- 2026-12-26 (run best guess): a window set with no scoped opener refuses every scoped open, so a missing wire cannot
  open a path without the helper.
- 2026-12-26 (run best guess): a folder that a scoped open ends on is passed open by a second open message, since a
  command that lists its images needs the folder the check judged. Every other folder is answered with no descriptor.
- 2026-12-26 (run best guess): a volume whose case rule the helper cannot read counts as telling case apart, which
  covers less.
- 2026-12-26 (run best guess): a scoped open asks first about the scope folders under which the path is written, and
  about the others only when that does not allow it. A dead drive that holds one folder then delays no path under
  another.
- 2026-12-26 (run best guess): the question after an Open With choice counts the user as moved on from the choice, not
  from the menu command, since the choice is their latest word on the open.
- 2026-12-26 (run best guess): a tab that closes withdraws the look of a path clicked in it, and nothing opens.
- 2026-12-26 (run best guess): an exec driver's waiting lookups are cancelled when its authority or its pane ends.

- 2026-12-26 (run best guess): the check "parks no thread" is not met for a clicked path past its lookup, since the
  viewer's own read and looks can park one until M8 and M9. The check's text stands as accepted. The user has not ruled
  on this.
- 2026-12-26 (run best guess): the home folder is looked up, by a helper, to know what the protected places cover, also
  when it lies outside a read scope. The check "A name outside a read scope is never looked up" stands as accepted, and
  is not met for that one folder. The user has not ruled on this.
- 2026-12-26 (run best guess): a command that names a path waits in the banner with Cancel, as a program's open does,
  since its walk can wait on a drive.
- 2026-12-26 (run best guess): a program's question that comes after the user moved on waits in the banner, and the call
  waits for the answer. Refusing the call and opening later would check the program's authority at a time it no longer
  asks.
- 2026-12-26 (run best guess): the directory resolver takes its lookup as a closure and does not depend on the helper
  pool, as the file looker does.
- 2026-12-26 (run best guess): a terminal whose folder could not be checked offers Try Again and Start in Home Folder,
  and Reload Folder on Cmd-R while it does. It also checks again when it gains the keyboard. That check is automatic, so
  it keeps to the wait before a new helper.
- 2026-12-26 (run best guess): a check that uniterm makes by itself starts a shell only in a folder of the order that
  answers as a folder. When none does, the view stays, says that the folder is gone, and keeps its buttons. Home is for
  the user to ask for, by Try Again or Start in Home Folder.
- 2026-12-26 (run best guess): the keyboard also moves when a tab or a pane opens or closes, by a program too. So the
  checks a tab makes by itself are spaced by waits of 1, 2, 4, and then 8 seconds, and Try Again starts them over. They
  have no limit on their tries under "Retries" in `CLAUDE.md`, since each is one lookup, one runs at a time, at most one
  in each wait, and they end with the tab.
- 2026-12-26 (run best guess): a picked or dropped file that could not be checked for its start folder is not opened. A
  pane with tabs adds none and says why in the status bar. A pane that replaces its source keeps it, with the banner of
  a failed load. Opening it in a guessed folder was the other choice.
- 2026-12-26 (run best guess): a reopened tab whose folder could not be checked comes back waiting, with its output.
  Going on to an older closed tab would reopen something the user did not ask for.
- 2026-12-26 (run best guess): a script that names a folder which could not be checked gets `failed`, and `bad-argument`
  stays for what is not a folder. No version changes.
- 2026-12-26 (run best guess): a panel whose folder could not be checked opens in the home folder at once, with the
  reason. Waiting out the 2 seconds would gain nothing.
- 2026-12-26 (run best guess): the folder checks of Save Screenshot and Save Tabs move in M7, not in a bug. The
  proposal's scope covers every folder lookup, and both could freeze uniterm. Save Screenshot falls back to the Desktop
  folder, which is where it saved before when its folder was gone.
- 2026-12-26 (run best guess): a program's `save-tabs` answers once the panel's folder is looked up, so its command is
  marked as one that may wait, and it needs no read grant for the reply. The lookup is withdrawn when the save ends.
- 2026-12-26 (run best guess): amended "Impacts". The entry for UTERM-050 said "the directory check moves out of the
  app's process. What the user sees does not change." A folder that could not be checked now has its own view, which the
  user settled by "A lookup that could not be done says so, and nothing guesses".
- 2026-12-26 (run best guess): UTERM-050 gets a dated correction, since the order of folders now stops at one that could
  not be checked.
- 2026-12-26 (run best guess): a driver's read request that needs a folder which could not be checked is refused with
  `failed`, and the driver may ask again. Nothing is granted or remembered. A guess there can widen access.
- 2026-12-26 (run best guess): a startup review with a folder that could not be checked still shows its sheet, names the
  folder, and offers no remembered choice. A dead drive does not block a run, and a stored approval rests only on known
  folders.
- 2026-12-26 (run best guess): while the home folder could not be checked, no remembered approval covers an input
  folder, and none is saved. uniterm asks instead of missing a protected place.
- 2026-12-26 (run best guess): a launch folder is checked before the prompt and again just before the start. The first
  check makes the prompt name a folder that answers. The second narrows the time in which a dead drive can freeze the
  start.
- 2026-12-26 (run best guess): a package that lists a folder which could not be checked is still asked about, with no
  trust choices, and the prompt names the folder. A package's start folder that could not be checked ends the launch,
  since the driver would have to change into it.
- 2026-12-26 (run best guess): the two spellings where the helper's real path differs from `realpath` are accepted. A
  saved approval spelled that way asks again, so no version of saved data changes.

- 2026-12-26 (run best guess): a launch's folder is resolved first, and the prompt, a pane's grant, a controller's
  approval, and the start all use the resolved folder. A grant then cannot move with a link.
- 2026-12-26 (run best guess): a launch whose folder moved or whose approval ended during the start ends, for every
  kind of launch, and Run judges it afresh. A new prompt in the middle of a start the user already allowed could be
  answered without being read.
- 2026-12-26 (run best guess): a check that uniterm makes by itself never starts a program. The pane says "This folder
  answers again" and asks the user to choose Try Again.
- 2026-12-26 (run best guess): a bookmark is asked of the drive of the volume it names, while that volume is mounted
  where it was. A file on a share that was moved away from its stored path then does not tie up the helper of another
  drive.
- 2026-12-26 (run best guess): a file that the helper may not open still answers where its bookmark leads. A failed
  answer would drop the stored bookmark of an unreadable file, and would call a file in a protected Trash missing.
- 2026-12-26 (run best guess): a viewer's lookup asks as a pane's lookup, so it waits for an ended helper and takes no
  place kept for a terminal. A renewal of a bookmark that nobody waits on runs in the background.
- 2026-12-26 (run best guess): a reload of the text viewer is given the stored bookmark and does not follow it. It used
  to be given none, which would have lost the stored bytes when the bookmark could not be checked. A Try Again after a
  first load that could not be checked does follow it.
- 2026-12-26 (run best guess): a Try Again that the user chooses skips the wait before a new helper. No check that a
  viewer makes by itself does.
- 2026-12-26 (run best guess): a viewer renews a stored bookmark after it shows the file, and waits for a new
  bookmark only when it has none. Waiting would let the drive a bookmark names hold back a file on another drive. A new
  bookmark is made on the path's own drive. A quit before the renewal ends saves the old stored bookmark with the
  path, so a later move can follow the older file. That is no worse than before the renewal moved after the file shows.
- 2026-12-26 (run best guess): a bookmark that the system reports as corrupt answers `EILSEQ`, an answer about the
  bookmark. Kept as "could not be checked", it would stay for good and offer a Try Again that cannot work.

- 2026-12-26 (run best guess): a helper keeps one watch for each file name asked, with its own folder descriptor.
  Watches of files in one folder do not share one. A link and its target are two names, which the viewer asks for.
- 2026-12-26 (run best guess): watches of names and of folders follow one set of crash rules, since either kind can end
  the helper and uniterm cannot tell which did.
- 2026-12-26 (run best guess): a watch whose folder is gone is ended and reported, and the caller sets it up again. The
  helper does not poll for a folder, which the in-app watcher does today. The third part retries under "Retries" in
  `CLAUDE.md`.
- 2026-12-26 (run best guess): a name that is there and cannot be opened is looked at again, with waits that double from
  half a second to 5 seconds. The wait goes back to half a second when what is at the name changes. Each look reads the
  mount table and calls `fstatat`, and for a file, a folder, or a link also tries `openat` again. The looks have no
  limit, since they are cheap, the wait is capped, and they end with the watch. Without them a file that is unlocked
  stays unread.
- 2026-12-26 (run best guess): the helper's limit on open files is 10240 at most, the most the system lets a process set
  while its hard limit is unlimited.
- 2026-12-26 (run best guess): a FIFO, a socket, or a device at a watched name is not opened, and is looked at again as
  a name that cannot be opened. A folder there is not told of when its contents change.
- 2026-12-26 (run best guess): a change of an extended attribute or of an access list alone is not told. The system also
  changes attributes of files that nothing else changed, so the change time is not compared.
- 2026-12-26 (run best guess): a name that something is mounted on is never looked at, since even a look asks the
  mounted server.
- 2026-12-26 (run best guess): how a viewer watches is part of what resolves its files, and every resolver has to give
  one. No viewer can so fall back to a watch of its own.
- 2026-12-26 (run best guess): a viewer's watch is set up before the file is looked at. A map that read its file before
  the watch was set up checks it once after. A text tab compares which file it read with the one that is watched.
- 2026-12-26 (run best guess): the first try after a watch is lost because its folder went is at once, so a folder that
  went is said to have taken the file. Later tries double from 0.5 to 5 seconds with no limit, under "Retries" in
  `CLAUDE.md`. A try is cheap, the wait is capped, the tries end with the tab, and nothing else says that a folder came
  back.
- 2026-12-26 (run best guess): a watched path is followed through links as the old watcher followed it, so a viewer
  still hears of the file that its path leads to. The later reads by path follow links too, until M9.
- 2026-12-27 (run best guess): a viewer's watch comes back as the File Explorer's does. Only the tab that the focused
  pane shows recovers by itself, at most once in 60 seconds. Selecting a tab, the keyboard arriving at its pane, and a
  user's own request for the file bring back an ended watch. A tab that reaches the pane without the user choosing it,
  as when a script closes the one before it, gets its watch back too. It resets neither the pace nor the count of
  crashes, which under "Retries" in `CLAUDE.md` only the user's own action does. No script command selects a viewer's
  tab. This extends the Pending override on "Panes recover by themselves when a helper goes away", which the user has not
  answered.
- 2026-12-27 (run best guess): a watch refused with a permission error is given up at once, under "Retries" in
  `CLAUDE.md`. Reload watches again.
- 2026-12-27 (run best guess, correctness fix): a folder that may be searched and not listed is opened for search and
  watched. A file in it can be read, so it can be followed.
- 2026-12-26 (run best guess): a watch that is given up is shown in the status bar of both viewers. A text tab also
  warns and names Reload in the View menu, since its Reload is always there. A map has no Reload of its own at other
  times, so it shows a button on its pane. A map's Reload keeps its pins and edits, and watches the file again without
  the wait before a new helper.
- 2026-12-26 (run best guess): a script's `reload` does not bring back a watch that was given up, and does not skip the
  wait before a new helper. Only the user's own Reload does.
- 2026-12-27 (run best guess): a script's `reload` also leaves the count of crashes and the pace of recoveries as they
  are, so a loop of reloads cannot keep a watch from being given up.
- 2026-12-26 (run best guess): a tab that loads while nobody sees it asks in the background, so it leaves places for
  listings and opens. A restored tab that is not selected still loads only when it is selected.
- 2026-12-26 (run best guess, correctness fix): a change of a file's mode, owner, or group counts as a change. A viewer
  could not notice that a file it could not read was unlocked.

- 2026-12-27 (run best guess): each listing and each open of an image names the folder that was listed, by device and
  inode, and the helper opens through that folder or refuses. The message version is 11. uniterm so holds no descriptor
  of a folder. A folder held open in the helper would cost a descriptor for each tab and be lost at a crash.
- 2026-12-27 (run best guess): a folder that was renamed or replaced is listed again once, with a message. A folder at
  the path is listed, so a replaced folder shows what is there now. With no folder there, the bookmark says where it
  went, so a renamed folder is followed. It is never followed into a Trash. Before, uniterm held the folder open, so a
  step followed a rename, and stepped on in a folder that had been replaced. A second change before an image opens is
  reported and not followed. A program's folder is reported and never found again, since another path could widen what
  the program may read.
- 2026-12-27 (run best guess): while a folder is listed again, a step is only remembered, and the last one asked for is
  taken once the list is there. A dead end offers the user's Try Again, which starts over. A program's folder offers
  none, since nothing there can help. A program's step that waits on any of these ends with an error.
- 2026-12-27 (run best guess): Reload Folder tries again the image of a step that could not be checked, since it is the
  command for the button's action.
- 2026-12-27 (run best guess): a step that has shown nothing for half a second says "Opening <name>" in the status bar,
  in the viewers' own words for an open. The position in the status bar already names the image asked for, and would
  otherwise read as the shown one's. It is announced once, and not during a slideshow, which would speak at each image.
- 2026-12-27 (run best guess): a step onto an image that is being prefetched withdraws the prefetch and asks again at the
  usual priority. No message changes a lookup's priority once it is asked. Once the prefetch's copy of the image has
  started, the step waits for that copy instead. Amended 2026-12-27; see Decision Log.
- 2026-12-27 (run best guess, correctness fix): a run's folder is compared with its real path as its approval compared
  it, so on a volume that tells case apart a link to a name of another case covers nothing.
- 2026-12-27 (run best guess): the check "steps through a folder's images as before" is not fully met, and its words
  stay. The As built block lists the differences.
- 2026-12-27 (run best guess): a link in an image folder is listed once it has been looked up. When no link has
  answered for 2 seconds, the rest are listed by name, with the link's own date. Listing every link by name first, and
  correcting it later, would move rows and the selection under the user. What is known is delivered after half a second,
  and the shown image stays where the user is.
- 2026-12-27 (run best guess): a step that could not be checked keeps the shown image and the selected name, stops a
  slideshow, and offers Try Again. Nothing asks for that image again without the user.
- 2026-12-27 (run best guess): a step withdraws the open of the step before. A held arrow key on a slow drive so shows
  no new image until it is released, and opens do not pile up.
- 2026-12-27 (run best guess): a slideshow waits for the open under way, so it passes over no image of a slow drive.
- 2026-12-27 (run best guess): the images of a program's run folder are found through the helpers, under a read scope of
  that folder. The folder must still be its own real path, as the walk in uniterm required.
- 2026-12-27 (run best guess): each drive has 4 places for reads, and one of them never goes to a table load, a
  prefetch, or a renewal. Three long table loads on a healthy drive then hold back no file that somebody opens. A
  prefetch takes no last place whatever holds the others. Amended 2026-12-27; see Decision Log.
- 2026-12-27 (run best guess): a prefetch, a renewal, and a stopped load that runs again stand behind every file that
  somebody opened, even when their tab is selected.
- 2026-12-27 (run best guess): at most one table load that was stopped for low memory runs again at a time on each
  drive. The limit was one for the whole app.
- 2026-12-27 (run best guess): waiting for a place has no time limit. The tab can be closed, which withdraws the read,
  and the read starts when a place comes free.
- 2026-12-27 (run best guess): a file's drive is told by the device number of its open file. A device that no mounted
  volume has, as after a forced unmount, is a drive of its own.
- 2026-12-27 (run best guess): a file that is on another drive when it is looked up again waits in that drive's line
  with the file held, so it cannot move twice. Looking it up again each time would need a bound, and a failure past it.
- 2026-12-27 (run best guess): reads of controller and driver packages stay out of M9. The `uniterm` command reads a
  controller's package in its own process. uniterm itself reads a driver's, and that is filed as a bug.
- 2026-12-27 (run best guess): the document decoder gets a local copy of a file that is not on the startup disk. The
  decoder maps what it is handed, and would wait on a dead drive outside any limit. The copy lasts one decode, is
  readable by the user alone, and has no name before its first byte is written. The size limit is checked before and
  while it is copied, and a full local disk has its own words. A startup-disk file is passed as before. Amended 2026-12-28; see
  Decision Log.
- 2026-12-27 (run best guess): a viewer that waits for a place keeps its loading state. After half a second it also says
  which drive it waits for, from the mount table, as one piece that every viewer shares. VoiceOver hears it once.
- 2026-12-27 (run best guess): closing the tab, or Cancel in the banner for a saved tab file, withdraws a waiting read.
  A saved tab file waits under the banner of files that wait, which names the drive. Amended 2026-12-27; see Decision
  Log.
- 2026-12-27 (run best guess): a document keeps its drive's place until the decode gate admits it, and gives it up
  before it decodes. A drive then has no more files opened or copied than its places, so the local copies are bounded
  too. While every place of a drive is held by documents that only wait for the gate, a read that waits for that drive
  says nothing of the drive, since no file of it is being read.
- 2026-12-27 (run best guess): a reload that the watch starts ranks as a renewal. A reload that somebody asks for ranks
  as a file that was opened.
- 2026-12-27 (run best guess): a table load holds its drive's place while it parses, not only while it reads. Parsing
  takes the file a chunk at a time, so a load that gave its place back between chunks would need a turn for each one.
  With three long loads on a drive, a fourth table there waits until one of them ends.
- 2026-12-27 (run best guess): the limit of four table loads for the whole app is dropped, and each drive's places are
  the only limit. A dead drive's loads then hold back no table elsewhere. The memory ceiling still bounds what tables
  hold together.
- 2026-12-27 (run best guess): a load that resumes after low memory and finds that its file cannot be checked keeps the
  rows on screen, says that loading stopped and why, and offers Try Again. It does not run again by itself, since a
  wait with no limit and no way to ask breaks the project's rule on retries. The failure says nothing of the rows, and
  an empty pane would lose them. With no rows yet, the failure shows with Try Again. Any other failure of a resumed
  load shows in place of the rows, as before.
- 2026-12-27 (user): an open that waits or is stuck names the drive. The entry on closing a tab said before that the
  banner for a saved tab file does not name the drive.
- 2026-12-27 (run best guess): a drive is named by the last name of its mount point, which is what Finder shows for a
  volume. Asking the volume for its name would call the drive. A second share of one name shows the mount point's
  suffix.
- 2026-12-27 (run best guess): an image on the startup disk takes no turn and is handed to the decoder as it is. Every
  other drive's image is copied, a local one too, such as a USB disk, as the document decoder's files are.
- 2026-12-27 (run best guess): an image's copy that fails for a full disk, a change, or an error keeps the shown image
  and offers Try Again. One over 1 GiB is refused with no retry. A prefetch that fails says nothing. Amended 2026-12-28; see
  Decision Log.
- 2026-12-27 (run best guess): a Markdown image whose read is cancelled gets no reply, since a failed reply makes the
  page drop the image.
- 2026-12-27 (run best guess): a map save whose file could not be checked is refused. It asks nothing and writes
  nothing, keeps the edits, and says why. Save As stays, and Stop Saving withdraws a read that waits.
- 2026-12-27 (run best guess): a disk check of a map that could not be done concludes nothing. It does not look in the
  Trash or renew the bookmark. The check stays owed, and runs at the next watch report, Reload, keyboard arrival, or
  save. No timer runs it. Reload is available meanwhile.
- 2026-12-27 (run best guess): a Reload of an owed check is the user's own act. It reads at the rank of a view, at once,
  and says which drive it waits for. When the file still cannot be checked, a bar above the map says why and offers Try
  Again. A check that nobody asked for says nothing. A refused save shows in the same bar.
- 2026-12-27 (run best guess): the read before a map save goes ahead of other reads in its drive's line.
- 2026-12-27 (run best guess): the read before a save and the disk checks read a map's file whole, past the size that a
  load accepts, since a save compares every byte. It stops at the size the file had when it was opened, and growth past
  that means the file could not be checked. A save writes where the path's links lead, as before.
- 2026-12-27: "Panes recover by themselves when a helper goes away" takes four rules. The user accepted the pending
  override. Before, every watch was set up again at once after a crash, only a lookup could be given up, a pane's watch
  came back only when it was next focused, and nothing held a new watch back while a lookup was sent again.
- 2026-12-27 (run best guess): amended the entry on the places of a drive. Before, it read: "each drive has 4 places for
  reads, and one of them never goes to a table load, a prefetch, or a renewal. Three long table loads on a healthy drive
  then hold back no file that somebody opens." Views could hold three places and a prefetch the fourth, so the user's
  next open waited behind work nobody had asked for. Tables and renewals keep the earlier rule.
- 2026-12-27 (run best guess): amended the entry on a step onto a prefetched image. Before, it read: "a step onto an
  image that is being prefetched withdraws the prefetch and asks again at the usual priority. No message changes a
  lookup's priority once it is asked." Withdrawing a copy under way threw it away, so a folder of large photos on a
  healthy drive copied each nearly twice.
- 2026-12-28 (run best guess): a reload, a save, a Revert, or a Try Again that keeps the content on screen says which
  drive it waits for, after half a second. A frozen server showed that such a wait said nothing. The words say that
  other files are still being read only for a wait behind other reads.
- 2026-12-28 (run best guess): amended the ADR-07 entry on saved tab files. Before, it read: "saved tab files on one
  drive are read in turn, so a stuck read holds back the later ones on that drive, in every window. It holds one thread
  of that drive's queue and no shared thread. Each waiting file shows in the banner with Cancel, which takes it out of
  the line before its read starts. Nothing bounds how long the stuck read lasts. M9 gives this read its turn within the
  drive's limit on viewers' reads." M9 did that, so tab files share the drive's 4 places.
- 2026-12-28: the risk that uniterm cannot quit while a read is stuck on SMB now says that M9 found it so.
- 2026-12-28: ADR candidate (cuts across the system): a remembered folder approval names the path as written. An
  approved link is followed, a real folder that became a link asks again, and older approvals ask once. ADR-14 P10
  covers most of it, so it would be an amendment there, not a new ADR. Undecided. Found in UTERM-089 M9.
- 2026-12-28 (user): a local copy leaves at least 10 GB free on the disk, and more would be fine. In the user's words:
  "that needs to be at least 10 GB if not more. I don't know if you can do anything with only 1 GB free on macOS."
- 2026-12-28 (run best guess): a file whose copy would leave less than that opens without one, and the decoder gets the
  file itself. Refusing it would stop a Mac that is low on space from showing even a small picture from a USB disk or a
  share, which opened before the copies. The cost: with a full disk and a drive that stopped answering at once, a
  decoder can wait on that drive, as it did before the copies. Amended the entries on the document decoder's copy and
  on an image's copy that fails: a full disk no longer has its own words. Before, they read "a full local disk has its
  own words" and "an image's copy that fails for a full disk, a change, or an error keeps the shown image".

## References

- [Folder helper process probes](../reports/20261224-folder-helper-process-probes.md)
- [Opening files on a dead mount can park every shared
  thread](../bugs/20261224-opening-files-on-a-dead-mount-can-park-every-shared-thread.md)
- ADR-05: P2 and P4, who ends a pane's work and when
- ADR-07: work in one pane does not end work in another
- ADR-08: a result arrives later, and the main thread does not wait on it
- ADR-10: a helper that needs file access says why it is not sandboxed, and what bounds it
- [Browsing explorer report](../reports/20261223-uterm-087-m3-m6-browsing-explorer.md): the probes of a watch on a dead
  mount
- ADR-14: P7 and P11, a program's reach is judged at the effect
- ADR-19: uniterm acts on a file by the exact name it was given, or refuses
