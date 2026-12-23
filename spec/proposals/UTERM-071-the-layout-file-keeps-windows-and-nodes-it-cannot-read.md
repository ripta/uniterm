# UTERM-071: The Layout File Keeps the Windows and Nodes It Cannot Read

**Status:** implemented
**Created:** 2026-11-27
**Updated:** 2026-12-22

## Dependencies

- ADR-18, whose principles P1, P2, and P4 this proposal applies to the layout file
- UTERM-067, whose M1 found the gaps below and whose M2 builds the reader the trust stores use

## Impacts

- ADR-06 — "A new node kind is such a change" is struck, by "The version moves only for a change an older reader
  cannot keep unread". "A reader that finds a newer schema version keeps the file aside unchanged and starts a default
  layout" stands.
- UTERM-067 — its M1 and M2 As built blocks say the whole-file copies of `policy.json` stop at five, and that this
  proposal holds the question. "A kept-aside copy is never deleted" lifts that limit. UTERM-067 is implemented, so its
  text stays.
- UTERM-001 — "What layout persistence restores, and in what format". UTERM-001 is implemented, so its text stays.

## ADR Deviations

- ADR-18 P1, no carve-out: a file at a newer schema version still moves aside whole, as ADR-06 requires. The version
  moves only for a change this build cannot keep unread, so this build cannot tell which entries it could still use.
- ADR-18 P2 and P4, no carve-out: the reader repairs or leaves out a part inside an entry it otherwise reads, which is
  P4's case. It keeps no bytes for that part, against P2. The repairs are these:
  - A split weight that is not a positive number reads as an equal share.
  - A window frame that is missing or not usable reads as the default frame.
  - A window's screen that is not usable is left out.
  - A focused pane of the wrong type is left out. So is one that names neither a pane nor an ID the reader met inside
    a kept node. A save then writes the window's first pane.
  - A high-water mark of the wrong type, or one below an ID the reader met, reads as the largest ID the reader met. One
    over the maximum reads as the maximum.
  - A group that holds no stand-in drops a member that names no readable pane under it, as before this proposal. Any
    group keeps one copy of a member its list repeats.
  - A repeated unknown top-level key keeps only its last value, as a JSON reader reads it.

  Each value holds nothing a build could use, and the split, window, group, or file stays usable. Amended 2026-12-11;
  see Decision Log.
- ADR-18 Consequences, no carve-out: "A user who wants one gone removes it in a build that understands it, or erases the
  whole store under C2." Here the user can close a stand-in pane or a stand-in window, which discards an entry this
  build cannot read. A closed pane's bytes sit on the reopen list first. The reason is the settled decision "How a
  stand-in behaves", and the risks "A stand-in stays until the user closes it" and "Closing a stand-in window discards
  a window the user cannot see into" accept it.
- ADR-18 P1, no carve-out: a node or a window kept whole for an unknown member costs the readable panes inside it.
  That follows P4 over P1. An entry read without a member is acted on with a meaning its writer did not give it. C1
  covers the group kept whole around a stand-in, since its member list may name a pane inside the kept bytes.

## Summary

The layout file keeps every window and every node it can read when it meets one it cannot. Today one unreadable node
moves the whole file aside, and every saved window is lost to that build. A part of a node that a build does not hold is
lost on its next save without a sign.

The version stops moving for a new node kind and for a change inside a pane's control or a group's record. An older
build then keeps such an entry unread and uses the rest of the file. A pane's control also survives a placeholder, a
kept-aside copy is never deleted, and the path for a window that did not reopen is gone. The kept-aside copies of the
controller trust store's `policy.json` are never deleted either.

## Motivation

UTERM-067 M1 checked the layout file against ADR-18. Its applet payloads meet every principle. An applet description
that is unknown, newer, or corrupt becomes a placeholder pane, keeps its exact bytes, and writes back unchanged. The
rest of the file falls short in these ways:

- P1: a node with a kind this build does not know makes `LayoutCodec.decode` throw. `readLayout` then moves the whole
  file aside and starts fresh. Every other window, and every other pane in the same window, is gone from that launch.
  A window with no frame or no tree, a node with no valid ID, and a split with one bad weight do the same.
- P1: a window that fails to open at restore leaves the rest of the layout in use. The next save writes only the
  windows that opened, so the failed one survives only in a kept-aside copy. No saved window reaches this path today.
  The reader already refuses every tree the window would refuse, so only a test's failing window does. Amended
  2026-12-08; see Decision Log.
- P2: the kept-aside copies stop at five. The oldest is deleted when a sixth is made. A newer build's layout, set aside
  once by an older build, is lost after five more such moves.
- P2 and P4: the saved model holds no place for a part it does not read. A pane's control with an unknown access mode or
  driver reads as disconnected. An exec declaration's extra fields are "not read". A window's unknown members are
  dropped. All of it is gone from the next save, and nothing shows it.
- P2: a pane whose applet restores as a placeholder loses a readable exec declaration on the next save. A placeholder
  takes no declaration, and the save writes only a declaration the pane holds. This happens at the current version,
  with no damage, when a newer build has moved only that applet's own version.
- P5: a moved-aside file and a placeholder pane both give a notice. A dropped part gives none.

P3 holds today. Nothing unread becomes a pane, a control, or a running program.

The schema version moves for an additive change today. Version 3 added an exec declaration "since a version 2 reader
would drop it on its next save". That bump is the P4 gap's workaround, and it makes every older build refuse the file.

## Design Decisions (Settled)

### The version moves only for a change an older reader cannot keep unread

