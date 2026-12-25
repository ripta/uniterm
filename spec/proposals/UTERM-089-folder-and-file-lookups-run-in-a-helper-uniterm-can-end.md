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

- ADR-05 P4: on SMB, a helper that uniterm has ended can stay after its pane closes, and after uniterm quits. The kernel
  holds it until the server answers, and no call ends it sooner. The process does no more work once the call returns.
  When uniterm crashes, nothing sends the kill, so a stuck helper on any drive can stay until its call returns.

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
drive a call will touch. A call can also be stuck behind a macOS permission prompt, on a drive that is healthy.

- One helper for each mounted volume, with a stated number of calls at once. A link is resolved one step at a time, and
  each step goes to the helper of the volume it leads to. A mount point is found in the mount table first, since even a
  look at it asks the mounted server. A dead drive then sticks only its own helper. It needs a message for each step.
- One helper for each mounted volume, and links are followed inside it. A link to a dead drive sticks the helper of the
  volume that holds the link. Ending that one drops every lookup and watch on that volume, which can be the local disk.
- One helper for each pane, plus one for work that belongs to no pane. No mount table is needed. A pane's own lookups on
  a healthy drive can wait behind its stuck one. The number of processes grows with the number of panes.
- One helper for all lookups, with several threads. When it is ended, every other lookup in it is lost and sent again.
  The stuck calls share a limit with the healthy ones until then.
- One helper at a time takes new work. When a call in it has not answered for a short time, new work goes to a fresh
  helper, and the old one keeps only what it already had. It needs no mount table, and it covers links and prompts. It
  cannot tell drives apart. Each new lookup on the dead drive can make one more stuck helper.

The first option splits a path's walk among helpers. It then does not fit a read-scope check that keeps the whole walk
in one helper, unless the walk is handed over at each volume. The options with one helper for each volume read the
system's mount table. The `getfsstat` manual says that `MNT_NOWAIT` does not wait on a file system. M1 probes it.

### What counts as waiting on a drive

The settled rule ends a stuck helper when nobody is waiting, and never cuts off a drive that is only slow. Once nobody
waits, a slow call and a stuck one look the same. A pane can also show a finished listing whose watch lives in the
helper, while another pane's lookup is stuck there. The answer must say what happens to that watch.

- Any lookup that a pane, a script call, or an open request has not withdrawn. Hidden tabs and windows count. A watch
  counts only while it is being set up. Ending the helper drops the finished watches of panes that are still open, so
  recovery must set them up again.
- The same, and every watch counts too. No open pane is disturbed. A stuck lookup stays after its own pane closes, for
  as long as any pane shows a folder on that drive.
- Only lookups that something on screen shows as pending. A hidden tab's lookup is withdrawn and sent again when the tab
  is shown. The settled rule says that a pane left open keeps waiting, so the user would have to change that.

### What happens to helpers that cannot be ended

On SMB, an ended helper can remain. Each new try on the dead drive can leave another. A drive is told apart by its
mount, not by its path, or a share mounted again would inherit the old one's limit.

- At most one ended helper remains for each drive. A pane that asks again waits for the drive, with its ways out. A
  request with no pane is refused with a message. The local disk is never held back.
- Start no second helper for a drive while an ended one remains, for any request. File opens and script calls then wait
  with no way out. When links are followed inside a volume's helper, a dead share can hold back the local disk.
- Limit the number that remain for each drive. At the limit, a new lookup on that drive is refused with a message.
- Limit the number that remain across the app. At the limit, a new lookup on any network drive is refused, healthy ones
  included.
- Set no limit, and show the number in the app. Processes can pile up until the server answers.

A limit for each drive needs helpers that each serve one drive. When links are followed inside a volume's helper, an
ended one can belong to the local disk, though a dead share holds it.

Whether anything tells the user that such a process remains after uniterm quits is part of this question. Such a notice
would be an addition.

### How other panes recover when a helper goes away

A helper can crash, or be ended. Its lookups and its folder watches are lost.

- uniterm starts a fresh helper, sends each waiting lookup again, sets up each watch again, and lists those folders
  again. After a crash, the lookups are sent again one at a time, so the one that crashes the helper again fails alone,
  with a message. When a helper serves several drives, one that does not answer must be passed over, or the healthy ones
  wait behind it.
- The same, with all lookups sent again together, once. When one of them crashes the helper again, all of them fail.
- Each affected pane shows that its folder stopped responding, with a way to try again. One crash of the local disk's
  helper marks every local pane.
- Watches stay in uniterm, and only lookups move. UTERM-087's probes saw the start of a watch block for over 20 seconds
  on a dead NFS mount, so a thread in uniterm can still get stuck. The settled scope names watches as helper work, so
  the user would have to change that.

Setting a watch up again on a dead drive makes a new stuck lookup, which counts toward the limit in the question above.

