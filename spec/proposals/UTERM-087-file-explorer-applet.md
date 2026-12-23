# UTERM-087: A File Explorer Applet Lists a Folder in Tabs, and Moves, Renames, and Trashes Files

**Status:** draft
**Created:** 2026-12-22
**Updated:** 2026-12-22

## Dependencies

- UTERM-001, for the applet contract, the pane tree, and the launcher
- UTERM-013, for which keys an applet may bind
- UTERM-015, for file routing, the content-type catalog, and Open With
- UTERM-018, for an open that walks to the nearest pane that handles the file
- UTERM-050, for a current directory that never checks the file system on the main thread
- UTERM-054, for a pane's screenshot
- UTERM-062, for the shared tab store and the closed-tab record the viewers use
- UTERM-083, for the close that waits on work under way. It is changing the applet contract while this is drafted

## Impacts

- UTERM-015 — its catalog rule that no two applets claim one type at one rank. "How two applets both offer folders in
  Open With" below may relax it. UTERM-015 is implemented and frozen, so it would get a "Superseded in part by
  UTERM-087" marker once this proposal is accepted.
- UTERM-006 — the image viewer's claim on folders, which the same open question could remove.

## ADR Deviations

None as drafted. The recommended option of "What a close or quit does while a copy or move runs" would add one,
against ADR-05 P2, as UTERM-083 lists for its own stop.

## Summary

A new built-in applet, the File Explorer, shows a folder as a list. Each tab holds one folder. The user moves through
folders, opens files in the pane that handles them, drags entries out, drops files in, renames entries, and moves them
to the Trash. The listing refreshes when the folder changes on disk.

## Motivation

Finding a file today means leaving uniterm for Finder, typing in a terminal, or using File > Open. Finder is more than
the job needs, with its several views. No applet lists a folder for browsing. The shipped types are the terminal, the
viewers, the browser, the REPL, Questions, and the canvas (`AppletCatalog/BuiltInApplets.swift:16`). The image viewer
lists a folder only to step through its images (`ImageViewerModel/FolderScan.swift:38`). UTERM-015 and UTERM-018 cover
how a file reaches an applet, not how the user finds one.