Original question: the file's version number moves for any change. A build that finds a newer number moves the whole
file aside, which ADR-18's Consequences say meets P1 only where C1 applies.

Decision: ADR-06 is amended. The version moves only for a change an older reader cannot keep unread:

- a member added to a window, a pane, a split, a group, a split's child entry, a window's frame or screen, or the
  wrapper around a description
- an existing kind or value that changes meaning
- a new valid range for a weight, a frame, or any other value the reader repairs or leaves out
- a change to the top-level `version` or `windows`
- a new node kind that is not valid wherever a pane is

A new node kind moves nothing. Neither does a change inside a pane's control or a group's record. The reader this
proposal builds keeps each unread. ADR-06's "A new node kind is such a change" is struck. The first build with this
reader writes version 6 once, because builds at versions 1 to 5 drop a member they do not know and would save the
entry without it. A build that finds a newer number still moves the file aside and starts a default layout, as ADR-06
says. That copy is never deleted.

**Decided by:** user, 2026-12-08

Rationale: under the old rule every addition cost an older build every window, and the reader here would have served
only a damaged or hand-edited file. Versions 3 and 4 were changes inside a control, and would not have moved the
number. Version 5 added the record to a group, and still would. The move aside stays because it never leaves an older
build's session unsaved, and every layout the user made stays on disk. The recommendation came from a judge after 2
passes, on oscillation. Turned down:

- Keeping ADR-06 and narrowing this proposal to the parts that hold either way.
- Keeping ADR-06 and building the reader anyway. It would act only on damage, a hand edit, or a forgotten version move.
- Leaving a newer file in place and saving nothing until the user moves it aside. A session in the older build is
  never saved unless the user acts, and after the action the newer layout sits in a copy, as it does with the move
  aside. It also needs a save state that turns on partway through a run, a lock rule, and a check ahead of the crash
  bound.
- That, with an offer in the newer build to restore its copy. The critic ranked it first, as the one option that
  leaves neither layout out of reach. One file holds one layout, so a restore puts the older build's layout aside
  instead. The offer is an addition.
- Dropping the version gate. Nothing would then signal a change to the top-level shape, and a changed meaning would
  rest on every author renaming the kind.

### No saved window fails to open after the reader accepts it

Original question: what does a window that failed to open at restore do?

Decision: the reader is the one check of whether this build can use a window. A window it accepts always opens, so the
step that opens a restored window cannot fail, and a new way for it to fail is a compile error. A window this build
cannot use is found when the file is read, and kept as "The unit a build keeps unread" says. The path that keeps a copy
of the layout aside when a window does not reopen, and its notice, are removed.

**Decided by:** proposal-reviewer (autonomous), 2026-12-08

Rationale: no saved window reaches that path today. The window's only refusals are an ID of 0 and a repeated ID, and
the reader refuses both first. The path loses the window from the layout file and leaves only a copy that pruning
deletes, so it is removed instead of given a second way to keep a window. Converged in 1 pass. Turned down:

- No change. It keeps a documented path that drops a window from the file.
- Writing the failed window back in every save with nothing on screen. A window that always fails would stay for good,
  with a notice at every launch.
- A stand-in window for the failed window alone. It builds a second keeping path for a failure the reader can rule out.
- A separate file for failed windows. It is a new store for a path no user reaches.

### The unit a build keeps unread

Original question: which part of the file is one entry the reader may keep unread?

Decision: the reader keeps the smallest part that stands alone, as exact bytes, and writes it back in place.

- A node the reader cannot read becomes a stand-in pane in that node's slot, the root included. The stand-in holds
  the node's bytes, with everything nested under it. Its sibling panes and the rest of the window work as usual.
- A group that holds a stand-in, and whose member list names an ID that is not a readable pane under it, is kept whole
  instead, as one stand-in. The rule repeats outward through nested groups. A group with no stand-in under it drops
  such a member, as today.
- A window is kept whole only when it has no tree, or holds a member this build does not know. It opens as a stand-in
  window. Amended 2026-12-08; see Decision Log.
- Every other window restores. A file the reader cannot parse as JSON still moves aside whole.

**Decided by:** user, 2026-12-08

Rationale: ADR-18 P1 asks that a part a build cannot read never costs it a part it can. Each level guards a traced
loss. Keeping the window for any fault would leave its readable panes unusable, and no build would ever read a
damaged one again. A group that holds a stand-in may name a pane inside the kept bytes. Read without that member, it
would be saved smaller, or dropped once its last readable member closed, and its controller record with it. Converged
in 1 pass.

How it was reached: this review first leaned to keeping the whole window, as one rule with no levels. The critic
showed that it leaves readable panes unusable for good after one bad value, and that closing the stand-in window is
then the only way out and has no undo. The rule here has three levels instead.

Turned down:

- The whole window for any fault, with a stand-in window. See the dissent above.
- The node alone, with no group or window level. A group around a stand-in would be saved without a member it named.
- The whole window with nothing on screen. The user would have no way to remove it.
- The whole file, as today. One bad value costs every window.

### How a stand-in behaves

Decision: these follow from "The unit a build keeps unread".

- A stand-in pane always takes a fresh ID from its window. It never takes the ID inside its bytes.
- A stand-in window holds no panes. It says what it keeps, and the user can only close it.
- Closing a stand-in pane puts its bytes on the window's reopen list, as closing a placeholder pane does today.
  Closing a stand-in window discards the kept window, as closing any window discards its panes. The stand-in says so.

**Decided by:** proposal-reviewer (autonomous), 2026-12-08