### How the helper returns an opened file

A lookup before a file opens checks the file. ADR-19, still proposed, asks that the viewer then open the file that was
checked. For a read that a scope limits, uniterm already passes the open file on. For an ordinary open, the viewer opens
the path again.

- The helper opens the file and passes the open file itself to uniterm. The viewer reads from it. The open no longer
  blocks in uniterm. A later read or close there still can. The socket code keeps at most 4 passed files unclaimed, so a
  large batch needs pacing.
- The helper passes the open file only for reads that a scope limits. An ordinary open returns the file's identity, and
  the viewer opens the path and refuses on a mismatch. That open can block in uniterm.
- The helper returns an identity for every file. The open blocks in uniterm. A scoped read then opens by path again, and
  loses the guarantee that nothing outside the scope is looked up.
- No change for ordinary opens. A file swapped after the check can be shown, as today.

### What bounds a helper that is not sandboxed

ADR-10 sandboxes each helper that needs no file or network access. A helper that needs its own access says why, and what
bounds it. This one must read any folder that the user can.

- The helper takes requests only from uniterm, over its private socket. It offers only the lookups named here, and never
  writes, moves, or runs anything. `scripts/check-sandbox-off.sh` names the helper and the reason.
- The same, and the helper also runs under a sandbox profile that allows reading and denies writing, network, and
  starting programs. M1 would probe whether folder permissions and file-type lookups still work under it.
- The helper is sandboxed as the others are, and uniterm passes it each folder already open. uniterm then makes the open
  call itself, and that call can get stuck.

### How a listing treats an entry that leads to another drive

The explorer looks at every entry in a folder, and follows each link to learn whether it leads to a folder. Even a look
at a mount point asks the mounted server, as in `/Volumes`. Rows are sent in groups of 512. A home folder that holds one
link to a dead drive among its first 512 entries then shows no rows at all. It does so today, and the helper alone does
not change it. Any option but the last is an addition. A mount point is listed from the mount table under each of the
first three.

- The rows are sent without waiting for what links lead to. A link shows as a link until its answer comes, then takes
  its kind and its place among folders or files. A row can move after it is shown.
- The rows are sent without waiting, and a link on another drive never moves. It stays among the files until the next
  listing.
- Links are never followed in a listing. A link to a folder is listed as a file, and is looked up only when it is
  opened. This changes what the explorer shows for every link.
- No change. A folder with a link to a dead drive waits for that drive.

### Where the read-scope check runs

A program can be limited to some folders. Today each name on the way to a file is checked before it is looked up, so
nothing outside those folders is ever touched. A helper that looks first and lets uniterm check afterward would lose
that.

- The whole walk runs in the helper, with the allowed folders in the request. uniterm checks the answer again.
- uniterm directs each step, and the helper looks up one name at a time. The decision stays in uniterm. A deep path
  takes more messages.
- Reads that a scope limits stay in uniterm, and only the user's own opens move. A program's read can then still get
  stuck in uniterm. The user chose every lookup, so the user would have to change that.

### What a lookup answers when it could not be done

Today a folder check says yes or no, and a no sends a new terminal to the home folder. That is right for a folder that
is gone. For one that has not answered, UTERM-050 lets only the user's press do that. A helper adds new ways to have no
answer: a limit, a crash, a missing helper, or versions that do not match because the app was replaced while it ran.

- A third answer, "could not be checked". A terminal keeps waiting, with its button. The explorer and file opens show a
  message with a way to try again. When no helper can start, every pane says so, and names a relaunch as the fix.
- As an addition, the same, and uniterm does the lookup in its own process when no helper can start. The app keeps
  working after it is replaced. A dead drive can then stick uniterm again, and the old code path has to be kept and
  tested.
- As an addition, uniterm starts one spare helper at launch and keeps it, so a replaced app still has one. A spare that
  is used up leaves the first case.

### What a file open shows while it waits

An open looks at its file before any pane exists. On a dead drive nothing appears, and there is no pane to close, so the
rule for ending a helper never applies to it. Any of the first three is an addition.

- A notice with a Cancel button appears after a short wait. Cancel withdraws the lookup.
- A pane appears after a short wait, and shows the file's name with its ways out. Closing it withdraws the lookup. Its
  applet is not known yet.
- The open gives up after a fixed time, with a message. It cuts off a slow drive for this one case. The settled rule has
  no time limit, so the user would have to change that.
- No addition. The open waits unseen, and its helper stays until the drive answers or uniterm quits.

### Which other calls move

The settled scope says every folder and file lookup, and names a list. Some calls that can get stuck are not on it: a
viewer's watch on its file, its lookup of a saved bookmark, and its reads. The image viewer also lists a folder and
looks at each image in it, to step through them. Many viewer loads run on Swift's shared threads, so enough stuck ones
can stall every pane. UTERM-087 also has work ahead on drops, copies, and renames.

