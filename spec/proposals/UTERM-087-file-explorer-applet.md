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

## Impacts

- UTERM-015 — its catalog rule that no two applets claim one type at one rank. "How two applets both offer folders in
  Open With" below may relax it. UTERM-015 is implemented and frozen, so it would get a "Superseded in part by
  UTERM-087" marker once this proposal is accepted.
- UTERM-006 — the image viewer's claim on folders, which the same open question could remove.

## ADR Deviations

None.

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
that opens it (`AppletKit/Applet.swift:206`). An applet reports its directory through the contract, so a pane opened
beside it starts there (`AppletKit/Applet.swift:434`). The viewers and the browser already take a dropped file. What
is missing is the pane that lists a folder, and every operation that changes a user's files: no code in the app moves,
copies, renames, or trashes a file the user chose.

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

### What the ADRs require of the explorer

Decision: the explorer meets these requirements, which follow from accepted ADRs and are not choices of this proposal.

- ADR-08: no file-system call runs on the main thread. That covers listing, stat, icon lookup, watch setup, drop
  handling, copy, move, rename, and Trash. `currentDirectory` returns a held string. Each state that waits shows that
  it waits.
- ADR-07: file work runs on queues of the explorer's own, so a call that hangs on a stalled mount cannot starve
  another applet. A very large folder is listed in batches with bounded memory.
- ADR-03: restoring a pane lists and watches its folders. It opens no file, and it never resumes a copy or move that a
  quit cut short.
- ADR-06: the saved description is payload version 1, with each tab's folder and the selected tab. A later change that
  an older build cannot read back and write unchanged takes a new version. One unreadable tab refuses the whole pane,
  which then keeps its exact bytes, as UTERM-062 reads the rule for the viewers.
- ADR-02: a tab's identity is never reused within a launch, and nothing addresses a tab by its position.
- ADR-04: the explorer binds only keys uniterm does not reserve.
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

1. (Recommended) Allow several alternates for a type that has an owner. The owner still wins by default, and Open With
   lists every claimant. This narrows UTERM-015's rule to "one owner per type". A type with alternates and no owner
   stays a fault, since only a tiebreak could pick one. Not yet checked: the order in which the chooser lists two
   alternates. M7's first check settles it.
2. Add a third rank below alternate. The explorer takes it. The rule stays as written, at the cost of a rank whose
   only meaning is "after the image viewer".
3. The image viewer drops its folder claim. The rule stays as written. A folder could no longer be opened as a
   slideshow through Open With, which UTERM-006 shipped.

### Whether a folder sent to an explorer pane opens as a tab

A folder reaches an explorer pane when the user picks the explorer in Open With, or saves it as the choice for
folders. The viewers and the terminal answer differently. A viewer takes a routed file as a new tab in the nearest
pane of its type (`AppletCatalog/BuiltInApplets.swift:33`). The terminal opens each routed folder as a new pane.

1. (Recommended) A new tab in the nearest explorer pane, as the viewers do. It matches "One folder per tab", and a
   second folder does not split the window.
2. A new pane for each folder, as the terminal does. It needs no new adoption of the viewers' protocols, and it splits
   the window for every folder.

### What a close or quit does while a copy or move runs

Copying a large folder has no time limit. ADR-05 P4 says work an applet keeps alive after close must be bounded in
time and visible to the user.

1. (Recommended) The close asks first, as it does for any pane that is running something
   (`AppletKit/Applet.swift:384`). When the user confirms, the work stops after the file in hand. Files already moved
   stay moved. A partly copied file is removed. A notice says what was done and what was not.
2. The close waits for the work to finish, with the pane showing its progress. Nothing is left half done. A long copy
   holds the pane, the window, or the quit open.
3. The work runs on after the close. Nothing is interrupted. It cannot meet ADR-05 P4, so it needs a listed deviation,
   and the user loses sight of work that changes their files.

### How the listing learns that a file in it was written

The app's watcher is a dispatch source on a descriptor (`FileWatching/FileWatcher.swift:230`). On a folder, that fires
when an entry is added, removed, or renamed. It does not fire when a file already in the folder is written, so that
row's Modified and Size would go stale. The watcher also delivers only for its one file today, so the explorer needs a
form that reports any change in the folder. Both claims about the dispatch source come from reading, and M1 probes
them.