Rationale: a stand-in that took the ID in its bytes could bring a retired ID back after a close and a reopen, against
ADR-02 P3. A stand-in window with no panes takes no split, no pop-out, and no command from a program, so nothing can
put a window's bytes where a node belongs. Turned down: a stand-in window that holds a stand-in pane, where a split or
a pop-out would have to be refused case by case.

### A part this build does not hold

Original question: a pane's control, an exec declaration, and a window carry parts that the model drops.

Decision: every object is read in full or kept unread.

- A pane's control, with its exec declaration, is one entry. A group's controller record is one entry. Each is held as
  its exact bytes from the read and written back unchanged, until the user or a program changes that pane's control
  or that group's controller in this build. That holds whether this build could read the entry or not. Where the
  bytes go when the pane moves is "A saved control travels with its pane". Amended 2026-12-08; see Decision Log.
- A control this build reads in full is shown, and its declaration is declared, as today. One it cannot read is inert.
  The pane runs as disconnected, declares nothing, and shows that it holds control this build cannot read.
- A member this build does not know on a pane, a split, a group, or a window makes that node or window unread, by "The
  unit a build keeps unread". So does one on a split's child entry, for its split, and one on a window's frame or
  screen, for its window. One beside a description's type, version, and payload makes that description a placeholder,
  which keeps its bytes.
- A split weight or a window frame that is not usable is read as the value the writer already writes for it: an equal
  share, or the default frame. The next save writes that value.

**Decided by:** proposal-reviewer (autonomous), 2026-12-08

Rationale: ADR-18 P4 keeps a whole entry and never an unknown part of one. A control is intent that grants nothing, so
it stands apart from its pane, as an applet description does. Holding the bytes of a readable control too closes the
placeholder loss in the Motivation with the same rule. A bad weight or frame holds nothing to keep, and the writer
already repairs both so that one bad number never costs the file. Converged in 1 pass.

Turned down:

- Holding the unknown members of every object. A declaration read without a member its writer gave it would be
  declared, and could run without a limit that member set. ADR-18 and ADR-06 both reject it.
- Making the whole pane a stand-in over its control. A pane this build reads fine would be unusable over intent that
  grants nothing.
- No change. Every part is dropped with no sign.
- No repair of a weight or frame. One bad number would leave a split or a window unusable in every build.
- A marker that lets a writer call a member safe to carry. It is an addition, and no planned member needs it.

Leaves undone: a member this build does not know on a window makes the whole window a stand-in. See Risks.

### A saved control travels with its pane

Decision: the held bytes of a pane's control travel with the pane, as its exec declaration does today: to another
window on a move, and through a close and a reopen. They stay inert there. A reopened pane gets no live mode from
them. A saved mode this build reads is shown on the pane after a move or a reopen, as it is after a launch. Today a
move or a close drops that mode.

**Decided by:** user, 2026-12-08

Rationale: a pane's exec declaration already moves with it and comes back on a reopen. Otherwise a placeholder pane
would lose its declaration on a move or a close, and a control this build cannot read would be discarded, against
ADR-18 P2. Turned down: dropping the mode as today, which splits one control into two parts with two rules.

### A member at the top of the file is written back

Decision: a member this build does not know at the top level of `layout.json`, beside `version` and `windows`, is kept
as bytes and written back as read.

**Decided by:** user, 2026-12-08

Rationale: it follows the policy file since UTERM-067, and a newer build can add such a member with no version move.
It is an addition: neither the Summary nor the Motivation named the top level. Turned down: dropping it as today.

### A kept-aside copy is never deleted

Original question: how many kept-aside copies stay?

Decision: uniterm never deletes a kept-aside copy of the layout file or of `policy.json`. Each stays until the user
removes it. Scrollback text that an old layout copy or a kept node names is still swept after 30 days. Amended
2026-12-08; see Decision Log.

**Decided by:** user, 2026-12-08

Rationale: deleting the oldest copy destroys the only record of that file, against ADR-18 P2. A copy is made only for
a file the reader cannot use as a whole and at the layout's crash bound, and each is small, so nothing grows without
bound. The trust store's copies are the same loss in a second place, and UTERM-067 left it to this proposal. Its
`retired` folder is already never pruned.

Dissent left standing: the critic ranked the layout file alone first, and called `policy.json` an addition, because
this proposal's Summary covers the layout file. This review covers both. The trust store's limit is one more instance
of the loss this decision fixes, and leaving it out would send it to a bug file or a proposal of its own for the same
rule.

Turned down:

- Keeping the limit of five. A sixth move deletes a file no other copy holds.
- The layout file alone. See the dissent above.
- Deleting a copy once the current layout holds every window in it. Saved windows have no identity to compare.
- A limit for crash-bound copies only. A readable layout still holds bytes only a newer build reads.
- Keeping scrollback text for old copies. The host would have to read terminal payloads for their file names, against
  ADR-06, and the scrollback store promises its text only from a quit to the next launch.

### Kept-aside copies take a name older builds do not count

Decision: a new kept-aside copy, in either store, takes a name that a build from before this proposal does not count.
The layout store renames the copies already there to it at launch. The trust store renames them on every read and
change, under its lock. Amended 2026-12-11; see Decision Log.

**Decided by:** proposal-reviewer (autonomous), 2026-12-08

Rationale: an older build still deletes all but five of the copies it counts, and it counts only names of the old
form. Without the new name, running an older build once would delete copies this build promised to keep.

### Version skew

Decision: builds of different ages share `layout.json` and `policy.json`. The behavior across them is this.