- The viewers' watches, bookmark lookups, and folder listings move to the helper. The viewers' reads move to a queue of
  their own in uniterm, with a limit for each drive. That last part is an addition.
- The same lookups move, and nothing is done about reads. Stuck reads can still stall every
  pane.
- Only the named list moves. The viewers' watches, bookmark lookups, and folder listings can still get stuck in uniterm.

Copies, moves, and renames change files, so they stay with UTERM-087 under each option.

## Risks

- **An ended SMB helper outlives uniterm** — likelihood: high on a dead SMB server, impact: low. The process is stuck in
  one call, holds no lock of uniterm's, and exits when the server answers. Mitigation: "What
  happens to helpers that cannot be ended" settles its limit.
- **macOS shows a permission prompt under the helper's name, or refuses the helper** — likelihood: low, impact: high.
  System logs show that uniterm is held responsible. No prompt was seen. Mitigation: M1 checks a real prompt before
  other work builds on it.
- **Real servers behave differently from the probes** — likelihood: medium, impact: high. The probes used loopback
  servers on macOS 26.6.2. A real NAS, AFP, NFSv4, and macOS 27 were not tried. The answer can change how much a helper
  is worth. Mitigation: M1 tries a real NAS on macOS 27 before later work builds on it.
- **A helper stuck behind a permission prompt cannot be ended** — likelihood: unknown, impact: medium. It was not
  probed. Mitigation: M1 probes it.
- **Stuck viewer reads still stall every pane** — likelihood: low, impact: high. Reading a file stays in the viewers, by
  the settled scope. "Which other calls move" settles what is done about it.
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

**Status:** NOT STARTED

- The app bundle holds the helper. The build fails when it is missing, and the sandbox check names it with its reason.
- Both sides compare versions when they connect, and a mismatch is refused with a message.
- A name that is not valid text crosses in both directions with its bytes unchanged.
- A malformed message from either side ends the connection and crashes neither.
- A lookup in Desktop, Documents, or Downloads prompts under uniterm's name, or uses the access that uniterm already
  has. A helper stuck behind that prompt is ended, or the finding is recorded.
- Reading the mount table returns at once while a mounted server does not answer.
- With a real NAS on macOS 27, unplugged, the time that a stuck call lasts and what SIGKILL does are recorded.

### M2: Starting, ending, and leaving helpers

**Status:** NOT STARTED

- A stuck lookup on one drive does not delay a lookup on another.
- When the last waiting pane closes, uniterm ends the stuck helper. A slow lookup that somebody still waits on is never
  ended.
- When an ended helper does not exit, uniterm goes on, stays within the settled limit, and can quit.
- When a helper crashes, each lookup it held is answered or sent again.
- No helper on a healthy drive remains after uniterm quits or crashes. A helper stuck on NFS when uniterm crashes is
  gone once its call returns.
- An ended helper that has not exited holds no thread in uniterm.

### M3: Explorer listings and folder checks

**Status:** NOT STARTED

- A folder's entries and its real path come from one open folder, in one reply.
- A listing still arrives in batches, can be cancelled, and lets the selected tab go first.
- A folder of 50,000 entries lists without a visible delay added, by a recorded measurement.
- No change is missed between the listing and its watch, while the watch still runs in uniterm.
- A folder that holds a link to a dead share, or its mount point, lists as settled.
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

- Looking up files on a dead drive does not delay a file from another drive, and holds none of Swift's shared threads.
  The viewers' own reads are not covered here.
- A file swapped between the check and the open is refused, for each kind of open that "How the helper returns an opened
  file" covers.
- A name outside a read scope is never looked up, by the helper or by uniterm. A test records each lookup.

### M7: Folder checks for terminals and other applets

**Status:** NOT STARTED

- A new terminal on a dead drive waits with no time limit, and starts in the home folder only when the user asks.
- An open or save panel still falls back to the home folder after 2 seconds, with its notice.
- A new terminal on a healthy folder starts while other checks are stuck.
- A folder that could not be checked never starts a shell in the home folder.
- A script or layout that names a folder which could not be checked gets a different error from one that is not a
  folder.
- Closing a waiting terminal withdraws its check, and so does a panel that stopped waiting.
- The check that only a resolver can produce a launch folder still holds.

## Decision Log

- 2026-12-24: Created from the idea "File explorer: run folder calls in a helper process" and its probes.
- 2026-12-24: The user chose the scope, every folder and file lookup. It is wider than the idea, which covered the
  explorer only.
- 2026-12-24: The user chose that a stuck helper ends when nobody is waiting, with no time limit.
- 2026-12-25: The user kept the helper over limits for each drive inside uniterm, with the probe times for calls that
  end by themselves in view. Those limits would leave the stuck calls in uniterm.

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
- ADR-19: uniterm acts on exactly what was meant, or on nothing