1. (Recommended) An FSEvents stream on the shown folder, which reports writes to its files. It is an API the app does
   not use yet. This recommendation depends on M1's probe showing that the dispatch source misses writes and that
   FSEvents reports them.
2. The dispatch source, plus a fresh stat of every entry on each folder event and each time the pane gains focus. No
   new API. A file written while the pane has focus stays stale until the next event.
3. The dispatch source alone. Modified and Size go stale for files written in place. It leaves "The listing refreshes
   when the folder changes" unmet for writes.

### Whether one row or several can be picked

1. (Recommended) Several rows, with Shift and Cmd clicks as in any macOS list. A drag, Move to Trash, and an open act
   on all of them. Rename is available with exactly one row picked.
2. One row. Each drag and each Move to Trash handles one entry, so clearing ten files takes ten steps.

### Whether move, rename, and Trash can be undone

A drop moves files by default, so a slip of the hand moves a user's files.

1. (Recommended) Undo reverses the explorer's last move, rename, or Move to Trash, with the standard Undo command.
   This adds scope: an undo record per tab, and what Undo does when the files have changed since. It guards the
   operations that change the user's files.
2. No undo. A moved file is moved back by hand, a rename is typed again, and a trashed entry is put back from the
   Trash in Finder. Nothing is lost, and each slip costs the user a manual fix.

### What the cursor shows while a drag hovers

AppKit asks for the answer, move or copy, at once while a drag hovers. Knowing that the files come from another volume
needs a file-system call, which may not run on the main thread.

1. (Recommended) The listing learns its own folder's volume when it lists, off the main thread. The explorer asks for
   the dragged files' volume off the main thread when the drag enters, and shows the plain cursor until the answer
   arrives. The drop itself always decides from a fresh check off the main thread.
2. The cursor always shows a move, and the drop decides. A drag from another volume shows a move and then copies, so
   the cursor misleads.

### Whether a drop takes a file promise

Apps such as Mail and Photos offer a promise in place of a file. The file arrives later, when the other app writes it.

1. (Recommended) Take promises. The dropped item shows as pending until the other app delivers it, and a notice
   reports a promise that never arrives. Without it, a drag from Mail does nothing.
2. Take only files that already exist. A drag from Mail or Photos is refused with a notice that says why.

### Which keys open, go back, rename, and trash

uniterm reserves Cmd-[ and Cmd-] for pane focus, so the browser's Back has no key
(`BrowserApplet/BrowserCommands.swift:26`). Each key below must be checked against the reserved set before it is
bound, and M4 and M10 do that.

1. (Recommended) Return and a double-click open the picked entry, as in uniterm's other lists. Cmd-Delete moves it to
   the Trash. Rename has no key and sits in the menu, the palette, and the row's menu. Back has no key, as in the
   browser. Cmd-Up goes to the enclosing folder.
2. Finder's keys. Return renames, Cmd-Down and a double-click open, Cmd-Delete trashes, and Cmd-Up goes to the
   enclosing folder. A Finder user finds them at once. Return then means something different here than in uniterm's
   other lists.

### What the pane shows for a folder it cannot list

A folder can be unreadable, gone, or on a mount that has stopped answering.

1. (Recommended) The pane says so in place of the listing, with the reason and a way out: Back, the enclosing folder,
   or the home folder. A stalled mount shows a waiting view, as UTERM-050 gave the terminal. The pane never changes
   folder by itself. A shown folder that vanishes switches to the same message.
2. The pane moves to the nearest folder that still exists and posts a notice. The user is never stuck, and the listing
   changes folder without being asked.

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
- **Two drops race for one name** — likelihood: low, impact: high. A check for the name followed by a move could
  overwrite a file that appeared in between. Mitigation: the move and the copy refuse an existing name in the same
  system call that makes the new entry, as the browser's downloads already do
  (`BrowserApplet/DownloadFiles.swift:156`). A test races two moves at one name.
- **A copy or move stops part way** — likelihood: medium, impact: medium. A full disk, a pulled drive, or a close can
  end it. Mitigation: each file is moved or copied whole or not at all, a partly copied file is removed, and a notice
  lists what finished and what did not. Nothing is retried on the next launch, per ADR-03.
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
- A probe writes to a file inside a watched folder, and the As built block records whether a dispatch source on the
  folder fires and whether an FSEvents stream reports it