- A build from before this proposal, at version 5 or below, finds version 6 in every file this build wrote. It moves
  the file aside whole and starts a default layout, as it does for any newer file today. It never reads an entry it
  would drop a part of.
- That build still deletes all but five of the copies it counts, in each store. It counts only names of the old form,
  so it deletes no copy this build made or renamed.
- This build reads a file an older build wrote. It upgrades it one version at a time, as today. The file holds only
  members this build names, so it reads as before.
- A build with this reader reads a file a newer build wrote at the same version. A new node kind becomes a stand-in,
  and a new part of a control or a record is held as bytes. It uses the rest, and writes all of it back byte for byte.
- A newer build reads that file back. It finds its own entries as it wrote them, beside what the older build changed.
- A build with this reader that finds a newer version moves the file aside whole, as ADR-06 says. The newer build then
  reads the older build's file, and its own last layout stays in a copy that is never deleted.

**Decided by:** proposal-reviewer (autonomous), 2026-12-08

Rationale: each side tolerates the other, and no order of builds is assumed. The move to version 6 keeps a build that
drops unknown members away from every file that may hold one.

## Design Decisions (Open)

None.

## Risks

- **A stand-in stays until the user closes it** — likelihood: medium, impact: low. No build the user runs may ever
  read a damaged node, so none replaces its stand-in. Mitigation: the stand-in says what it holds, and the user closes
  it like any pane or window.
- **Keeping bytes holds paths and bookmarks** — likelihood: low, impact: low. A kept node or window holds the same data
  the file holds today. Accepted: the file is private to the user.
- **A member this build does not know on a window costs the use of that window** — likelihood: low, impact: medium.
  The whole window becomes a stand-in, and its readable panes cannot be used in this build. A newer build that adds
  such a member moves the version, so only a hand edit, damage, or a forgotten version move puts one there.
  Mitigation: M1 pins each object's members in a test, so a new member with no version move fails it. The window's
  bytes are kept either way.
- **Every build from before this proposal moves a version 6 file aside** — likelihood: high, impact: low. It happens
  once a build with this reader has saved. Accepted: uniterm is before version 1, the copy is kept, and a file read by
  a build that drops unknown members would lose them.
- **The narrower version rule rests on each author's judgment** — likelihood: medium, impact: medium. A changed
  meaning with no version move is read with the old meaning. Mitigation: the pinned-members test catches an added
  member, and a changed meaning relied on the author under the old rule too.
- **Closing a stand-in window discards a window the user cannot see into** — likelihood: low, impact: medium. No list
  of closed windows exists, so the close has no undo. Mitigation: the stand-in says that closing it discards the kept
  window.
- **An ID inside kept bytes that the reader never met is above the window's stored mark** — likelihood: low, impact:
  low. Only a damaged file holds one. The mark rises to every ID the reader met, inside kept nodes too, so only an ID
  under a node the reader stopped on before it got there is left. This build could then hand out that ID, and a build
  that reads the bytes later finds it twice and keeps that part unread. Accepted: nothing is lost, and a scan of kept
  bytes would read what ADR-18 P4 keeps unread. Amended 2026-12-11; see Decision Log.
- **Scrollback text is gone when a kept part is read again** — likelihood: medium, impact: low. Scrollback files older
  than 30 days are swept. A stand-in or a kept-aside copy read after that restores its terminal tabs without their
  text. Accepted: the scrollback store promises its text only from a quit to the next launch.
- **Kept-aside copies pile up** — likelihood: low, impact: low. Nothing deletes them, in either store. Accepted: one
  small file is made per whole-file fault or crash bound.

## Milestones

### M1: The reader keeps what it cannot read

**Status:** DONE

- A node of an unknown kind, a node with no valid ID, and a split with a bad child each cost only that node. Its
  sibling panes and every other window restore
- A stand-in writes its node's bytes back in its slot, byte for byte. It is never written as a pane that wraps them,
  and that holds after a close and a reopen
- A stand-in takes a fresh ID, and an ID inside its bytes never resolves in this build
- A group that holds a stand-in and names a member this build cannot find is kept whole, through nested groups. A
  group with no stand-in drops such a member
- A window with no tree, or with a member this build does not know, opens as a stand-in window, and is written back
  byte for byte. An unreadable root costs only a stand-in pane
- A stand-in window holds no panes, takes no split, pop-out, or program command, and can only be closed
- A member this build does not know on a pane, a split, or a group makes that node a stand-in. One on a split's child
  entry does the same for its split, and one on a window's frame or screen for its window
- A window's screen, focused pane, or high-water mark of the wrong type is left out or repaired, and never makes the
  window a stand-in or moves the file aside. A missing frame reads as the default frame
- A member this build does not know beside a description's type, version, and payload makes the pane a placeholder,
  and a save writes the description's bytes back
- The group rule is checked against the IDs in the file. A stand-in's fresh ID never counts as a member the list names
- A stand-in window is absent from what a program can list, is never the target of a pane move or a drop, and offers
  no window action but Close. Superseded in part by UTERM-086; see Decision Log
- A known member whose value this build cannot read makes its node a stand-in, with these exceptions. A weight or a
  frame is repaired. A screen, a focus, or a mark is left out or repaired. A pane's `control` and a group's
  `controller` are held unread. An `applet` description makes its pane a placeholder. Amended 2026-12-11; see Decision
  Log
- A repeated ID costs only the later node. When the earlier holder sits inside kept bytes, the later readable node
  keeps the ID, and the file keeps its duplicate. Amended 2026-12-11; see Decision Log