The parts around an explorer exist. An applet asks its host to open a file, and the host walks to the nearest pane
that opens it (the host's `open` call in `AppletKit/Applet.swift`). An applet reports its directory through the
contract, so a pane opened beside it starts there (`currentDirectory` in `AppletKit/Applet.swift`). The viewers and
the browser already take a dropped file. What is missing is the pane that lists a folder, and every operation that
changes a user's files: no code in the app moves, copies, renames, or trashes a file the user chose.

## Design Decisions (Settled)

### One view: a list of one folder

Decision: the pane has one view, a list of one folder's entries. There is no tree view, no column view, and no icon
view.

- A bar at the top holds a Back button and the path as breadcrumbs. The current folder is last and in bold.
- A header row names three columns: Name, Modified, and Size.
- Each row is one entry, with an icon, its name, its modified time, and its size. A folder shows no size.
- A folder's icon is filled, as in Finder. A file's icon is an outline.
- A name too long for its column ends in an ellipsis.
- The picked row is highlighted across its whole width.
- Opening a folder replaces the listing with that folder's entries. Back returns to the folder before it.
- A status line at the bottom counts the entries, such as "6 items in spec".

Rationale: the list shows the details beside each name, and it fits a narrow pane. A tree has no room for details and
pushes deep paths to the right. Columns keep the whole path in view but need a wide pane.

**Decided by:** user, 2026-12-22

### The Modified column shows a time today and a date otherwise

Decision: an entry changed today shows its time as `HH:MM:SS`. An entry changed on an earlier day shows its date as
`YYYY-MM-DD`. Hovering over the cell shows the full `YYYY-MM-DD HH:MM:SS` in a tooltip. The column is as wide as the
date form.

Rationale: a full timestamp on every row needs about half as much width again, which a narrow pane cannot spare. The
tooltip keeps the short form from losing anything.

**Decided by:** user, 2026-12-22

### Every entry is listed, folders first, sorted by name

Decision: the listing shows every entry of the folder, hidden files included. Folders come first, then files, each
sorted by name. There is no other sort order and no filter.

Rationale: the explorer starts simple. One order and no filter leave nothing to configure.

**Decided by:** user, 2026-12-22

### One folder per tab

Decision: the pane holds several folders as tabs. Each tab is one folder, with its own Back history and its own picked
row. A tab's title is its folder's name. When two tabs' folders share a name, each title shows more of its path, such
as `uniterm/spec`, until the titles differ. The tab bar is the one every applet shares, which hides while only one tab
is open.

Rationale: tabs let the user keep several folders at hand in one pane, as the terminal and the browser do for their
content.

**Decided by:** user, 2026-12-22

### Entries drag out, and files drop in

Decision: the user drags entries out of the listing and drops files into it.

- A row dragged out carries its file. It can go to another pane, which opens it, or to another app.
- Files dropped on the listing go into the folder it shows. Files dropped on a folder's row go into that folder.
- A drop moves the files. Holding Option copies them instead, as in Finder.
- A drop from another volume copies, since a move across volumes cannot be done in one step.
- When the destination already holds an entry with the same name, the drop is refused for that file. Nothing is
  overwritten.

Rationale: moving is what a drag within one disk means in Finder, and Option is its copy key. A move across volumes is
a copy followed by a delete, so a failure between the two could lose or duplicate a file. Refusing a taken name means
no drop can destroy a file.

**Decided by:** user, 2026-12-22
**Pending override:** a drop moves only when the drag's source allows a move, and copies otherwise. AppKit tells the
destination which operations the source allows, and a source that offers only a copy has not agreed to give up its
file. Recommended by new-proposal (design-critic).

### Entries can be renamed and moved to the Trash

Decision: the user can rename an entry and move it to the Trash. Move to Trash uses the system Trash, so the entry can
be put back. The explorer never deletes a file outright.

**Decided by:** user, 2026-12-22

### The listing refreshes when the folder changes

Decision: the listing refreshes by itself when the folder changes on disk. An entry that another program adds,
removes, or renames appears, disappears, or changes without the user asking.

**Decided by:** user, 2026-12-22

### The explorer follows the rules other applets share

Decision: where applets already share a rule, the explorer follows it and adds none of its own.

- A pane opened from another pane starts in that pane's directory, as a new terminal pane does. With no directory to
  start from, it starts in the home folder.
- The selected tab's folder is the applet's `currentDirectory`, so a terminal opened beside the explorer starts there.
  The value flows through the applet contract, with no hidden hand-off.
- Its tabs start in a directory, so New Tab follows the terminal's rule. It opens a tab at once in the selected tab's
  folder (`AppletKit/TabOpening.swift:11`). The tab commands carry the terminal's titles and keys.
- A closed tab reopens with Cmd-Shift-T, in its folder.
- Rename and Move to Trash are applet commands, so they sit in the menu and the palette like any applet's.
- It claims `public.folder` below the terminal's rank. A folder still opens in a terminal by default, and Open With
  offers the explorer.
- A package, such as an app bundle, is listed as a file, since the catalog does not take a package for a folder.
- A picked file opens through the host, which walks to the nearest pane that opens it. Entering a folder stays inside
  the explorer, because a routed folder would open a terminal (`TerminalApplet/TerminalOpenDeclaration.swift:11`).

Rationale: a user who knows one applet should not have to learn the explorer's version of the same thing.

**Decided by:** user, 2026-12-22

### Programs get no command that changes files

Decision: the first version declares no program command that moves, copies, renames, or trashes a file. Rename and
Move to Trash are the user's commands only. A program can open a folder in the explorer through the open it already
has, as it can open one in a terminal today. That open behaves as the user's does, and the program learns the tab it
made.

Rationale: a program that changes the user's files needs a power of its own, which ADR-14 P8 says pane control never
implies. Designing that power is a separate piece of work. What stays unanswered until then: which power covers such
writes, and how a program names the entry it acts on.

**Decided by:** user, 2026-12-22
**Pending override:** correct how a program opens a folder in the explorer. It does so with `open-pane`, naming the
explorer's kind and a directory. The file open it already has routes a folder by type, so the folder goes to a
terminal, and reaches the explorer only when the user saved the explorer as the choice for folders
(`WindowKit/RoutedOpener+Program.swift:36`). Recommended by new-proposal (design-critic).

### What the ADRs require of the explorer

Decision: the explorer meets these requirements, which follow from accepted ADRs and are not choices of this proposal.

- ADR-08: no file-system call runs on the main thread. That covers listing, stat, icon lookup, watch setup, drop
  handling, copy, move, rename, and Trash. `currentDirectory` returns a held string. Each state that waits shows that
  it waits, and a copy or move under way shows in the pane with what it is working on.
- ADR-07: file work runs on queues of the explorer's own, so a call that hangs on a stalled mount cannot starve
  another applet. A very large folder is listed in batches with bounded memory.
- ADR-03: restoring a pane lists and watches its folders. It opens no file, and it never resumes a copy or move that a
  quit cut short.
- ADR-06: the saved description is payload version 1, with each tab's folder and the selected tab. A later change that
  an older build cannot read back and write unchanged takes a new version. One unreadable tab refuses the whole pane,
  which then keeps its exact bytes, as UTERM-062 reads the rule for the viewers.
- ADR-02: a tab's identity is never reused within a launch, and nothing addresses a tab by its position.
- ADR-04: the explorer binds only keys uniterm does not reserve.
- ADR-14 P15: the explorer counts each tab's folder as a user's file. A program whose read scope does not hold the
  folder sees neither the tab's title nor the held directory, and a capture of the pane is refused with
  `outside-read-scope`, as `docs/scripting.md` "Captures" promises for a pane that shows a file. Without this, a
  program with pane control and the capture power could open the explorer on any folder and read its entries from a
  screenshot.
- ADR-05: closing the pane ends its folder watches.
- ADR-17: "New Tab", "Back", "Rename", and "Move to Trash" read the same in the menu, the palette, and a row's menu.

**Decided by:** new-proposal (adr-impact), 2026-12-22

## Design Decisions (Open)

### How two applets both offer folders in Open With

The image viewer already claims `public.folder` at the alternate rank
(`ImageViewerApplet/ImageViewerCommands.swift:12`). There are two ranks, owner and alternate
(`AppletKit/AppletTypeDeclaration.swift:5`). The catalog audit reports two applets that claim one type at one rank,
and a test expects no reports (`FileRouting/CatalogAudit.swift:6`). So the explorer's claim fails that test as the
catalog stands.

Open With lists the winner first, then every other claimant (`FileRouting/FileRouter.swift:151`).

1. (Recommended) Allow several alternates for a type that has an owner. The owner still wins by default, and Open With
   lists every claimant. This narrows UTERM-015's rule to "one owner per type", which adds a change to a shared rule
   to this proposal's scope. A type with alternates and no owner stays a fault, since only a tiebreak could pick one.
2. Add a third rank below alternate. The explorer takes it. The rule stays as written, at the cost of a rank whose
   only meaning is "after the image viewer". The router treats every rank below owner alike, so it needs a change too.
3. The image viewer drops its folder claim. The rule stays as written. A folder could no longer be opened as a
   slideshow through Open With, which UTERM-006 shipped, and a user's saved choice of the image viewer for folders
   would stop working.

### Whether a folder sent to an explorer pane opens as a tab

A folder reaches an explorer pane when the user picks the explorer in Open With, or saves it as the choice for
folders. The viewers and the terminal answer differently. A viewer takes a routed file as a new tab in the nearest
pane of its type (`AppletCatalog/BuiltInApplets.swift:33`). The terminal opens each routed folder as a new pane.

1. (Recommended) A new tab in the nearest explorer pane, as the viewers do. It matches "One folder per tab", and a
   second folder does not split the window.
2. A new pane for each folder, as the terminal does. It needs no new adoption of the viewers' protocols, and it splits
   the window for every folder.

The answer also decides a program's open. Under option 1, a program's open that names no pane is refused, as it is for
the viewers. Under option 2, it makes a new pane.

### What a close or quit does while a copy or move runs

Copying a large folder has no time limit. ADR-05 P4 says work an applet keeps alive after close must be bounded in
time and visible to the user.

The question covers closing one tab of several, the pane, the window, and a quit.

1. (Recommended) The close waits, as UTERM-083 settles for a save under way. The pane says what it is copying or
   moving, and offers Cancel, which cancels the close and leaves the work running, and a stop. The stop ends the work
   at once and removes the item it was part way through. Items already moved or copied stay. A notice says what was
   done and what was not. The stop is an addition: a control that ends a copy. UTERM-083's contract lists, waits on,
   and stops saves only, and its host-called stop is a listed deviation from ADR-05 P2, limited to the user's Stop
   Saving choice. This option widens that contract to copies and moves, and adds the same deviation to this proposal.
2. The close asks first, as it does for any pane that is running something (`isRunningSomething` in
   `AppletKit/Applet.swift`). When the user confirms, the work ends at once, as the stop in option 1 does. There is no
   waiting state, so the user cannot let the work finish and then close.
3. The work runs on after the close. Nothing is interrupted. It cannot meet ADR-05 P4, so it needs a listed deviation,
   and the user loses sight of work that changes their files.

### How the listing learns that a file in it was written

The app's watcher is a dispatch source on a descriptor (`FileWatching/FileWatcher.swift:230`). On a folder, that fires
when an entry is added, removed, or renamed. It does not fire when a file already in the folder is written, so that
row's Modified and Size would go stale. The watcher also delivers only for its one file today, so the explorer needs a
form that reports any change in the folder. A probe on APFS and on ExFAT confirmed both: the kernel event behind the
dispatch source fired for an added entry and not for a write to a listed file. A second probe on APFS showed that
FSEvents reports a write to a listed file, and also reports changes deeper than the folder. A network share has not
been probed.

1. (Recommended) An FSEvents stream on the shown folder, filtered to its direct children, plus a fresh stat of every
   entry each time the pane gains focus. FSEvents reports writes, and it is an API the app does not use yet. The stat
   on focus covers a volume where FSEvents stays silent, which may include another machine's change on a network
   share. The stat on focus lists the folder again, so an entry added or removed in silence is caught too.
2. The FSEvents stream alone. A change FSEvents does not report stays stale until the folder is opened again.
3. The dispatch source, plus a fresh stat of every entry on each folder event and each time the pane gains focus. No
   new API. A file written while the pane has focus stays stale until the next event.
4. The dispatch source alone. Modified and Size go stale for files written in place. It leaves "The listing refreshes
   when the folder changes" unmet for writes.

### Whether one row or several can be picked

1. (Recommended) Several rows, with Shift and Cmd clicks as in any macOS list. A drag, Move to Trash, and an open act
   on all of them. Opening several files goes through the host's batch open, which asks before a large batch. Opening
   several folders opens each in a tab of its own. Rename is available with exactly one row picked.
2. One row. Each drag and each Move to Trash handles one entry, so clearing ten files takes ten steps.

### Whether move, rename, and Trash can be undone

A drop moves files by default, so a slip of the hand moves a user's files.

1. (Recommended) Undo reverses the explorer's last move, copy, rename, or Move to Trash, with the standard Undo
   command. Undoing a copy moves the new copy to the Trash. The window already sends Undo to a focused view that keeps
   its own undo manager (`WindowKit/MainWindow.swift:47`). This adds scope: an undo record per tab, and what Undo does
   when the files have changed since. It guards the operations that change the user's files.
2. No undo. A moved file is moved back by hand, a rename is typed again, and a trashed entry is put back from the
   Trash in Finder. Nothing is lost, and each slip costs the user a manual fix.

### What the cursor shows while a drag hovers

AppKit asks for the answer, move or copy, at once while a drag hovers. Knowing that the files come from another volume
needs a file-system call, which may not run on the main thread.

1. (Recommended) The listing learns its own folder's volume when it lists, off the main thread. The explorer asks for
   the dragged files' volume off the main thread when the drag enters, and accepts the drag with the plain cursor
   until the answer arrives, so a quick drop is never refused. The drop itself always decides from a fresh check off
   the main thread.
2. The cursor always shows a move, and the drop decides. A drag from another volume shows a move and then copies, so
   the cursor misleads.

### Whether a drop takes a file promise

Apps such as Mail and Photos offer a promise in place of a file. The file arrives later, when the other app writes it.

1. (Recommended) Take promises. The other app writes the file into a staging folder, and the explorer then places it,
   so the other app cannot overwrite a taken name. The dropped item shows as pending until it arrives, and a notice
   reports a promise that never does. Without this, a drag from Mail does nothing. This adds scope: a staging folder,
   a pending state, and a timeout.
2. Take only files that already exist. A drag from Mail or Photos is refused with a notice that says why.

### Which keys open, go back, rename, and trash

uniterm reserves Cmd-[ and Cmd-] for pane focus, so the browser's Back has no key
(`BrowserApplet/BrowserCommands.swift:26`). Each key below must be checked against the reserved set before it is
bound, and M4 and M10 do that.

uniterm's own lists do not agree on Return. The map's pin list edits a pin on Return and on a double-click, and
removes one on Delete (`MapViewerApplet/PinListView.swift:62`).

1. (Recommended) Return and a double-click open the picked entry, which is what Return does in most lists outside
   Finder. Cmd-Delete moves it to the Trash. Rename has no key and sits in the menu, the palette, and the row's menu.
   Back has no key, as in the browser. Cmd-Up goes to the enclosing folder.
2. Finder's keys. Return renames, Cmd-Down and a double-click open, Cmd-Delete trashes, and Cmd-Up goes to the
   enclosing folder. A Finder user finds them at once. A user who presses Return to open a file starts a rename.

### What the pane shows for a folder it cannot list

A folder can be unreadable, gone, or on a mount that has stopped answering.

1. (Recommended) The pane says so in place of the listing, with the reason and a way out: Back, the enclosing folder,
   or the home folder. A stalled mount shows a waiting view, as UTERM-050 gave the terminal. The pane never changes
   folder by itself. A shown folder that vanishes switches to the same message.
2. The pane moves to the nearest folder that still exists and posts a notice. The user is never stuck, and the listing
   changes folder without being asked.

### How an entry gets its final name on a volume with no exclusive rename

The no-overwrite rule needs one system call that makes the new name only when it is free. `renamex_np` with
`RENAME_EXCL` does that on APFS. A probe on ExFAT returned "Operation not supported" for it, so a USB stick has no
such call. The app's own fallback is a look and then a plain rename, which its comment calls safe only under a folder
lock (`AtomicFile/KeptCopies.swift:104`). The explorer holds no lock over a user's folder. Network shares have not
been probed. The question covers every step that puts an entry under its final name: a move, a rename, a finished
copy, and a delivered file promise.

1. (Recommended) Reserve the name first. The explorer makes an empty entry of that name with an exclusive create,
   which fails when the name is taken, and then renames the moved, copied, or delivered entry over its own
   reservation. A rename that fails removes the reservation. Not yet checked: that an exclusive create holds on ExFAT
   and on a network share, and that a rename over the reservation works for a folder. M1 probes each, and this
   recommendation depends on those probes.
2. A look and then a plain rename. It works everywhere. A file that another program makes between the look and the
   rename is overwritten, which breaks "nothing is overwritten" in that window.
3. Refuse every such step on such a volume, with a notice that says why: a move within it, a rename on it, and a copy
   or a promise onto it. Nothing can be overwritten. A USB stick's files could then be opened, trashed, and copied
   off, and nothing could be put on it or renamed.

### What an interrupted copy leaves behind

A copy can end part way, at a full disk, a pulled drive, a stop, or a crash. "Entries drag out, and files drop in"
refuses a taken name, so what is left under the final name decides what the next drop does.

1. (Recommended) Each dropped item arrives whole or not at all, a folder included. The copy fills a staging entry in
   the destination folder and gives it its name only when it is complete. A stop or a failure removes the staging
   entry. A crash leaves one behind, so the listing marks a staging entry as an unfinished copy and offers to remove
   it. The mark and the offer are additions. Hidden files are listed, so a staging entry is visible while a copy runs.
   Giving the entry its name is the step "How an entry gets its final name on a volume with no exclusive rename"
   decides.
2. Each file arrives whole or not at all, and a folder fills in place under its final name. A copy of a folder that
   ends part way leaves a folder that looks complete. A second drop of it is refused, because the name is taken. A
   user who trusts the half copy and erases the source loses files.

### Whether entering a linked folder follows the link

1. (Recommended) Entering a symbolic link to a folder lists the target, and the path bar keeps the link's own path, as
   a shell does after `cd`. Back and the breadcrumbs then match what the user clicked.
2. The path bar shows the resolved path. It is the true location, and the breadcrumbs jump to a place the user did not
   walk through.

## Risks

- **A slip during a drag moves the user's files** — likelihood: medium, impact: medium. Mitigation: no drop overwrites
  a file, a notice names what moved and where, and a move within one volume is reversed by moving the files back.
  "Whether move, rename, and Trash can be undone" decides whether one command reverses it.
- **macOS asks for permission, or refuses, when the explorer lists Desktop, Documents, or Downloads** — likelihood:
  medium, impact: medium. The app is not sandboxed and carries no usage strings, and nothing has checked what a
  listing does there. The likelihood is the higher rating for that reason. Mitigation: M1 probes each folder in a
  built app before the listing work starts, and records what the pane must show for a refusal.
- **Two writers race for one name** — likelihood: low, impact: high. A check for the name followed by a move could
  overwrite a file that appeared in between. Mitigation: on a volume that has it, the move and the copy refuse an
  existing name in the same system call that makes the new entry, as the browser's downloads already do
  (`BrowserApplet/DownloadFiles.swift:156`). A test races two moves at one name. ExFAT has no such call, and "How an
  entry gets its final name on a volume with no exclusive rename" decides what happens there. Until it is settled, the
  rule is unmet on those volumes.
- **A copy or move stops part way** — likelihood: medium, impact: high. A full disk, a pulled drive, a stop, or a
  crash can end it, and a half-copied folder that looks whole can cost the user files. Mitigation: "What an
  interrupted copy leaves behind" decides what is left, and its recommended option leaves nothing under the final
  name. A notice lists what finished and what did not. Nothing is retried on the next launch, per ADR-03.
- **The applet contract for a close that waits is still changing** — likelihood: medium, impact: low. UTERM-083 is
  being built while this is drafted, and the close question leans on it. Mitigation: UTERM-083 is a dependency, and M9
  is built on the contract as UTERM-083 leaves it.
- **A stalled mount hangs a listing** — likelihood: low, impact: medium. Mitigation: file work runs on the explorer's
  own queues, and the pane shows a waiting view with a way out.
- **A very large or very busy folder floods the pane** — likelihood: medium, impact: low. Mitigation: the listing
  arrives in batches, the list reuses its row views, and bursts of change events are merged before a refresh. M3 and
  M6 each carry a check with a large fixture.
- **The saved description is hard to change once layouts hold it** — likelihood: low, impact: low. Mitigation: it
  carries a payload version under ADR-06, and an older build keeps a newer payload as bytes.
- **Relaxing the catalog rule lets a later type ship with two alternates and no owner** — likelihood: low, impact:
  low. Mitigation: the recommended option keeps that case a fault the audit reports.
- **Hidden files are one keystroke from the Trash** — likelihood: medium, impact: low. Accepted: the user chose to
  list every entry, and Move to Trash can be put back.
- **A UI test cannot drive a file drag between panes** — likelihood: medium, impact: low. No UI test drags a file
  today, and no test may drive Finder. Mitigation: package tests drive the drop handler with a pasteboard fixture, a
  UI test drags between two test-owned panes where XCTest allows it, and M12 has the user drag to and from another
  app.

## Milestones

### M1: Probes

**Status:** NOT STARTED

Two facts the design rests on are checked before any applet code.

- A built app lists Desktop, Documents, and Downloads, and the As built block records for each whether macOS prompts,
  refuses, or allows, and what a refusal returns
- A probe writes to a file inside a watched folder, on a local volume and on a network share, and the As built block
  records whether an FSEvents stream reports it
- The probe also records what the stream reports for an added, a removed, and a renamed entry, and for a change deeper
  than the folder
- A probe on ExFAT and on a network share records whether an exclusive rename works, whether an exclusive create
  refuses a taken name, and whether a rename over an empty reservation works for a file and for a folder

### M2: The applet shell

**Status:** NOT STARTED

An explorer pane exists, opens from the launcher, and comes back after a relaunch. It shows no listing yet.

- A File Explorer entry in the launcher opens an explorer pane, and `open-pane` and a layout request can name its kind
- The type declares remote-control support, so a program's `open-pane` makes an explorer pane in the directory it
  names and returns the pane's identity
- A program whose read scope does not hold the pane's folder sees neither its title nor its directory in `list-panes`,
  and the check uses the folder's resolved path, so a link inside the scope to a folder outside it is refused
- The catalog lists the type, and the catalog's pinned tables in `AppletCatalogTests` include it
- The pane starts in the directory of the pane it was opened from, resolved off the main thread, and in the home
  folder when there is none
- `currentDirectory` returns the pane's folder with no file-system call, and the contract table in
  `CurrentDirectoryContractTests` includes the explorer
- A terminal pane opened beside the explorer starts in the explorer's folder
- The saved description is payload version 1, and a relaunch restores the pane in its folder
- A description of a newer version, a wrong type, or a corrupt payload is refused, and the pane keeps its exact bytes
- `FileExplorerAppletTests` and `AppletCatalogTests` pass, and the UI classes `FileExplorerUITests` and
  `LauncherUITests` pass

### M3: The listing

**Status:** NOT STARTED

- The pane lists every entry of its folder, hidden files included, folders first, then files, each sorted by name
- Each row shows an icon, the name, the modified time, and the size, and a folder shows no size
- A folder's icon is filled and a file's icon is an outline
- A package is listed as a file
- Names sort by the comparison the image viewer's listing uses, so `file2` comes before `file10`
- An entry changed today shows `HH:MM:SS`, an earlier one shows `YYYY-MM-DD`, and a test pins an entry on each side of
  midnight with an injected clock
- A row that shows a time switches to a date when midnight passes in an open pane
- Each Modified cell's tooltip shows the full `YYYY-MM-DD HH:MM:SS`
- A name too long for its column ends in an ellipsis
- The status line counts the entries and names the folder
- No listing, stat, or icon call runs on the main thread, and a test with a listing that never returns shows the pane
  still answering
- A folder of 50,000 entries lists in batches, and the pane scrolls while it loads
- VoiceOver reads each row's name, kind, modified time, and size

### M4: Moving through folders and opening files

**Status:** NOT STARTED

- Opening a folder replaces the listing with its entries, and Back returns to the folder before it with its picked row
- The path bar shows the path as breadcrumbs with the current folder last, and a click on a breadcrumb goes to that
  folder
- Opening a file asks the host to open it, and it opens in the nearest pane that handles its type
- The keys settled in "Which keys open, go back, rename, and trash" open an entry and move between folders, and each
  is checked against uniterm's reserved keys
- The arrow keys move the picked row, and typing a name's first letters picks the matching row
- A folder that cannot be listed shows what "What the pane shows for a folder it cannot list" settles, with its ways
  out
- Entering a linked folder does what "Whether entering a linked folder follows the link" settles
- Back is in the menu and the palette under the title the browser uses, and it is unavailable with no history
- `currentDirectory` follows the shown folder

### M5: Tabs

**Status:** NOT STARTED

- New Tab opens a tab at once in the selected tab's folder, with the terminal's title and key
- Each tab keeps its own folder, Back history, and picked row
- The tab bar hides with one tab and shows with two
- A tab's title is its folder's name, and two tabs whose folders share a name show more of their paths until the
  titles differ
- The tab commands select the next, previous, numbered, and last tab, with the terminal's titles and keys
- The tab menu closes a tab, the other tabs, and the tabs to the right
- Cmd-Shift-T reopens a closed tab in its folder
- The saved description holds every tab's folder and the selected tab, and a relaunch restores them
- A tab's identity is never reused within a launch
- `list-panes` reports each tab and the held directory to a program whose read scope holds the tab's folder, and
  withholds the title and the directory otherwise, by each folder's resolved path

### M6: The listing refreshes

**Status:** NOT STARTED

- An entry added, removed, or renamed by another program appears, disappears, or changes in the listing without the
  user asking
- A write to a listed file updates its Modified and Size, by the mechanism "How the listing learns that a file in it
  was written" settles
- The picked row stays picked across a refresh, and the scroll position holds
- A change deeper than the shown folder causes no refresh
- A folder entered through a link still refreshes
- Gaining focus lists the folder again, so an entry added or removed where no event arrives is caught
- A burst of 1,000 changes produces a bounded number of refreshes, and a test pins the count with a hand-advanced
  clock
- Only the folders that tabs show are watched, and closing a tab or the pane ends its watch
- A shown folder that is removed switches to what "What the pane shows for a folder it cannot list" settles
- No watch setup or event handling runs on the main thread

### M7: Folders routed to the explorer

**Status:** NOT STARTED

- The explorer claims `public.folder` by the rule "How two applets both offer folders in Open With" settles, and the
  catalog audit reports nothing
- A folder dropped on the Dock icon or opened from Finder still opens in a terminal
- Open With on a folder offers the explorer, and a saved choice of the explorer sends folders to it
- A folder sent to an explorer pane opens as "Whether a folder sent to an explorer pane opens as a tab" settles
- A program's file open of a folder reaches the explorer only when the user saved the explorer as the choice for
  folders. It then follows the answer to "Whether a folder sent to an explorer pane opens as a tab", and the program
  gets the identity of what it made
- UTERM-015 carries a "Superseded in part by UTERM-087" marker when its catalog rule changes

### M8: Dragging entries out

**Status:** NOT STARTED

- A row dragged onto a viewer pane opens its file there
- A row dropped on a pane that takes no files does nothing
- A row dragged to another app arrives as its file
- Every picked row travels in one drag, when "Whether one row or several can be picked" allows several
- Starting a drag runs no file-system call on the main thread

### M9: Dropping files in

**Status:** NOT STARTED

- Files dropped on the listing move into the shown folder, and files dropped on a folder's row move into that folder
- Holding Option copies
- A row dropped on another explorer pane's listing is taken as a drop
- A row dropped back on its own listing does nothing and posts no notice
- While a copy or move runs, the pane shows what it is working on
- A stop returns at once, even when the copy is stuck on a mount that does not answer
- A quit that stops a copy does not wait for the staging entry's removal, and an entry left behind is marked
  unfinished at the next listing
- The staging entry of a copy still running, in this pane or another, is not marked unfinished or offered for removal
- A move within a volume that has no exclusive rename, and a copy or a promise onto one, does what "How an entry gets
  its final name on a volume with no exclusive rename" settles. With the reservation, a failed rename removes only the
  explorer's own entry, and only while it is still empty, and the As built block records what a crash between the two
  steps leaves
- A copy that ends part way leaves what "What an interrupted copy leaves behind" settles, and a test ends one at a
  full disk, at a stop, and at a crash
- A drop from another volume copies, and a test pins it with an injected volume check
- A file whose name is taken at the destination is refused, nothing is overwritten, and a notice names each refused
  file
- Two moves that race for one name leave one winner and one refusal, and a test pins it
- The cursor shows what "What the cursor shows while a drag hovers" settles
- A dropped file promise is handled as "Whether a drop takes a file promise" settles
- The pane reports that it is running something while a copy or move runs, and a close or quit then does what "What a
  close or quit does while a copy or move runs" settles
- A notice says what a finished drop moved or copied, and to where
- A drop of a folder onto itself or into its own contents is refused with a notice, and the check compares resolved
  folders, so a link into the folder is caught
- No drop handling, copy, or move runs on the main thread

### M10: Rename and Move to Trash

**Status:** NOT STARTED

- Rename edits the picked entry's name in its row, and the row keeps its place in the sort order after the change
- A rename to a taken name, an empty name, or a name with a slash is refused in the row, with the reason
- A rename on a volume that has no exclusive rename does what "How an entry gets its final name on a volume with no
  exclusive rename" settles
- Cmd-Delete while a name is being edited deletes text and never trashes the entry
- A rename that changes only letter case, such as `Report.txt` to `report.txt`, works on a case-insensitive volume
- Move to Trash moves every picked entry to the system Trash, and the entries can be put back from the Trash in Finder
- Rename and Move to Trash sit in the menu, the palette, and a row's menu, under the same titles
- Each is unavailable with no row picked, and Rename is unavailable with several picked
- The keys settled in "Which keys open, go back, rename, and trash" are bound, and each is checked against uniterm's
  reserved keys
- Undo does what "Whether move, rename, and Trash can be undone" settles
- An entry that cannot be renamed or trashed posts a notice that says why
- No rename or Trash call runs on the main thread

### M11: Screenshot, inspector, and docs

**Status:** NOT STARTED

- The screenshot commands capture an explorer pane and a tab
- A program's capture of an explorer pane is refused with `outside-read-scope` when its read scope does not hold the
  pane's folder, by its resolved path
- The Pane Inspector shows the explorer's tabs and their folders, and publishes no folder listing
- `README.md` and `docs/glossary.md` name the File Explorer among the applets, and `docs/scripting.md` lists it among
  the applets with tabs and says what a folder open does when the explorer is the choice
- The "File explorer applet" section leaves `spec/ideas.md`

### M12: The user's check

**Status:** NOT STARTED

- The user browses, opens files, and uses tabs in a built app, and confirms the layout and the icons
- The user drags entries to another app and from another app, with and without Option, and across volumes
- The user renames and trashes entries, and confirms the keys

## Decision Log

- 2026-12-22: Drafted from the "File explorer applet" section of `spec/ideas.md`. The user chose the list view over a
  tree and columns, one folder per tab, filled folder icons, the short Modified form with a tooltip, every entry shown
  with folders first and sorted by name, and a listing that refreshes.
- 2026-12-22 (addition): the user added drag and drop, rename, and Move to Trash, which make the explorer write to the
  file system. The user chose a move by default, a copy with Option and across volumes, and a refusal for a taken
  name.
- 2026-12-22: The user asked that the explorer follow the rules other applets share, in place of rules of its own. The
  draft read those rules from the code, and the user approved the list in the outline.
- 2026-12-22: The user approved in the outline that the first version gives programs no command that changes files.
- 2026-12-22: The `adr-impact` check found no conflict, deviation, or supersession. Its conditions are "What the ADRs
  require of the explorer". Its three open points are the open questions on a close during a copy, the drag cursor,
  and file promises, and the settled decision on program commands.
- 2026-12-22: The code scan found that the image viewer already claims folders at the alternate rank, which the
  catalog audit forbids a second applet to do. That is the open question "How two applets both offer folders in Open
  With".
- 2026-12-22: The critique's full pass found the draft sound with caveats. A probe showed that ExFAT has no exclusive
  rename, so the no-overwrite rule had no mechanism there. That is the open question on such volumes, and the race
  risk now says so. It found that a folder copy that ends part way leaves a folder that looks whole, which is the open
  question on an interrupted copy. It found that a program could read a folder outside its read scope from a
  screenshot, which "What the ADRs require of the explorer" now forbids, with checks on M2, M5, and M11. The close
  question gained the option that waits, as UTERM-083 does. M5's `list-panes` check contradicted M7's and is
  corrected. A check on M8 needed M9, and one on M3 needed M4, and both moved. UTERM-083 joined the dependencies.
  Dropping on a tab left M8, since no decision covers it. The implementation findings are checks on M2, M3, M9, and
  M10.
- 2026-12-22 (new-proposal, override pending): on "Entries drag out, and files drop in", the critique recommends that
  a drop move only when the drag's source allows a move. The omission is confirmed. The harm, a file moved out of
  another app's own storage, was not tested against an app.
- 2026-12-22 (new-proposal, override pending): on "Programs get no command that changes files", the draft's claim that
  a program's existing open puts a folder in the explorer was wrong. That open routes a folder to a terminal. The
  pending override corrects the path to `open-pane`, and leaves the decision that programs change no files as it is.
- 2026-12-22: The critique's re-check held nine of eleven changes and found two gaps, both in open questions. The
  question on volumes with no exclusive rename covered moves and renames and left out a finished copy, so it now
  covers every step that names an entry. The close question's first option did not say that it widens UTERM-083's
  contract and brings an ADR-05 P2 deviation, and now does. Its implementation findings are checks on M2, M5, M6, M7,
  M9, and M11.
- 2026-12-22: The closing re-check held all three changes and converged, after three passes. Its implementation
  findings are checks on M9 and M10.

## References

- ADR-03: restored state never runs a program
- ADR-05: P4, work kept alive after close is bounded and visible
- ADR-06: P1, P6, and P7, on an applet's payload and its version
- ADR-07: a failure in one part ends at most that part
- ADR-08: the main thread never waits on work whose duration uniterm does not bound
- ADR-14: P8, one granted power never silently grants another
- ADR-17: P1, the same action reads the same everywhere
- UTERM-050 "Motivation": the stalled-mount hazard a directory check carries
- UTERM-062: the tab store and the closed-tab record the viewers share