- The probe also records what each reports for an added, a removed, and a renamed entry

### M2: The applet shell

**Status:** NOT STARTED

An explorer pane exists, opens from the launcher, and comes back after a relaunch. It shows no listing yet.

- A File Explorer entry in the launcher opens an explorer pane, and `open-pane` and a layout request can name its kind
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
- An entry changed today shows `HH:MM:SS`, an earlier one shows `YYYY-MM-DD`, and a test pins an entry on each side of
  midnight with an injected clock
- Each Modified cell's tooltip shows the full `YYYY-MM-DD HH:MM:SS`
- A name too long for its column ends in an ellipsis
- The status line counts the entries and names the folder
- No listing, stat, or icon call runs on the main thread, and a test with a listing that never returns shows the pane
  still answering
- A folder of 50,000 entries lists in batches, and the pane scrolls while it loads
- A folder that cannot be listed shows what "What the pane shows for a folder it cannot list" settles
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
- `list-panes` reports the explorer's tabs and its held directory as it does a terminal's

### M6: The listing refreshes

**Status:** NOT STARTED

- An entry added, removed, or renamed by another program appears, disappears, or changes in the listing without the
  user asking
- A write to a listed file updates its Modified and Size, by the mechanism "How the listing learns that a file in it
  was written" settles
- The picked row stays picked across a refresh, and the scroll position holds
- A burst of 1,000 changes produces a bounded number of refreshes, and a test pins the count with a hand-advanced
  clock
- Only the folders that tabs show are watched, and closing a tab or the pane ends its watch
- A shown folder that is removed switches to what "What the pane shows for a folder it cannot list" settles
- No watch setup or event handling runs on the main thread

### M7: Folders routed to the explorer

**Status:** NOT STARTED

- The order in which Open With lists two alternates for a folder is recorded in the As built block, before the catalog
  changes
- The explorer claims `public.folder` by the rule "How two applets both offer folders in Open With" settles, and the
  catalog audit reports nothing
- A folder dropped on the Dock icon or opened from Finder still opens in a terminal
- Open With on a folder offers the explorer, and a saved choice of the explorer sends folders to it
- A folder sent to an explorer pane opens as "Whether a folder sent to an explorer pane opens as a tab" settles
- A program's folder open into the explorer behaves as the user's does, and the program gets the identity of the tab
  it made
- A program that may not read a folder's path sees neither the tab's title nor its directory in `list-panes`
- UTERM-015 carries a "Superseded in part by UTERM-087" marker when its catalog rule changes

### M8: Dragging entries out

**Status:** NOT STARTED

- A row dragged onto a viewer pane opens its file there
- A row dragged onto another explorer pane or tab is taken as a drop, by the rules of M9
- A row dragged to another app arrives as its file
- Every picked row travels in one drag, when "Whether one row or several can be picked" allows several
- Starting a drag runs no file-system call on the main thread

### M9: Dropping files in

**Status:** NOT STARTED

- Files dropped on the listing move into the shown folder, and files dropped on a folder's row move into that folder
- Holding Option copies
- A drop from another volume copies, and a test pins it with an injected volume check
- A file whose name is taken at the destination is refused, nothing is overwritten, and a notice names each refused
  file
- Two moves that race for one name leave one winner and one refusal, and a test pins it
- A move or copy never leaves a partly written entry behind, and a test stops a copy part way
- The cursor shows what "What the cursor shows while a drag hovers" settles
- A dropped file promise is handled as "Whether a drop takes a file promise" settles
- The pane reports that it is running something while a copy or move runs, and a close or quit then does what "What a
  close or quit does while a copy or move runs" settles
- A notice says what a finished drop moved or copied, and to where
- A drop of a folder onto itself or into its own contents is refused with a notice
- No drop handling, copy, or move runs on the main thread

### M10: Rename and Move to Trash

**Status:** NOT STARTED

- Rename edits the picked entry's name in its row, and the row keeps its place in the sort order after the change
- A rename to a taken name, an empty name, or a name with a slash is refused in the row, with the reason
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