- A member this build does not know at the top of the file is written back as read
- A bad weight reads as an equal share, and an unusable frame as the default frame
- A focused pane inside kept bytes puts the focus on its stand-in when the reader met the pane's ID before it stopped
  reading that node. A save with no change then keeps the file's focus. Otherwise the window focuses its first pane,
  and a save writes that pane's ID. Amended 2026-12-11; see Decision Log
- A program's command on a stand-in pane acts as on a placeholder pane, and never on the kept bytes
- A launch whose every window is a stand-in also opens a usable default window
- The stand-in pane and the stand-in window say what they hold, and the window says that closing it discards it
- The step that opens a restored window cannot fail, and the path that kept a copy aside for a window that did not
  reopen is gone, with its notice
- A file the reader cannot parse as JSON still moves aside whole with a notice
- This build writes version 6, and reads versions 1 to 5 as before
- A test pins the members of each object the version rule names, so a new member with no version move fails it. Its
  failure names this proposal's list as the rule
- The list of changes that move the version is written where an author of a layout change reads it, and names a new
  range for every value the reader repairs or leaves out
- A file with a node kind this build does not know, at this build's version, restores every other pane and window

**As built:**

- The version list is the doc comment on the shipped migration steps, and the current version points to it. The
  pinned-members test names that list in its failure. A second test checks that the writer puts only pinned members in
  a file, so this build's own files never read back as stand-ins.
- The stand-in pane is an applet type of its own beside the placeholder. A program sees its type and an empty
  description, never the kept bytes. A closed stand-in goes on the reopen list as its bytes, apart from the
  description path, so no description in a file can become a stand-in.
- A focus inside kept bytes finds its stand-in through the IDs the reader met, not by a scan of the bytes. A focus
  under a node the reader stopped on before it reached the focused pane is left out. The focus bullet is narrowed to
  match.
- A window's mark covers every ID the reader met, kept nodes included, so a stand-in's fresh ID is never one its bytes
  name.
- A stand-in window opens at a default size, cascaded from the active window, and counts apart from the main windows.
- The restore step has no failure path left. A tree built outside the reader with a zero or repeated ID restores with
  a fresh ID in its place. A window set wired with no restore factory stops on a precondition.
- The save queue's job path went with the copy aside, since nothing else used it.
- The reasons for these guesses are in the Decision Log entry of 2026-12-11.

### M2: A control and a group record are kept as written

**Status:** DONE

- A pane's control with its declaration, and a group's controller record, are written back byte for byte while this
  build has not changed that control or record
- A save with no change writes the held bytes, for a control with a driver too. A change by the user or by a program
  drops them
- A control with an unknown access mode, an unknown driver, or a member this build does not know is inert. The pane
  runs as disconnected, declares nothing, and shows that it holds control this build cannot read
- A readable declaration on a pane that restores as a placeholder survives a save
- A group record counts as read only when the controller selector accepts it. One it refuses is kept as bytes
- The held bytes travel with the pane to another window and through a close and a reopen, and stay inert. A
  placeholder pane keeps its declaration through both
- A saved mode carried in held bytes shows on the pane after a move as it does after the next launch

**As built:**

- A saved control and a group record each keep the bytes they were read from, and the writer puts those bytes back in
  place of its own spelling. The members a control, its declaration, and a record may hold are listed in a table of
  their own, apart from the members the version pins.
- A control reads in full only when each of its members is known, its access mode is known, its driver is absent or
  known, an exec driver has a declaration, and the declaration has only known members and passes its own checks.
  Anything else is unread: it reads as disconnected with no declaration and keeps only its bytes. A record counts as
  read only when the controller selector accepts it. Any other record, one of the right shape that the selector refuses
  included, is held unread with its bytes, and nothing shows its strings.
- A declaration with a member this build does not know, such as a hand-added environment value, now makes its control
  unread. Its bytes are written back as read, and nothing in them is declared. Before, the reader dropped that member
  and declared the rest. An interpreter path is such a member, so the reader's own check for one went.
- The bytes go when this build changes the control: the user enables or disconnects the pane, an adoption the user
  allows enables a member, or a program claims a window's only pane. A record's bytes go when the user gives the group
  to a controller. Run, a driver's end, a move, and a reopen keep them.
- A moved or reopened pane gets the control a save would have written for it. Its mode shows as a saved mode and is not
  live, and its bytes are written back.
- The badge of a pane whose control is unread shows, says that it holds control this build cannot read, and adds
  "holds unread control" to its accessibility value. The Pane Inspector says such a control or record is kept as
  written.
- The reasons for these guesses are in the Decision Log entry of 2026-12-11.

### M3: Kept-aside copies stay

**Status:** DONE

- A sixth and a later kept-aside copy of the layout file delete no earlier one
- A build from before this proposal, with its limit of five, deletes no copy this build made or renamed
- After an older build makes old-form copies again, a later rename replaces no copy and leaves none in the old form
- The same three checks hold for the whole-file copies of `policy.json`. Its rename runs under the store's lock, and
  the store lists copies under the new name

**As built:**

- A new copy is named `layout.kept-N.json` or `policy.kept-N.json`. The limit of five and its prune are gone from both
  stores.
- Both stores share one helper for their copies. It moves a copy in with a rename that refuses a name already taken,
  so no copy replaces another. The trust store's move used a rename that would replace a name taken after its listing.
  A file system without the refusing rename gets a look under the lock, then a plain rename. No test reaches that path.
- A copy takes the index above every copy of either name. The copies stay in the order they were made unless a rename
  had to be retried. A copy whose rename failed and later succeeds lands above a newer copy. An older copy is renamed
  the same way, oldest first.
- The layout store renames older copies at the start of each launch's read, in the instance that holds the lock. The
  trust store renames them in each read and each change, under its lock, right after it retires earlier stores. The
  decision on the new name is amended to say so.
- A copy that cannot be renamed stays under its older name, and the next launch or read tries it again. A rename never
  stops a launch or a read.
- The tests stand in for an older build with a copy of its prune rule: names of the older form, an integer index, and
  the newest five kept. A control shows that rule deletes the older names it counts.
- The trust store's lock test shows that the lockless listing renames nothing, and that a copy is already renamed
  inside a change while the store holds the lock. It cannot show that a read waits for the lock before it renames,
  since that would need a timed wait.
- The reasons for these guesses are in the Decision Log entry of 2026-12-11.

## Decision Log

- 2026-11-27: Filed as a draft from UTERM-067 M1. The check of every store found the layout file's envelope, its unknown
  node kinds, and its dropped control parts short of ADR-18. Nothing is decided.
- 2026-11-27: The question on kept-aside copies now also covers the controller trust store's five copies of
  `policy.json`, which UTERM-067 M2 left as they were. One answer settles both stores. (run best guess)
- 2026-12-08: Review start: 1 milestone, 0 settled decisions, 5 open questions, 2 risks, no `**Live after:**` lines or
  row gates, no out-of-scope statements; the user asked for an autonomous review of the whole proposal, at commit "Cost
  one entry, not the policy file, for a bad string inside it".
- 2026-12-08: "What a newer schema version does" is left as ADR-06 says, since only the user changes an accepted ADR.
  The review recommends a narrower rule and records it as a pending override: the version moves only for a change an
  older reader cannot keep unread, one move to version 6 guards builds that drop unknown members, and a newer file stays
  in place with nothing saved until the user moves it aside. Converged in 1 pass. Turned down: dropping the version
  gate, leaving a newer file in place while every addition still moves the number, and the narrower rule with the move
  aside kept. (autonomous, override pending)
- 2026-12-08: Settled "No saved window fails to open after the reader accepts it". The reader is the one check, the
  step that opens a restored window cannot fail, and the path that kept a copy aside for a window that did not reopen is
  removed. Converged in 1 pass. Turned down: no change, writing the failed window back with nothing on screen, a
  stand-in window for it alone, and a separate file. (autonomous)
- 2026-12-08: Amended the Motivation's second P1 bullet to say no saved window reaches the failed-window path today. It
  said before: "P1: a window that fails to open at restore leaves the rest of the layout in use. The next save writes
  only the windows that opened, so the failed one survives only in a kept-aside copy." The reader refuses an ID of 0
  and a repeated ID before the window can, and those are the window's only refusals.
- 2026-12-08: Settled "The unit a build keeps unread". The reader keeps the smallest part that stands alone: a node
  as a stand-in pane with a fresh ID, a group whose member list names a pane it cannot read, or a window with no
  readable root. Converged in 1 pass. The review first leaned to the whole window, and the critic showed it leaves
  readable panes unusable for good. Turned down: the whole window with a stand-in, the node alone, the whole window with
  nothing on screen, and the whole file. (autonomous)
- 2026-12-08: Settled "A part this build does not hold". A control with its declaration, and a group record, are
  each one entry held as exact bytes until the user changes it. An unknown member on a node or window makes it unread.
  A bad weight or frame is repaired, recorded under ADR Deviations. Converged in 1 pass. The critic added holding a
  readable control's bytes, which closes a loss it found: a readable declaration on a placeholder pane is dropped on the
  next save. The Motivation gained that bullet. Turned down: holding unknown members everywhere, a stand-in for the
  whole pane, no change, no repair, and a carry-safe marker. (autonomous)
- 2026-12-08: Amended "The unit a build keeps unread" to match. Its window bullet said before: "A window with no
  usable frame gets a default frame for it." A window with an unusable frame now opens as itself at the default frame.
- 2026-12-08: Settled "A kept-aside layout copy is never deleted". The limit of five goes for the layout file, and the
  `policy.json` limit stays. Converged in 1 pass. The review first leaned to both stores, and the critic ranked that
  as an addition. This narrows the 2026-11-27 entry that widened the question to `policy.json`. Turned down: keeping the
  limit, both stores, deleting a copy the current layout covers, a limit for crash-bound copies, and keeping scrollback
  text for old copies. (autonomous)
- 2026-12-08: Added "Version skew" for ADR-06 as written. A build from before this proposal moves aside a file that
  holds a stand-in, as it does today, and builds with this reader keep each other's entries. (autonomous)
- 2026-12-08: Split M1 into M1 to M3, one per settled decision that builds something, and routed the critics' checks
  to them. Its last bullet said before: "A kept-aside copy is never deleted while it holds data no later layout holds,
  or the As built block records the decision that keeps the limit". Rewrote the Risks section for the settled design.
  (autonomous)
- 2026-12-08: Critique full pass, SOUND WITH CAVEATS on nine findings. Fixed in the design: the root follows the node
  rule, the group rule fires only around a stand-in, a stand-in window holds no panes, held control bytes follow the
  restored intent, and kept-aside copies take a name older builds do not prune. "The unit a build keeps unread" said
  before: "A group whose member list names an ID that is not a readable pane under it is kept whole instead" and "A
  window is kept whole when it has no tree or its root cannot be read. It opens as a stand-in window that holds one
  stand-in." "A part this build does not hold" said before: "until the user changes that pane's control or that group's
  controller in this build". The Summary now says what holds under ADR-06 as written. Routed six checks to M1 and two to
  M2. (autonomous)
- 2026-12-08: Corrected the pending override on the schema version. It said before: "A new node kind or a new field
  then moves nothing". With "A part this build does not hold", a new member on a window would make every window a
  stand-in in every older build. The recommendation now keeps the version move for a member added directly to a window
  or node. (autonomous, override pending)
- 2026-12-08: Writing a member this build does not know at the top of the file back as read is an addition. Neither
  the Summary nor the Motivation names the top level. It follows UTERM-067's policy file. (autonomous, addition)
- 2026-12-08: Re-check pass, NOT CONVERGED on three design-level defects. Held control bytes now travel with the pane
  on a move and through a close and a reopen, as its exec declaration does today. "A part this build does not hold"
  said before: "The bytes go when the restored intent goes today: when the user or a program changes that pane's
  control or that group's controller, when the pane is closed, and when it moves to another window. A reopened pane
  does not get them back." That rested on a false claim, since a declaration already survives both. A member on a
  split's child entry or a window's frame or screen now makes its split or window unread. Routed three checks to M1,
  one to M2, and one to M3. (autonomous)
- 2026-12-08: Corrected the pending override again. It now moves the version for a member on any object outside a
  control and a group record, and says versions 3 and 4, not 5, were changes inside a control. It said before:
  "Versions 3, 4, and 5 were all changes of that second sort." (autonomous, override pending)
- 2026-12-08: Reopened "A kept-aside layout copy is never deleted" and settled it as "A kept-aside copy is never
  deleted", for `policy.json` too. It said before: "The controller trust store's limit of five copies of `policy.json`
  is left as it is." The trust store's limit is one more instance of the loss the decision fixes, and the risk it left
  had neither a mitigation nor an acceptance. The critic's dissent stands in the entry. (autonomous, addition)
- 2026-12-08: Last re-check pass, CONVERGED. Routed four checks: a bad screen and a member in a description's envelope
  to M1, a carried mode shown after a move to M2, and the trust store's rename under its lock to M3. The decision on
  parts now names the description envelope, and says a saved mode this build reads is shown after a move or a reopen.
  Today a move or a close drops that mode. (autonomous)
- 2026-12-08: Risk review. Every risk carries a rating and a mitigation or an acceptance, and none is rated high on
  both. No decision is a one-way door: a kept part is written back byte for byte, and the copies' new name is only a
  file name. "Version skew" covers both directions between builds. (autonomous)
- 2026-12-08: Ranked "What a newer schema version does" again, since two facts changed after its first pass: copies
  are never deleted, and the version still moves for a member outside a control or record. A second blind pass did not
  converge. The critic ranked leaving a newer file in place, with an offer to restore it, first. A judge ruled for the
  narrower rule with the move aside kept. It never leaves an older build's session unsaved, and every layout stays on
  disk. The pending override said before: "A build that finds a newer number leaves the file in place, opens a default
  layout, and saves nothing while the file is there. Its notice offers one action that moves the newer file aside and
  starts saving. A launch at the crash bound leaves a newer file in place too." Only ADR-06's "A new node kind is such
  a change" would now be struck. (autonomous, judge, override pending)
- 2026-12-08: Review gate: the user chose to amend ADR-06, over keeping it and narrowing the proposal, keeping it and
  building the reader anyway, and leaving a newer file in place. "A newer schema version is handled as ADR-06 says,
  until the user answers" became "The version moves only for a change an older reader cannot keep unread", and its
  pending override is answered. "Version skew", the Summary, the ADR-18 P1 deviation, the Risks, and M1 now state the
  amended rule. ADR-06 is amended to match.
- 2026-12-08: Review gate: kept all. The user chose the smallest part that stands alone over the whole window, both
  stores for the kept-aside copies over the layout file alone, writing an unknown top-level member back over dropping
  it, and a saved control mode that travels with its pane over dropping it as today. "The unit a build keeps unread"
  and "A kept-aside copy is never deleted" are the user's decisions from this date. The two additions are kept.
- 2026-12-08: Re-check after the gate, CONVERGED. Routed two checks to M1, and widened the version list's range item
  to every value the reader repairs or leaves out. It said before: "a new valid range for a weight or a frame".
- 2026-12-08: No decision earns an ADR. Each rule applies ADR-18 P1 to P5, or is the ADR-06 amendment.
- 2026-12-08: Accepted, the user's choice. Not scheduled.
- 2026-12-08: The user added two points to the version list, after the gate: a member on the wrapper around a
  description moves the version, and so does a new range for any value the reader repairs or leaves out. The list said
  before: "a member added to a window, a pane, a split, a group, a split's child entry, or a window's frame or screen".
  Without the first, a newer build's wrapper member would make every pane a placeholder in every older build.
- 2026-12-08: Split three entries so each has one decider. The user's entries keep what the gate questions showed.
  "How a stand-in behaves" and "Kept-aside copies take a name older builds do not count" hold the mechanisms this
  review chose. "A saved control travels with its pane" and "A member at the top of the file is written back" hold the
  two points the user chose inside "A part this build does not hold". No rule changed. (autonomous)
- 2026-12-09: Scheduled as UTERM-071 M1-M3 in queue.md.
- 2026-12-11: M1 built on these guesses, where the design left the mechanism open. The version list lives on
  `LayoutMigrations.standard`, since no docs page covers layout versioning. The stand-in pane is its own applet type,
  since it holds node bytes, not a description. A focus inside kept bytes is placed by the IDs the reader met before it
  stopped, since the Risks section turns down a scan of kept bytes. A stand-in window opens at a default size, since
  reading its frame would read what it keeps unread. A tree with a zero or repeated ID that reaches the restore step
  from outside the reader takes a fresh ID, so the step has no failure path. (run best guess)
- 2026-12-11: Narrowed M1's focus check to a focused pane whose ID the reader met before it stopped reading the node
  that holds it. It said before: "A focused pane inside kept bytes puts the focus on its stand-in, and a save with no
  change keeps the file's focus". A node can fail before its children are read, such as a split with a bad axis or a
  node of an unknown kind. Finding a focus under it would need a scan of the kept bytes, which the Risks section turns
  down. The focus is then left out, and the window focuses its first pane. (run best guess)
- 2026-12-11: Scoped M1's focus check again. The 2026-12-11 text said: "A focused pane inside kept bytes puts the focus
  on its stand-in when the reader met the pane's ID before it stopped reading that node, and a save with no change
  keeps the file's focus". A save keeps the file's focus only when the reader met that ID. Otherwise the window
  focuses its first pane, and a save writes that pane's ID. (run best guess)
- 2026-12-11: The IDs inside a kept node do not count as taken for the rest of the tree. The reader rolls them back,
  so a stand-in is opaque. This narrows M1's repeated-ID check. It said before: "A repeated ID costs only the later
  node". When the earlier holder sits inside kept bytes, the later readable node keeps its ID, and the file keeps the
  duplicate. Counting the kept IDs would make a readable node pay for bytes this build does not read. (run best guess)
- 2026-12-11: A window's mark now rises to every ID the reader met, inside kept nodes too, so a stand-in never takes an
  ID its own bytes name. Review found a stand-in that took one when the stored mark was missing or of the wrong type,
  against ADR-02 P3. The risk on IDs inside kept bytes now covers only IDs the reader never met. It said before: "An ID
  inside kept bytes is above the window's stored mark — likelihood: low, impact: low. Only a damaged file holds one.
  This build could then hand out that ID, and a build that reads the bytes later finds it twice and keeps that part
  unread. Accepted: nothing is lost, and a scan of kept bytes would read what ADR-18 P4 keeps unread." (run best guess)
- 2026-12-11: M2 built on these guesses, where the design left the mechanism open. Starting a driver with Run and its
  end keep a held control's bytes, since neither is in the save. An adoption the user allows keeps a held record, since
  the record already names the controller that adopts. A driver set to exec with no declaration, or a declaration this
  build cannot read, makes the control unread, since this build cannot declare what it holds. A record the controller
  selector refuses is held unread, whatever its shape, so nothing shows its strings as a controller. A move and a
  reopen carry the control a save would write, so a mode the user enabled shows as a saved mode in the new place. (run
  best guess)
- 2026-12-11: M3 built on these guesses, where the design left the mechanism open. The new name is `kept-` in place of
  `aside-`, since it reads as what the copy is. A copy is numbered above every index of either name, so a renamed copy
  sorts after the copies this build already kept. The layout store renames at the start of the launch read, under the
  layout lock, since only the lock's holder may touch the folder. The trust store renames in every locked load, not at
  launch alone, since it has no launch step and an older build can run beside it. A failed rename leaves the copy and
  retries later, since a rename is no reason to stop a launch. The two stores share one helper in the atomic-file
  module, since both already depend on it. (run best guess)
- 2026-12-11: Amended "Kept-aside copies take a name older builds do not count" to say where each store renames. It
  said before: "The copies already there are renamed to it at launch." The trust store has no launch step, and an
  older build can make a copy while this one runs, so it renames on every read and change under its lock. (run best
  guess)
- 2026-12-11: Amended the ADR-18 deviation on repaired values to name P4 as well as P2, and to list every repair the
  reader makes. Repairing a part inside an entry the build otherwise reads is P4's case. The entry said before: "ADR-18
  P2, no carve-out: a split weight or a window frame that is not usable is read as the value the writer already writes
  for it, and saved that way. A window's screen that is not usable is left out. The value holds nothing a build could
  use, and the split or window stays usable." (run best guess)
- 2026-12-11: Added an ADR-18 deviation for its Consequences, which say a user removes an unreadable entry in a build
  that understands it or erases the whole store. Here the user can close a stand-in, which discards it. The reason is
  "How a stand-in behaves" and the two risks that accept it. ADR Deviations also says now that a node or window kept
  whole costs the readable panes inside it, by P4 over P1, and that C1 covers the group case. The section held neither
  before. (run best guess)
- 2026-12-11: Amended M1's check on known members whose value this build cannot read, to match what M2 built. A pane's
  control and a group's record are held unread, a description makes its pane a placeholder, and a screen, focus, or
  mark is left out or repaired. It said before: "A known member whose value this build cannot read makes its node a
  stand-in, apart from a weight and a frame". (run best guess)
- 2026-12-11: Corrected M3's As built line on the order of copies. A rename that fails and succeeds later lands above
  a newer copy. It said before: "A copy takes the index above every copy of either name, so the copies stay in the
  order they were made." (run best guess)
- 2026-12-11: Implemented. M1 to M3 are built and reviewed. The UI classes for the row did not run, and stay a check
  left to the user.
- 2026-12-22: Superseded in part by UTERM-086. The listing of every pane includes a stand-in window and a stand-in
  pane, marked as stand-ins, with the kind and the size of what each keeps. The kept bytes still never reach a
  program, and a stand-in is still never a target.

## References

- ADR-06: the layout file's two layers of versioning
- ADR-18: stored data a build cannot read is kept, and never acted on
- UTERM-067: stores keep what they cannot read
