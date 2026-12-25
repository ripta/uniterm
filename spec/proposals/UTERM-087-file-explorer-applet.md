# UTERM-087: A File Explorer Applet Lists a Folder in Tabs, and Moves, Renames, and Trashes Files

**Status:** accepted
**Created:** 2026-12-22
**Updated:** 2026-12-25

## Dependencies

- UTERM-001, for the applet contract, the pane tree, and the launcher
- UTERM-013, for which keys an applet may bind
- UTERM-015, for file routing, the content-type catalog, and Open With
- UTERM-018, for an open that walks to the nearest pane that handles the file
- UTERM-050, for a current directory that never checks the file system on the main thread
- UTERM-054, for a pane's screenshot
- UTERM-062, for the shared tab store and the closed-tab record the viewers use
- UTERM-083, for the close that waits on work under way, and the applet contract that lists and stops that work

## Impacts

- UTERM-050 — its rule that the app has one directory resolver. The explorer checked its folders through a second, so
  its paths parked on a dead mount delayed no other check. It now checks them through the lookup helpers of UTERM-089,
  and the app has one resolver again. UTERM-050 is implemented, so its text stays as the record of what shipped. "How an
  applet meets the rule" and its M2 carry a "Superseded in part by UTERM-087" marker. Amended 2026-12-25; see Decision
  Log.
- UTERM-015 — its catalog rule that no two applets claim one type at one rank. "Several applets may offer one type below
  its owner" relaxes it to one owner per type. UTERM-015 is implemented, so its text stays as the record of what
  shipped. It has its "Superseded in part by UTERM-087" marker, added when M7 changed the rule.
- UTERM-083 — its applet contract for saves under way. "A close or quit waits while a copy or move runs" widens it to
  copies and moves. It is implemented too, and gets the same marker when M12 widens the contract.

## ADR Deviations

- ADR-05 P2, no carve-out: the host calls the applet's stop for a copy or move under way when the user picks the stop at
  a close or quit. The host relays the user's explicit choice, and the applet stops its own work, as UTERM-083 lists for
  saves. See "A close or quit waits while a copy or move runs".
- ADR-05 P4, no carve-out: a file-system call already parked in the kernel when the user stops, as on a mount that does
  not answer, returns after the pane closes. uniterm cannot end such a call, so it cannot be bounded. A copy's call can
  then only remove its own staging entry. A rename parked there may still land, whole.
- ADR-05 P4, no carve-out: a folder check or a listing already parked in the kernel when the pane closes may return
  after the close, or never. That includes a listing behind a macOS permission prompt. uniterm cannot end the call, so
  it is neither bounded nor visible. Its answer is dropped. At most 8 calls of each kind can be parked at a time. The
  terminal's check of a directory behaves the same way for a call in the kernel. An explorer request still waiting for a
  slot is withdrawn at the close and never starts, as is a folder check that a later move replaces. Amended
  2026-12-24; see Decision Log.
  **Pending override:** UTERM-089 M3 and M4 changed what this entry describes, and the user has not accepted the change.
  The explorer's folder checks, listings, and the start of a folder's watch run in the lookup helpers of that proposal.
  A call that does not answer parks in a helper, and that proposal's "ADR Deviations" covers it. The terminal's check of
  a directory still runs in uniterm, with its own limit of 8, until M7 of that proposal. Narrower: uniterm keeps no
  thread for an explorer's call, and a helper that nobody waits on is ended. Wider: the explorer's bound of 8 calls of
  each kind is gone. Each drive's helper holds at most 8 calls of every kind, 6 of them the explorer's, with no total
  across drives. A call that a closed pane left stays while another lookup waits on its drive. A helper that uniterm has
  ended can stay until an SMB server answers, and can outlive uniterm. An ended helper of the startup disk that has not
  exited is not counted, so there is no limit on those. Recommended by work-queue (UTERM-089 M4).
- ADR-05 P4, no carve-out: the end of a folder's watch runs after its pane has closed, and nothing waits for it or shows
  it. At most 8 ends run at once. Should 8 hang, later ends wait, and their streams stay open with their events ignored.
  No end was seen to hang: the probes ended streams on a dead NFS mount at once. No other kind of mount that stops
  answering was probed. ADR-07 is met, since nothing waits on an end. The accepted entry above does not cover this.
  Accepted by the user for now, 2026-12-24. Amended 2026-12-24; see Decision Log.
  **Pending override:** UTERM-089 M4 changed what this entry describes, and the user has not accepted the change. A
  watch's end runs in the lookup helper that watched it. Narrower: a hung end holds no thread in uniterm. Ending the
  helper ends it only where a kill ends a stuck process, and the probes say that one stuck on SMB stays until the server
  answers. Wider: the limit of 8 ends at once is for each drive's helper and not for the app. A hung end does not
  make a helper stuck, so it can stay in a live helper until uniterm quits. Recommended by work-queue (UTERM-089 M4).
- ADR-07, no carve-out: eight explorer listings parked at once make every later explorer listing wait, in every explorer
  pane, until one returns. The explorer's folder checks have the same bound, so eight parked ones, as from the tabs of a
  restored pane on a mount that does not answer, make every later explorer folder check wait. No other applet is
  affected. A helper process that uniterm can end would remove this, and `spec/ideas.md` holds that idea under "File
  explorer: run folder calls in a helper process". Accepted by the user for now, 2026-12-24. Amended 2026-12-24; see
  Decision Log.
  **Pending override:** UTERM-089 M3 and M4 changed what this entry describes, and the user has not accepted the change.
  Narrower: a stuck listing or folder check no longer holds back other drives, and no watch starts in uniterm. Wider:
  listings, folder checks, link lookups, and drag checks on one drive share 6 of its helper's 8 places, where listings
  and checks had 8 each. A watch's start is part of its listing, so 6 stuck ones block every later explorer lookup on
  that drive, the startup disk included. A withdrawn call keeps its place until it returns or its helper is ended, and a
  waiting lookup keeps the helper from being ended. So the places can stay blocked after the panes that filled them are
  gone. Other applets' lookups there will be blocked too once they use the lookup helpers. The other 2 places are kept
  for terminals' folder checks, which use the helpers from M7 of that proposal. A crash of a drive's helper also reaches
  every pane that watches on the drive, and one folder can end with the others' watches given up, as that proposal's
  "ADR Deviations" says. Recommended by work-queue (UTERM-089 M4).
- ADR-07 and ADR-08, no carve-out: a drag waits on the main thread, and AppKit then reads the dragged files there. A
  drag carries at most 500 rows. It starts only once the folder and each file have answered a `stat` off the main
  thread. The main thread waits up to 0.5 seconds for that check, which is itself a wait under this ADR, on work uniterm
  does not bound. AppKit's own lookups follow on the main thread, about four for each file: `stat` and `getattrlist`,
  twice each. Each form of file URL probed that uniterm's viewers read brings these calls, either as the drag starts or
  when a receiver asks. A receiver inside uniterm also reads the URLs on the main thread whenever the drag enters it,
  however long the drag has lasted. 500 rows held the main thread about 0.11 seconds on local files in the VM, and a
  slow mount that answers can make them take longer. None of this is bounded: a mount that stops answering after the
  check, or one that answers it from a cache, holds the whole app until it answers. That hang takes every pane, so a
  failure under one explorer is not held to its pane, as ADR-07 asks. What bounds the exposure is that only a drag the
  user makes brings these calls, on at most 500 rows whose files have each answered. None of that bounds how long the
  app is held. A receiver inside uniterm reads the files when the drag reaches it, which may be long after the check. No
  mount that stopped answering was tried. Accepted by the user, 2026-12-24. Amended 2026-12-24; see Decision Log.
- ADR-05 P4 and ADR-07, no carve-out: a drag check stuck on a mount that does not answer holds its thread until the
  mount does, after its tab or pane has closed, with nothing that shows it. At most 4 drag checks are out at once in the
  whole app, a stuck one counts until it returns, and a check of the same paths as one still out starts no second one.
  While all 4 are stuck, every drag from an explorer is refused until one returns. The cap is what keeps the rest of the
  app unaffected. The checks run on a queue of their own, but a queue draws on the threads the whole app shares, so the
  queue alone would not. They take none of the places of listings or folder checks. Accepted by the user for now,
  2026-12-24. Amended 2026-12-24; see Decision Log.
  **Pending override:** UTERM-089 M5 changed what this entry describes, and the user has not accepted the change. Drag
  checks run in the lookup helpers. Narrower: a stuck check holds no thread in uniterm and refuses no drag from another
  drive. Its helper is ended once nobody waits on the drive. Wider: the limit of 4 stuck checks is for each drive, with
  no total. A repeat drag of the same files starts a second check. The 4 places are shared with the lookups of link
  kinds, and drag checks now take places that listings and folder checks use. A stuck check can end its drive's helper,
  and the folder watches there with it. A drag is also refused when its files cannot be checked at all, such as on an
  input or output error, a stale file handle, or a helper that cannot start. Such a drag started before. Recommended by
  work-queue (UTERM-089 M5).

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
- Each row is one entry, with an icon, its name, its modified time, and its size. A folder shows no size, and neither
  does a package, such as an app bundle.
- A folder's icon is filled, as in Finder. A file's icon is an outline.
- A name too long for its column ends in an ellipsis.
- The picked row is highlighted across its whole width.
- Opening a folder replaces the listing with that folder's entries. Back returns to the folder before it.
- A status line at the bottom counts the entries, such as "6 items in spec".

Rationale: the list shows the details beside each name, and it fits a narrow pane. A tree has no room for details and
pushes deep paths to the right. Columns keep the whole path in view but need a wide pane.

Amended 2026-12-24; see Decision Log.

**Decided by:** user, 2026-12-24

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
**Pending override:** a link whose kind is not known yet sorts among the files, and takes its place among the folders
once its drive answers that it leads to one. The user decided that for UTERM-089 on 2026-12-25, by "A listing shows its
rows at once, and a link takes its kind when its drive answers", and its M3 builds it. Keeping the text as written means
a listing waits for the drive of every link, so one link to a dead share holds back the whole folder. Recommended by
work-queue (UTERM-089 M3).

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
- A drop moves the files when the drag's source allows a move, and copies them otherwise. Holding Option copies them, as
  in Finder.
- A drop from another volume copies, since a move across volumes cannot be done in one step.
- A file dragged to another app may be moved or copied. The app that takes the drop does the work, and undoing it is
  that app's.
- When the destination already holds an entry with the same name, the drop is refused for that file. Nothing is
  overwritten.

Rationale: moving is what a drag within one disk means in Finder, and Option is its copy key. A move across volumes is
a copy followed by a delete, so a failure between the two could lose or duplicate a file. Refusing a taken name means
no drop can destroy a file. AppKit tells the destination which operations the source allows, and a source that offers
only a copy has not agreed to give up its file.

Amended 2026-12-24; see Decision Log.

**Decided by:** user, 2026-12-22

### Entries can be renamed and moved to the Trash

Decision: the user can rename an entry and move it to the Trash. Move to Trash uses the system Trash, so the entry can
be put back. The explorer never deletes a file outright.

**Decided by:** user, 2026-12-22

### The safety of the user's files comes first

Decision: in every operation that changes files, the safety of the user's data outranks convenience, speed, and how many
volumes an operation works on.

- No operation overwrites, truncates, or empties an entry that exists.
- When the explorer cannot do a step safely on a volume, it refuses the step. It never falls back to a less safe way of
  doing it.
- A refusal comes before anything changes, as far as the explorer can know up front. Before a drop, a copy, or a rename
  touches a file, the explorer checks what it can: that each name is free, that the destination can be written, that a
  copy has room, and that the volume has the calls the operation needs.
- A failure that shows only part way leaves the destination as it was.
- When a later choice in the design or the code ranks its options, the one that cannot lose data wins, even when it does
  less.

Rationale: the explorer changes files the user never opened in uniterm, and uniterm cannot put a lost file back. A
refusal costs the user a retry. A lost file costs them the file.

**Decided by:** user, 2026-12-22

### A copy arrives whole or not at all

Decision: a copy fills a staging entry under another name in the destination folder, and takes its final name only when
it is complete. That holds for a folder as for a file.

- Before a copy writes anything, the explorer adds up the size of what it will copy and compares that with the free
  space on the destination volume. With too little room, the copy is refused, and a notice says how much it needs and
  how much is free.
- No copy replaces an entry that exists, so staging takes no more room than the copy itself.
- The check uses the figure the volume reports, which a quota or another writer can make wrong. A copy that then runs
  out of room stops and removes its staging entry.
- A stop or a failure removes the staging entry. Nothing partial is ever left under the final name.
- On a volume that cannot give the entry its final name safely, the copy is refused before it starts. See "A volume with
  no exclusive rename takes no new names".

Rationale: a copy that fills in place and ends part way leaves a folder that looks complete. A second drop of it is
refused, because the name is taken. A user who trusts the half copy and erases the source loses files.

**Decided by:** user, 2026-12-22

### A staging entry carries the date Finder reads as an unfinished copy

Decision: while a copy runs, its staging entry carries a creation date of 24 January 1984. Finder draws an entry with
that date greyed out and will not open it. So a person who looks at the same folder in Finder sees that the entry is not
finished.

- The staging rule stays as it is. The date is a second signal, for Finder. Nothing in the explorer's own safety rests
  on it.
- The explorer puts the entry's real dates back before it gives the entry its final name. A finished entry never carries
  the date.
- An entry left behind by a crash keeps the date, so Finder goes on showing it as unfinished.
- Finder does not document this. Its own copies set the date, and it is known from observation. This proposal and
  `docs/glossary.md` record that the explorer relies on it, and what it does.

Rationale: hidden files do not show in Finder by default, and a staging entry that does show looks like any other file
there. Finder already has a sign for a copy under way, and using it costs one metadata write.

**Decided by:** user, 2026-12-22
**Pending override:** keep the date, and give a staging file Finder's type `brok` and creator `MACS` as well. The file's
own Finder info goes back before it takes its final name. A staging folder needs the date alone. M1 found that macOS
26.6.2 greys a folder or an empty file that has the date. It does not grey a file that holds data. Finder's own file
copy marks the unfinished file with `brok` and `MACS`, and its own folder copy sets the date. As this decision stands, a
file being copied looks finished in Finder once it holds data, and M16's check for a greyed staging entry fails for a
file. Keeping the text as written also leaves a file that a crash left behind looking finished in Finder. Two other
decisions assume a greyed file: "greyed out by its date" under the visible staging name, and "its bar on the greyed
entry" under progress. Recommended by the UTERM-087 M1 implementer.

### A staging entry has a visible name built from the final name

Decision: a staging entry is named with the final name, a fixed marker, and a short fresh identifier, such as
`Report.pdf.uniterm-copy-3F2A9C1E`.

- The name does not start with a dot, so Finder shows the entry, greyed out by its date.
- The name says which copy it is. The changed extension keeps an app from opening it as the real type.
- The identifier keeps two copies of one name apart. The explorer recognizes its own entries by the exact form, and
  never matches a user's file that only resembles it.
- A name holds at most 255 bytes. A long final name is cut in the staging name only, and the finished entry gets its
  full name.

Rationale: the browser's downloads stage under a hidden name, `.uniterm-download-<UUID>.part`
(`BrowserApplet/DownloadFiles.swift:92`). Finder hides a name that starts with a dot, so that form would keep the entry,
and its date, out of Finder. The explorer departs from that convention for this reason.

**Decided by:** user, 2026-12-22

### A volume with no exclusive rename takes no new names

Decision: on a volume that cannot make a name only when it is free, the explorer refuses every step that puts an entry
under a new name. That covers a move within the volume, a rename on it, and a copy or a delivered file promise onto it.

- The refusal comes before the step starts, with a notice that says why.
- The explorer learns it from the volume, through `VOL_CAP_INT_RENAME_EXCL` among its capabilities in `sys/attr.h`. M1
  checks that the capability agrees with what the call does.
- Entries on such a volume can still be listed, opened, dragged out, copied off, and moved to the Trash.
- ExFAT is such a volume: a probe got "Operation not supported" from `renamex_np` with `RENAME_EXCL`. So nothing can be
  put on a typical USB stick, or renamed there, with the explorer. FAT32 and network shares are not yet probed.

Rationale: a plain rename replaces whatever holds the name, so a look followed by a rename can overwrite a file that
another program made in between. Reserving the name with an empty entry first narrows that window and does not close it.
A program that saves by renaming its own file over the name replaces the reservation, and the explorer's rename would
then replace that file. Refusing is the only choice with no window, which "The safety of the user's files comes first"
asks for.

**Decided by:** user, 2026-12-22
**Pending override:** follow the capability, so FAT32 is refused. The first sentence refuses a volume that cannot make a
name only when it is free, and the second bullet reads that from the capability. On FAT32 they disagree: the capability
is clear, and M1's call worked. Whether the call is atomic there was not measured, and "The safety of the user's files
comes first" ranks the option that cannot lose data first. Keeping the text as written leaves open which of those two
sentences governs FAT32. M1 also read that a Mac's SMB share has no exclusive rename. Recommended by the UTERM-087 M1
implementer.

### A close or quit waits while a copy or move runs

Decision: closing a tab, the pane, or the window, or quitting, waits while a copy or move runs, as UTERM-083 settled for
a save under way.

- The pane says what it is copying or moving. It offers Cancel, which cancels the close and leaves the work running, and
  a stop.
- The stop ends the work at once and removes the staging entry of the item it was part way through. Items already moved
  or copied stay. A notice says what was done and what was not.
- The waiting close has one implementation. The explorer's copies and moves go through the contract members and the host
  code that saves use, `savesUnderWay` and `stopSavesUnderWay` in `AppletKit/Applet.swift`. Where those name saves only,
  the work of this proposal widens them in place, by refactoring, so that one path serves both.
- The semantics stay correct for saves and for copies alike. A second waiting close beside the first is not an
  acceptable way to build this.
- This holds if that contract can carry copies and moves. If it cannot, the question returns to the user.

Rationale: copying a large folder has no time limit, and ADR-05 P4 says work kept alive after a close must be bounded
and visible. Asking first and then ending the work gives the user no way to let it finish. Two implementations of one
rule could each carry their own bugs, in code that guards the user's files.

The stop is a control that ends a copy, which the first request did not hold. It brings two deviations from ADR-05,
listed under ADR Deviations.

**Decided by:** user, 2026-12-22

### Several applets may offer one type below its owner

Decision: the catalog allows any number of applets to claim a type at the alternate rank, when the type has an owner.
The rule becomes "one owner per type".

- The terminal stays the owner of `public.folder` (`TerminalApplet/TerminalOpenDeclaration.swift:11`), so a folder still
  opens in a terminal by default.
- The explorer claims `public.folder` as an alternate. The image viewer keeps its claim at that rank
  (`ImageViewerApplet/ImageViewerCommands.swift:12`).
- Open With lists the owner first, then every other claimant (`FileRouting/FileRouter.swift:151`).
- A type with alternates and no owner stays a fault that the catalog audit reports, since only a tiebreak could pick one
  (`FileRouting/CatalogAudit.swift:6`).

Rationale: the rule that no two applets share a rank came from UTERM-015, and it bound the building of UTERM-015. It
does not bind later work. The rule the router needs is one default per type, and this keeps it. A third rank would exist
only to sit after the image viewer, and dropping the image viewer's claim would take a shipped feature away.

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
Move to Trash are the user's commands only. A program opens a folder in the explorer with `open-pane`, naming the
explorer's kind and a directory, and learns the pane it made. The file open it already has routes a folder by type. So
the folder goes to a terminal, and reaches the explorer only when the user saved the explorer as the choice for folders
(`WindowKit/RoutedOpener+Program.swift:36`).

Rationale: a program that changes the user's files needs a power of its own, which ADR-14 P8 says pane control never
implies. Designing that power is a separate piece of work. What stays unanswered until then: which power covers such
writes, and how a program names the entry it acts on.

**Decided by:** user, 2026-12-22

### A folder sent to an explorer pane opens as a tab

Decision: a folder that reaches an explorer pane through Open With, or through a saved choice of the explorer for
folders, opens as a new tab in the nearest explorer pane.

- The explorer takes routed folders as the viewers take routed files (`AppletCatalog/BuiltInApplets.swift:33`).
- A program's open that names no pane is refused, as it is for the viewers.

Rationale: it matches "One folder per tab", and a second folder does not split the window. A new pane for each folder,
as the terminal does, would split the window every time.

**Decided by:** user, 2026-12-22

### An FSEvents stream and a check on focus keep the listing fresh

Decision: the listing watches its folder with an FSEvents stream, and takes a fresh look at every entry each time the
pane gains focus. The stream is filtered to events on the folder itself and on its direct children. Amended 2026-12-23;
see Decision Log.

- FSEvents reports a write to a listed file. A probe on APFS showed it, and showed that it also reports changes deeper
  than the folder, which the filter drops.
- An event on the folder itself lists the folder again. M1 found that a share reports another Mac's add, remove, or
  rename only as such an event, with no entry name.
- The look on focus lists the folder again. It covers a change that FSEvents does not report. M1 found one on a share:
  another Mac's write in a folder this Mac had not listed.
- FSEvents is an API the app does not use yet.

Rationale: the app's watcher is a dispatch source on a descriptor (`FileWatching/FileWatcher.swift:230`). On a folder it
fires when an entry is added, removed, or renamed, and not when a listed file is written. A probe on APFS and on ExFAT
confirmed that. So that watcher alone would leave Modified and Size stale, and "The listing refreshes when the folder
changes" unmet for writes.

**Decided by:** user, 2026-12-23

### Several rows can be picked

Decision: the user picks several rows, with Shift and Cmd clicks as in any macOS list.

- A drag and Move to Trash act on every picked row.
- An open acts on every picked row whose name is valid UTF-8. It leaves out a row whose name is not, opens the rest,
  and names it in the status line.
- A drag is all or nothing. When any row it would carry cannot go, nothing is dragged, and a popover beside the row the
  user tried to drag says why. Names with invalid characters are shown in it, with a Deselect Them button.
- A drag of more than 500 rows, one whose files do not answer in time, one made while four checks of dragged files are
  stuck, and one from a folder whose real path is not known use the same popover, with no button. The status line and
  VoiceOver still say it.
- Opening several files goes through the host's batch open, which asks before a large batch. Opening several folders
  opens each in a tab of its own.
- Rename is available with exactly one row picked.

Rationale: with one row, clearing ten files takes ten steps. A drag that carried part of a pick would look like a
whole one. A name shown repaired may be another file's, and AppKit's look at each dragged file holds the main thread
for as long as there are files, or for as long as their mount does not answer. A stuck check holds a thread the whole
app shares. See "ADR Deviations".

Amended 2026-12-24; see Decision Log.

**Pending override:** UTERM-089 M5 changed what this decision describes, and the user has not accepted the change. "Four
checks of dragged files are stuck" now means four on the same drive, so a drag from another drive starts. A drag is also
refused, with the same popover, when its files cannot be checked. A stuck check holds no thread in uniterm. See "ADR
Deviations". Recommended by work-queue (UTERM-089 M5).

Amended 2026-12-25; see Decision Log.

**Decided by:** user, 2026-12-25

### Undo reverses a move, copy, rename, or Move to Trash

Decision: the standard Undo command reverses the explorer's last move, copy, rename, or Move to Trash.

- Undoing a copy moves the new copy to the Trash.
- Each tab keeps its own undo record. The window already sends Undo to a focused view that keeps its own undo manager
  (`WindowKit/MainWindow.swift:47`).
- An undo follows "The safety of the user's files comes first". When the files have changed since, so that undoing would
  overwrite or lose something, the undo is refused with a notice.
- This adds scope to the first request: the undo record, and the rule for files changed since.

Rationale: a drop moves files by default, so a slip of the hand moves a user's files. One command should put them back.

**Decided by:** user, 2026-12-22

### The drag cursor shows a move or a copy once the volume is known

Decision: while a drag hovers, the cursor shows a move or a copy as soon as the explorer knows whether the files come
from another volume.

- The listing learns its own folder's volume when it lists, off the main thread.
- When a drag enters, the explorer asks for the dragged files' volume off the main thread. It accepts the drag with the
  plain cursor until the answer arrives, so a quick drop is never refused.
- The drop itself always decides from a fresh check off the main thread.

Rationale: AppKit asks for the answer at once, and learning a file's volume needs a file-system call, which may not run
on the main thread. A cursor that always shows a move would mislead for a drag that then copies.

**Decided by:** user, 2026-12-22

### A drop takes a file promise

Decision: a drop takes a file promise, which apps such as Mail and Photos offer in place of a file.

- The other app writes the file into a staging folder. The explorer then places it, by the same rules as any copy, so
  the other app cannot overwrite a taken name.
- The dropped item shows as pending until it arrives. A notice reports a promise that never does, after a timeout.
- This adds scope to the first request: the staging folder, the pending state, and the timeout.

Rationale: without it, a drag from Mail does nothing.

**Decided by:** user, 2026-12-22

### Return opens, and Cmd-Delete moves to the Trash

Decision: Return and a double-click open the picked entry. Cmd-Delete moves it to the Trash. Cmd-Up goes to the
enclosing folder. Rename and Back have no key.

- Rename sits in the menu, the palette, and the row's menu.
- Back has no key, as in the browser, since uniterm reserves Cmd-[ and Cmd-] for pane focus
  (`BrowserApplet/BrowserCommands.swift:26`).
- Each key is checked against uniterm's reserved set before it is bound.

Rationale: Return opens in most lists outside Finder. With Finder's keys, a user who presses Return to open a file
starts a rename.

**Decided by:** user, 2026-12-22

### A folder that cannot be listed says so, and the pane stays

Decision: when the shown folder is unreadable, gone, or on a mount that has stopped answering, the pane says so in place
of the listing, with the reason and a way out.

- The ways out are Back, the enclosing folder, and the home folder.
- A stalled mount shows a waiting view, as UTERM-050 gave the terminal.
- A shown folder that vanishes switches to the same message.
- The pane never changes folder by itself.

Rationale: a pane that jumps to the nearest folder that still exists changes what the user is looking at without being
asked.

**Decided by:** user, 2026-12-22

### A staging entry left behind is marked, with an offer to remove it

Decision: the listing marks a staging entry that no running copy owns as an unfinished copy, and offers a command to
remove it.

- The explorer removes the entry only when the user says so.
- The staging entry of a copy still running, in this pane or another, is never marked or offered.
- The mark and the command add scope to the first request.

Rationale: "A copy arrives whole or not at all" removes a staging entry at a stop or a failure. A crash, a power loss,
or a pulled drive leaves one behind, and the user should be able to tell what it is and clear it.

**Decided by:** user, 2026-12-22

### The path bar keeps a link's own path

Decision: entering a symbolic link to a folder lists the target, and the path bar keeps the link's own path, as a shell
does after `cd`.

Rationale: Back and the breadcrumbs then match what the user clicked. The resolved path is the true location, and it
would make the breadcrumbs jump to a place the user did not walk through.

**Decided by:** user, 2026-12-22

### A copy shows how much is done, in the pane and in Finder

Decision: a running copy shows its amount done in three places.

- The pane's status line names the operation, counts items and bytes done of the total, and holds the stop. The items
  are those of one drop, so "item 2 of 3" is the second of three dropped together.
- The staging entry's row shows a bar and a percentage where its Modified and Size would be.
- The explorer publishes the progress on the staging entry through `Progress`, the documented way an app tells Finder
  about a file operation. Finder then draws its bar on the greyed entry.
- The total is known before the first byte, since the copy adds up sizes for the check on free space.
- Publishing to Finder adds scope to the first request. Not yet checked: that Finder draws the bar for a file uniterm
  publishes. M1 probes it.

Rationale: a long copy with no amount gives no sign of how long is left, or of whether it has stalled. Finder's bar fits
"A staging entry carries the date Finder reads as an unfinished copy", and unlike that date it is documented.

**Decided by:** user, 2026-12-22

### Copies onto one volume run one at a time

Decision: copies onto one volume run in the order they were dropped, one at a time. Copies onto different volumes run at
once.

- A copy that waits shows as waiting, on its staging row and in the pane.
- A waiting copy's space check runs at the drop. It counts the room that the copies ahead of it still need, so the copy
  is refused then when the volume cannot hold them all.
- The order holds across tabs and panes, since the volume is what they share.
- Stopping a copy that waits removes it from the line, and the ones behind it move up.

Rationale: two copies that start together can each pass a plain space check and then fill the volume between them. That
refusal would come part way, which "The safety of the user's files comes first" asks to avoid. Running them together
with the same counting would keep the refusal up front, and the copies would then compete for one disk, so none would
finish early.

**Decided by:** user, 2026-12-22

### Progress follows the copy across tabs and panes

Decision: a running or waiting copy shows wherever the user can see its pane or its folder.

- The staging row's bar shows in every listing of that folder, in any tab or pane.
- The pane's status line shows the copies that pane started, whichever tab is selected. The status line belongs to the
  pane, so it shows whether or not the pane has focus.
- One copy shows in full. Several show as the running one, a count of those waiting, and combined bytes. A button opens
  a list of the pane's copies, where each has its own stop.
- A tab that started a running or waiting copy carries a small progress mark, so it shows when another tab is selected.
- The notice at the end reaches the user wherever they are.
- The tab mark adds scope: it is a change to the tab bar the applets share (`AppletKit/AppletTabBar.swift`). Other
  applets do not use it in this proposal.

Rationale: a copy outlives a switch of tab, and a close waits on it. Work that changes the user's files should not go
out of sight while it runs.

**Decided by:** user, 2026-12-22

### What the ADRs require of the explorer

Decision: the explorer meets these requirements, which follow from accepted ADRs and are not choices of this proposal.

- ADR-08: no file-system call runs on the main thread. That covers listing, stat, icon lookup, watch setup, drop
  handling, copy, move, rename, and Trash. `currentDirectory` returns a held string. Each state that waits shows that
  it waits, a refresh of rows already shown only once it has run for 0.5 seconds, and a copy or move under way shows in the pane with what it is working on.
- ADR-07: folder listings, folder checks, and link lookups run in the lookup helper of their drive, and the explorer's
  other file work runs on queues of its own. A call that hangs on a stalled mount holds back no work on another drive. A
  lookup stuck in a helper takes one of the places that the lookups of every applet on that drive share, as "ADR
  Deviations" of UTERM-089 says. A very large folder is listed in batches. Only the batches in flight are bounded: every
  entry of a listing is kept, for every tab.
- ADR-03: restoring a pane lists and watches its folders. It opens no file, and it never resumes a copy or move that a
  quit cut short.
- ADR-06: the saved description is payload version 1, with each tab's folder and the selected tab. A later change that
  an older build cannot read back and write unchanged takes a new version. One unreadable tab refuses the whole pane,
  which then keeps its exact bytes, as UTERM-062 reads the rule for the viewers.
- ADR-02: a tab's identity is never reused within a launch, and a program names a tab by its identity, never by its
  position.
- ADR-04: the explorer binds only keys uniterm does not reserve.
- ADR-14 P15: the explorer counts each tab's folder as a user's file. A program whose read scope does not hold the
  folder sees neither the tab's title nor the held directory, and a capture of the pane is refused with
  `outside-read-scope`, as `docs/scripting.md` "Captures" promises for a pane that shows a file. Without this, a
  program with pane control and the capture power could open the explorer on any folder and read its entries from a
  screenshot.
- ADR-05: closing the pane ends its folder watches.
- ADR-17: "New Tab", "Back", "Enclosing Folder", "Go to Home Folder", "Rename", and "Move to Trash" read the same in
  the menu, the palette, and a row's menu.

Amended 2026-12-25; see Decision Log.

**Decided by:** new-proposal (adr-impact), 2026-12-22

## Design Decisions (Open)

None. Every question is settled above.

## Risks

- **A slip during a drag moves the user's files** — likelihood: medium, impact: medium. Mitigation for a drop on the
  explorer: no drop overwrites a file, a notice names what moved and where, and a move within one volume is reversed by
  moving the files back. Undo reverses it with one command, per "Undo reverses a move, copy, rename, or Move to Trash".
  A move that another app makes of a dragged file is that app's to undo. Amended 2026-12-24; see Decision Log.
- **macOS asks for permission, or refuses, when the explorer lists Desktop, Documents, or Downloads** — likelihood:
  medium, impact: medium. The app is not sandboxed and carries no usage strings. M1 found that each of the three folders
  prompts, and so does a network volume. A refusal fails every later listing with "Operation not permitted", with no
  second prompt. Mitigation: M3 checks that a refused listing never shows an empty folder, and M4 checks that it shows
  the permission message M1's As built block describes. Amended 2026-12-23; see Decision Log.
- **Two writers race for one name** — likelihood: low, impact: high. A check for the name followed by a move could
  overwrite a file that appeared in between. Mitigation: the move and the copy refuse an existing name in the same
  system call that makes the new entry, as the browser's downloads already do (`BrowserApplet/DownloadFiles.swift:156`).
  A test races two moves at one name. A volume with no such call takes no new names, per "A volume with no exclusive
  rename takes no new names".
- **The explorer cannot put files on a USB stick** — likelihood: high, impact: medium. ExFAT has no exclusive rename.
  The user accepted that nothing can then be put on an ExFAT volume, with "A volume with no exclusive rename takes no
  new names". M1 read a Mac's SMB share and FAT32 later, and the user's acceptance named neither. Their readings are
  with the Pending override on that decision. The notice says why, the refusal comes before anything changes, and Finder
  still does the job. Amended 2026-12-23; see Decision Log.
- **A copy or move stops part way** — likelihood: medium, impact: high. A full disk, a pulled drive, a stop, or a crash
  can end it, and a half-copied folder that looks whole can cost the user files. Mitigation: "A copy arrives whole or
  not at all" leaves nothing under the final name, and refuses a copy up front when the destination lacks room. A notice
  lists what finished and what did not. Nothing is retried on the next launch, per ADR-03.
- **Finder stops reading the date as an unfinished copy** — likelihood: low, impact: low. The behavior is undocumented.
  Mitigation: no safety rests on it. The staging entry would then show in Finder as an ordinary file under its staging
  name. M16 has the user look at a running copy in Finder.
- **The tab mark changes a tab bar every applet shares** — likelihood: low, impact: medium. Mitigation: the mark draws
  only when an applet reports progress for a tab, no other applet reports any, and M11 runs the other applets' tab
  classes.
- **The free space a volume reports is wrong** — likelihood: low, impact: low. A quota or another writer can make it so.
  Mitigation: a copy that runs out of room removes its staging entry, so the destination is as it was.
- **Widening the contract breaks the waiting close for saves** — likelihood: low, impact: high. A save cut short loses
  the user's edits. Mitigation: the waiting close keeps one implementation, the tests for a save under way keep passing,
  and M12 adds a test with a save and a copy in one pane.
- **A stalled mount hangs a listing** — likelihood: low, impact: medium. Mitigation: file work runs on the explorer's
  own queues, and the pane shows a waiting view with a way out.
- **A very large or very busy folder floods the pane** — likelihood: medium, impact: low. Mitigation: the listing
  arrives in batches, the list reuses its row views, and bursts of change events are merged before a refresh. M3 and M6
  each carry a check with a large fixture.
- **The saved description is hard to change once layouts hold it** — likelihood: low, impact: low. Mitigation: it
  carries a payload version under ADR-06, and an older build keeps a newer payload as bytes.
- **Relaxing the catalog rule lets a later type ship with two alternates and no owner** — likelihood: low, impact: low.
  Mitigation: "Several applets may offer one type below its owner" keeps that case a fault the audit reports.
- **Hidden files are one keystroke from the Trash** — likelihood: medium, impact: low. Accepted: the user chose to list
  every entry, and Move to Trash can be put back.
- **A UI test cannot drive a file drag between panes** — likelihood: medium, impact: low. No UI test drags a file today,
  and no test may drive Finder. Mitigation: package tests drive the drop handler with a pasteboard fixture, a UI test
  drags between two test-owned panes where XCTest allows it, and M16 has the user drag to and from another app.

## Milestones

### M1: Probes

**Status:** DONE

Two facts the design rests on are checked before any applet code.

- A built app lists Desktop, Documents, and Downloads, and the As built block records for each whether macOS prompts,
  refuses, or allows, and what a refusal returns
- A probe writes to a file inside a watched folder, on a local volume and on a network share, and the As built block
  records whether an FSEvents stream reports it
- The probe also records what the stream reports for an added, a removed, and a renamed entry, and for a change deeper
  than the folder
- A probe on APFS, on ExFAT, and on a network share records whether an exclusive rename works, and whether the volume's
  `VOL_CAP_INT_RENAME_EXCL` capability agrees with what the call does
- A probe records the free space a network share reports, beside what the share can in fact hold
- A probe publishes a `Progress` for a file in a folder, and the As built block records whether Finder draws a bar on it
- A probe sets a creation date of 24 January 1984 on a file and on a folder, on APFS and on a network share, and records
  whether it reads back, and whether the modification date must be set too for Finder to grey the entry

**As built:**

No product code changed. Every probe was thrown away after its reading. The readings are from 2026-12-23.

The guest readings are from Tart VMs with macOS 26.6.2. The host readings are from macOS 27.0, on APFS, ExFAT, and FAT32
disk images only. The permission, share, and Finder readings were not repeated on macOS 27.

The share was one kind of network share. One VM served an APFS disk image over SMB with macOS File Sharing, and another
VM mounted it. The two VMs could not reach each other directly, so the host relayed the connection. No other SMB server,
NFS, or AFP was probed.

**Desktop, Documents, and Downloads.** A build of uniterm with a throwaway call added at launch, started with `open`,
with System Integrity Protection on.

- Each of the three folders prompts: "uniterm" would like to access files in your Desktop folder, with Don't Allow and
  Allow. The prompt has no usage text.
- The listing call does not return while the prompt is up. It returns the listing after Allow, and an error after Don't
  Allow.
- After Don't Allow, `opendir` and `open` fail with `EPERM`, errno 1. `contentsOfDirectory` throws `NSCocoaErrorDomain`
  257 over `NSPOSIXErrorDomain` 1. `stat` of the folder still succeeds.
- Later calls, in the same process and after a relaunch, fail at once with no second prompt.
- A network volume prompts too, with "access files on a network volume", and a refusal returns the same errors.
- With System Integrity Protection off, nothing prompted and every listing succeeded. So a VM with it off cannot show a
  refusal.

For M3 and M4, a refused folder shows the message of "A folder that cannot be listed says so, and the pane stays". It
says that macOS has not allowed uniterm to read the folder. It does not offer a bare retry as a fix, since no second
prompt comes. The listing runs off the main thread and shows the waiting view until the prompt is answered. The
permission error from the listing is the sign of a refusal, not `stat`.

For Desktop, Documents, Downloads, and a network volume, the four cases M1 probed, the message points to Privacy &
Security, Files and Folders, in System Settings. M1 did not open that pane. Other protected folders, such as
`~/Library/Mail`, were not probed. Such a folder may need Full Disk Access, show no prompt, and have no switch there.
For those, the message must not send the user to a setting that M1 did not see. Whether allowing a folder in System
Settings takes effect without a relaunch was not measured.

**FSEvents.** A stream with file events on a folder.

- On a local APFS folder, a write, an add, a remove, a rename, and a deeper change each arrived with the entry's path. A
  rename arrived under both names. An entry's flags pile up over its history, so they do not say what just happened.
- ExFAT and FAT32 reported the same five changes. On macOS 27 they also reported a `._` companion file beside some
  entries.
- On the share, changes made by the watching Mac arrived with the entry's path. An add, a remove, and a rename also
  flagged the folder itself `MustScanSubDirs`.
- On the share, an add, a remove, and a rename made by the serving Mac arrived only as a `MustScanSubDirs` event on the
  folder, with no entry name. A change deeper than the folder did not arrive.
- A write made by the serving Mac arrived as a folder event in 3 of 3 tries after the watching Mac had listed the
  folder. It did not arrive in 5 of 5 tries on folders it had not listed. In the first of those folders, a listing after
  the one write showed it. Each of the other two took two writes, and one listing at the end showed both.
- A filter to the folder's direct children alone would drop the serving Mac's events, which name only the folder. See
  the Pending override on "An FSEvents stream and a check on focus keep the listing fresh".

**Exclusive rename.** `renamex_np` with `RENAME_EXCL`, beside the valid and set bits of `VOL_CAP_INT_RENAME_EXCL`.

- APFS: the capability is set. A free name is taken, and a taken name fails with `EEXIST`.
- ExFAT: the capability is valid and clear. A free name fails with `ENOTSUP`, and a taken name with `EEXIST`. They
  agree.
- FAT32: the capability is valid and clear, but a free name is taken, for a file and a folder. A taken name fails with
  `EEXIST`. They disagree. See the Pending override on "A volume with no exclusive rename takes no new names". Whether
  the call there is atomic against another writer was not measured.
- The SMB share: the capability bit is not valid, so it must count as absent. A free name fails with `ENOTSUP`, and a
  taken name with `EEXIST`. The serving Mac's own APFS volume had the capability. So the explorer puts nothing under a
  new name on such a share.
- A volume without the call still answers `EEXIST` for a taken name. So a trial onto a taken name does not show support.

**Free space on a share.** Disk images of 40 MiB and, with an APFS volume quota, 20 MB. The file sharing command offers
no quota of its own.

- The client's `statfs` and `volumeAvailableCapacityKey` matched the server's volume, with the quota too.
  `volumeAvailableCapacityForImportantUsageKey` read 0 on the share, so a room check must not use it.
- The 40 MiB image reported 41,230,336 bytes free. A write on the server itself failed with "No space left" after
  38,797,312 bytes.
- From the client, `write` accepted 2 GiB onto either share with no error. `fsync` and `close` then failed with
  `ENOSPC`. So a copy must treat a failed `fsync` or `close` as a failed copy.

**Finder's progress bar.** `Progress.publish` from a separate process, on entries of an APFS folder that Finder showed.

- Finder drew a bar in icon view and a pie in list view, on a file, a folder, and an empty file, under a staging name,
  with the 1984 date and without it. It moved as the count rose, and went when the progress was withdrawn. A window
  opened after publishing showed it too.
- It needs `kind` set to `.file` and the URL under `fileURLKey`. The operation kind key is not needed. With the URL and
  no kind, no bar showed.

**The 1984 date.** The creation date was set with `setattrlist` and with `FileManager`.

- It read back on APFS, ExFAT, and FAT32, after a detach and attach, and on the share from both Macs. FAT32 read
  08:00:01 back as 08:00:00.
- Finder greys by exactly 1984-01-24 08:00:00 UTC. One second either side, 00:00, and 12:00 did not grey. A guest set to
  Asia/Tokyo gave the same result.
- The modification date need not be set.
- A folder and an empty file were greyed by the date, on APFS and the share. A file that holds data was not, whether or
  not the modification date was set.
- A file that Finder first saw empty stayed greyed in that window after data was written. A reopened window drew it
  normally.
- A file with Finder type `brok` and creator `MACS` was greyed with data in it, on APFS and the share.
- Finder's own folder copy between two APFS volumes gave the folder the 1984 date. Its own file copy gave the file
  `brok`, `MACS`, and a creation date of 1 January 1904, which alone did not grey a file.
- File, Open in Finder did not enter a folder with the date, and did enter a plain one. Whether Finder opens a marked
  file was not measured, because no document opened from Finder in the VM.
- A file that lost the type, got a current date, and was renamed was drawn normally in the open window.
- On APFS, a modification date set earlier than the creation date moved the creation date back with it. M10 restores the
  two dates with that in mind.
- On the share, setting the date failed with "Permission denied" on an entry that another user of the server owned.

### M2: The applet shell

**Status:** DONE

An explorer pane exists, opens from the launcher, and comes back after a relaunch. It shows no listing yet.

- A File Explorer entry in the launcher opens an explorer pane, and `open-pane` and a layout request can name its kind
- The type declares remote-control support, so a program's `open-pane` makes an explorer pane in the directory it names
  and returns the pane's identity
- A program whose read scope does not hold the pane's folder sees neither its title nor its directory in `list-panes`,
  and the check uses the folder's resolved path, so a link inside the scope to a folder outside it is refused
- The catalog lists the type, and the catalog's pinned tables in `AppletCatalogTests` include it
- The pane starts in the directory of the pane it was opened from, resolved off the main thread, and in the home folder
  when there is none
- `currentDirectory` returns the pane's folder with no file-system call, and the contract table in
  `CurrentDirectoryContractTests` includes the explorer
- A terminal pane opened beside the explorer starts in the explorer's folder
- The saved description is payload version 1, and a relaunch restores the pane in its folder
- A description of a newer version, a wrong type, or a corrupt payload is refused, and the pane keeps its exact bytes
- `FileExplorerAppletTests` and `AppletCatalogTests` pass, and the UI classes `FileExplorerUITests` and
  `LauncherUITests` pass

**As built:**

- The pane shows the waiting view while its folder is checked, with Go to Home Folder, and showed nothing otherwise
  until M3 gave it the listing. A check that has not answered is what a stalled mount looks like, so no timer tells the
  two apart. The terminal now shares that view, and keeps its own words.
- A new pane whose folder is gone starts in the home folder, as a terminal does. A restored pane keeps the folder and
  says it cannot be found. M4 gave that message its other ways out.
- A folder that is found is not known to be readable. M3 and M4 take the refusal from the listing, as M1 found.
- The real path was resolved off the main thread when a folder was shown, and again at each focus. M3 made the listing
  give the path, and M6 removed the separate resolve. A click moves the keyboard into the pane without a call to its
  `focus()`, so the pane's view reports taking the keyboard. Until the path is known, and after it fails, no read scope
  holds the folder.
- The explorer checks folders through a resolver of its own, with its own queue and bound, so its paths parked on a dead
  mount hold back no terminal's check. The app builds it beside the one every other applet shares.
  `scripts/check-resolved-directory.sh` allows those two. Its text scan of the app delegate fails a third resolver, one
  built outside the delegate's maker, and a mention of the explorer's resolver other than declaring it, making it, and
  handing it to File Explorer. The script's header names what a text scan cannot see.
- A check still waiting for a slot is withdrawn when the pane closes, and also when Go to Home Folder replaces the
  folder. Another pane that waits on the same folder keeps its place. The explorer
  asks through `checkUnlessCancelled`, and the terminal's checks do as before.
- The `list-panes` check holds for the explorer pane itself. A terminal opened beside it inherits its folder and reports
  it. See `spec/bugs/20261223-a-terminal-opened-beside-a-withheld-pane-tells-a-program-its-folder.md`.
- The pane publishes the selected tab only. It keeps the other saved tabs and writes them back, until M5 shows them.
- The type registered no commands until M4 and M5 added them. A program's capture is refused as a pane that cannot be
  captured, until M15 adds the screenshot.
- File Explorer is the last launcher entry. It has no Command-digit, since nine entries come before it.
- `list-windows` tells nothing of the folder, since every window's title is `uniterm`.

### M3: The listing

**Status:** DONE

- The pane lists every entry of its folder, hidden files included, folders first, then files, each sorted by name
- Each row shows an icon, the name, the modified time, and the size, and a folder and a package show no size. An entry
  that cannot be read is listed with no time and no size. Amended 2026-12-24; see Decision Log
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
- A listing that macOS refuses shows that the folder could not be read, and never shows an empty folder. Amended
  2026-12-23; see Decision Log

**As built:**

- One open of the folder gives a listing its entries and its real path, and both reach the pane together. A program's
  read scope is checked against that path. Until the first entries are in, and after a listing fails, no read scope
  holds the folder.
- Taking the keyboard resolved the folder's path again and listed the folder only when the path led elsewhere. M6
  replaced that: every gain of focus lists the folder, under the same "reading again" state, and the wait on a mount that
  does not answer now shows.
- The picked rows stay picked by name over a new listing.
- The explorer lists folders on a queue of its own, at most 8 at a time. A listing that waits for a slot is withdrawn
  when the pane closes or a move replaces it. One already in the kernel stops at its next entry.
- The pane shows the waiting view until the first entries arrive, and Go to Home Folder works for that whole time.
  With all 8 slots held by listings that do not return, it changes the folder, but home's listing waits too. A large
  folder shows as it arrives, and the status line ends "so far" until it is all read. A listing that stalls
  after its first entries keeps those rows. M4 adds the ways out.
- A listing that fails, at the open or part way, shows no rows. The pane says the folder could not be read, with the
  system's reason. M4 adds the permission message and the ways out.
- A link's time is its own, and so is its size, but a link to a folder or a package shows none. Its target says only
  what kind it is. A dangling link is listed as a file.
- A package is listed as a file and shows no size, and VoiceOver reads none for its row.
- A date after today shows as a date, since a time alone would read as today.
- VoiceOver reads a row from its cells: the name, the kind from the icon's description, the modified time as shown,
  and the size. The full time is the cell's tooltip.
- The name column takes the width the other two leave, so the columns are not resized by hand. Several rows can be
  picked, and M4 opens them.
- The name order moved to `AppletKit`, where the image viewer's listing reads it too.
- The full package suite and the UI class `FileExplorerUITests` were run in the VM.

### M4: Moving through folders and opening files

**Status:** DONE

- Opening a folder replaces the listing with its entries, and Back returns to the folder before it with its picked row
- The path bar shows the path as breadcrumbs with the current folder last, and a click on a breadcrumb goes to that
  folder
- Opening a file asks the host to open it, and it opens in the nearest pane that handles its type
- The keys in "Return opens, and Cmd-Delete moves to the Trash" open an entry and move between folders, and each is
  checked against uniterm's reserved keys
- The arrow keys move the picked row, and typing a name's first letters picks the matching row
- A folder that cannot be listed shows what "A folder that cannot be listed says so, and the pane stays" says, with its
  ways out. A refusal by macOS shows the permission message M1's As built block describes, and names the same setting
  for anything under Desktop, Documents, or Downloads
- Entering a linked folder does what "The path bar keeps a link's own path" says
- Back is in the menu and the palette under the title the browser uses, and it is unavailable with no history.
  Enclosing Folder and Go to Home Folder are in the menu and the palette beside it
- `currentDirectory` follows the shown folder

Amended 2026-12-24; see Decision Log.

**As built:**

- The File Explorer menu holds Back, Enclosing Folder, and Go to Home Folder. Only Enclosing Folder has a key, Cmd-Up.
- The listing handles Return and Enter itself, so no command takes them from another pane. With Command, Option, or
  Control held they do nothing, and a held key opens once.
- A double-click picks the row under the pointer alone and opens it. With Command or Shift held, it opens the picked
  rows when that row is one of them, and otherwise nothing.
- Every way of moving withdraws a folder check or listing that still waits for a slot, not only Go to Home Folder.
  Moving to the folder already shown does nothing while it lists or shows rows. Once its listing has failed, or while
  its check has not answered, the move lists it again, as Go to Home Folder does when home itself failed. A refusal by
  macOS then fails again at once. The message offers no Retry.
- Back returns only to folders that showed rows or were read to the end, and picks the rows picked there. The history
  holds 100 folders, and is not saved. Enclosing Folder and a breadcrumb pick the folder the pane came up from.
- `currentDirectory` changes as soon as a move starts, before the new listing arrives.
- Each move shows the waiting view until the first entries arrive. It offers Back and Enclosing Folder above Go to Home
  Folder. A listing that stalls after its first entries keeps those rows, and the path bar and the menu lead out.
- The message has three forms: the folder cannot be found, macOS has not allowed it, and the system's reason. A refusal
  names the Files and Folders setting for Desktop, Documents, and Downloads, for anything under them, and for a volume
  that is not local. Nothing under the user's Library names it, even on a volume that is not local. M1 probed only the
  three folders themselves and a network share.
- When the path bar has no room, the folders nearest the root move into a "More folders" menu. No button of the bar
  takes the keyboard. Enclosing Folder is the keyboard's way up.
- A path holding `.` or `..` shows the breadcrumbs of its real path once that is known. Until then there is no
  enclosing folder to go to.
- In a pane too small for them, the message and the waiting view scroll under the path bar. While the status line shows
  that a folder that failed is being read again, the message scrolls above that line. The terminal's waiting view does
  not scroll.
- With several rows picked, each picked folder opens in a tab of its own, as M5's As built block says.
- A click below the last row gave the keyboard to the pane, where no key of the listing worked. The UI test found it,
  and it is fixed.
- A row has no Open action of its own for VoiceOver, and none of this was tried with VoiceOver.
- No real macOS refusal was seen. A package test injects one, and the UI test uses a folder with no permissions, which
  reads as "Permission denied".
- The full package suite and the UI classes `FileExplorerUITests`, `DirectoryWaitUITests`, and
  `ShortcutOwnershipUITests` were run in the VM.

### M5: Tabs

**Status:** DONE

- New Tab opens a tab at once in the selected tab's folder, with the terminal's title and key
- Each tab keeps its own folder, Back history, and picked row
- The tab bar hides with one tab and shows with two
- A tab's title is its folder's name, and two tabs whose folders share a name show more of their paths until the titles
  differ
- The tab commands select the next, previous, numbered, and last tab, with the terminal's titles and keys
- The tab menu closes a tab, the other tabs, and the tabs to the right
- Cmd-Shift-T reopens a closed tab in its folder
- The saved description holds every tab's folder and the selected tab, and a relaunch restores them
- A tab's identity is never reused within a launch
- `list-panes` reports each tab and the held directory to a program whose read scope holds the tab's folder, and
  withholds the title and the directory otherwise, by each folder's resolved path
- Opening several picked folders opens each in a tab of its own, as "Several rows can be picked" says. With files picked
  too, the files open through the host and each folder opens in a tab. No notice asks for one folder at a time

Amended 2026-12-24; see Decision Log.

**As built:**

- Each tab holds its own folder, listing, pick, Back history, and scroll position. Its view is made the first time the
  tab is selected, and kept until it closes. Every tab is listed, shown or not.
- The selected tab's listing goes ahead of the others that wait for one of the 8 slots. It takes no slot from a
  listing that runs. A starting pane also asks for the selected tab's folder check first, and checks wait in the
  order they were asked for.
- New Tab, and an `open-tab` that names no directory, start in the selected tab's folder. The explorer checks it
  through its own resolver, so `open-tab` answers at once, and a folder that is gone starts the tab in home. A
  directory the program names is checked by the host, as for any applet.
- A tab's title is worked out from the text of the paths alone. A tab with no more folders to show has its whole path,
  so `/spec` beside `/a/spec` reads `/spec` and `a/spec`. Tabs on one path share a title.
- The pane's title stays the plain folder name. A program is told the plain name too, by `list-panes` and
  `find-tabs`, so a longer title never names a folder outside its read scope.
- A reopened tab takes its former place under a new identity, with no owner, pick, or history. It keeps a folder that
  is gone and says so. The pane holds the last 20 closed tabs while the app runs, and a layout file holds none.
- A relaunch checks and lists every tab's folder. A restored tab keeps a folder that is gone. The payload stays at
  version 1, and a tab whose folder does not change saves exactly what it was given.
- Opening a pick of several rows opens each folder in a tab after the current one, in the listing's order, and selects
  the last. One folder picked among files opens in a tab too. One folder picked alone is entered.
- More than 10 picked folders ask first, and Cancel opens nothing. This is a run best guess that sets a condition on
  "Several rows can be picked". The question counts the files in when there are 10 or fewer. With files picked, it says
  that uniterm then tries to open them, since a file no applet claims does not open. With more than 10 files, the host
  also asks its own question when more than 10 of them can open. The host's contract has no way to join the two.
- A tab a program opened belongs to it until the pane's control changes, as a terminal's does. The mark that hands a
  tab back to the group's owner is held in memory, so none survives a relaunch.
- With one tab the path bar is the pane's top row, and it keeps clear of the host's control badge. Before this, a
  control badge could cover the path. With more tabs, the tab bar makes the room.
- There is no limit on the number of tabs. A hidden tab's real path comes with each listing of it, which its watch
  asks for as a selected tab's does. Selecting it in a pane that holds the keyboard lists it again.
- Nothing was tried with VoiceOver.
- The full package suite and the UI classes `FileExplorerUITests`, `LayoutUITests`, `ShortcutOwnershipUITests`,
  `DataViewerUITests`, `TextViewerUITests`, `ImageViewerUITests`, and `MapViewerUITests` were run in the VM.

### M6: The listing refreshes

**Status:** DONE

- An entry added, removed, or renamed by another program appears, disappears, or changes in the listing without the user
  asking
- A write to a listed file updates its Modified and Size, by the mechanism "An FSEvents stream and a check on focus keep
  the listing fresh" says
- The picked row stays picked across a refresh, and the scroll position holds
- A change deeper than the shown folder causes no refresh
- A folder entered through a link still refreshes
- Gaining focus lists the folder again, so an entry added or removed where no event arrives is caught
- A burst of 1,000 changes produces a bounded number of refreshes, and a test pins the count with a hand-advanced clock
- Only the folders that tabs show are watched, and closing a tab or the pane ends its watch
- A shown folder that is removed switches to what "A folder that cannot be listed says so, and the pane stays" says
- No watch setup or event handling runs on the main thread

**As built:**

Probes first, with throwaway code in the `uniterm-ui` VM, on a stream with file events and the flag that watches the
folder's path.

- A folder removed and made again at the same path was reported as a changed root each time, and changes in the new
  folder arrived on the same stream. While the folder, or its parent, was renamed, only the changed root arrived. Changes
  arrived again once the name was back.
- `hdiutil` ejected a watched disk image without force, so the stream did not hold the volume.
- 100 streams were created and started in 0.05 seconds.
- With the home folder watched while 100,000 files were made deep below it, over about 2 seconds, 100,000 events arrived
  in about 3,360 batches. The receiving process spent 0.09 seconds of CPU. `fseventsd` spent about 3.4 seconds on the
  files with no stream, and about 3.8 with one. The mechanism stays as decided.
- On an NFS mount that the VM served to itself, with the server then stopped, ending a stream returned within 4
  milliseconds. Starting a stream on the dead mount had not returned after 20 seconds. No SMB share was probed.
- A second probe on that mount showed that the start parks in the call that creates the stream, and holds no other start
  back. With one start parked, and then with eight, a stream on a local folder started in 2 milliseconds, reported a new
  file, as did a stream already running, and ended in under 1 millisecond. So a start stays inside its listing's slot.
- Streams started on the mount before its server stopped ended in under 1 millisecond each, with no start parked, one,
  and eight.
- A stream on a folder under `/System/Volumes/Data` reports paths without that prefix, for firmlinked folders and for
  others. A folder reached through a firmlink, such as `/System/Volumes/Data/Users`, is watched as `/Users`, since the
  listing's real path already drops the prefix.
- Ejecting a volume sent an event to a stream on its root, and nothing to a stream on a folder inside it.

What shipped:

- A listing starts the watch once it has opened the folder, before it reads an entry. Both happen in the lookup helper
  of UTERM-089 M4. Starting can block as the open does, so it takes the listing's place, and the "ADR Deviations" entry
  for a parked listing covers it. Amended 2026-12-25; see Decision Log. A move ends the
  watch and makes another. A refresh keeps it, and starts its stream again when the real path changed, or the folder's
  root or mount did.
- Ending a stream is waited for by nothing, on a queue of the watch's helper that ends at most 8 at a time. The pane's
  close therefore does not wait, and a stream that did not end would hold one of those threads. See "ADR Deviations".
  Amended 2026-12-25; see Decision Log.
- An event lists the folder again when it is on the folder or a direct child, or says that events were dropped or the
  root changed, or names a path that is not under the folder. For a folder under `/System/Volumes/Data`, paths are
  compared without that prefix. A change deeper down does not, so a subfolder's Modified
  time waits for the next focus unless an event names the subfolder itself.
- Events are merged until 0.2 seconds pass with none, and for 2 seconds at most. 1,000 at once give one refresh, and one
  each 10 milliseconds for 10 seconds gives five.
- Focus is a click or `focus()` that gives the pane the keyboard, a tab selected in a pane that holds it, and the window
  becoming key while the pane holds it. A click in a pane that already has the keyboard lists nothing. Waking from sleep
  has no trigger of its own.
- One listing of a tab runs at a time. A refresh never cancels it, and one more follows it. A focus during the first
  listing of a folder asks for none. A refresh of a hidden tab waits behind a selected tab's listing.
- "reading again" shows once a refresh has run for 0.5 seconds. ADR-08 still holds: the rows stay and the pane answers,
  and a wait long enough to notice is shown. A word at each refresh of a busy folder would only flicker.
- A refresh that fails replaces the rows with the message, and keeps the pick and the watch, so a folder that comes back
  is listed again. A restored tab whose folder was gone is now such a failed listing, so focus finds it once it is back.
- A refresh moves no saved state. Rows and real path change together, from one open. A refresh that finds the folder at
  another real path while the mouse button is down on the table is taken whole at the release, so a program's read scope
  is never judged on a folder other than the one whose rows show.
- An ejected volume leaves the old rows of a folder inside it, since the watch is told nothing. The next focus lists the
  folder and shows the failure. A lookup that finds the drive gone before then ends its helper, and a focused pane lists
  again at once, or once 60 seconds have passed since it last did so by itself. Amended 2026-12-25; see Decision Log.
- A picked entry that is renamed loses its pick. When the top row in view goes, the next one stays where it was.
- Rows that arrive while the mouse button is down on the table wait for its release. A double-click opens only when both
  clicks landed on the same name.
- A folder that cannot be watched is logged, and only focus lists it again. The pane says nothing of it.
- The names a pick is pruned against are built with the listing, off the main thread. In a debug build in the VM, with
  all of 50,000 entries picked, drawing a refresh that changed a row took 26 to 33 milliseconds on the main thread, and
  an unchanged one 1 millisecond. Pruning the pick took 27 to 34 milliseconds more while it built the names on the main
  thread, and was not measured after they moved off it.
- The resolver of real paths is gone, since each listing gives the path.
- The merging arithmetic is shared with the file watcher of the text and map viewers.
- Nothing was tried with VoiceOver, and no change made by another Mac on a share was seen.
- The full package suite and the UI classes `FileExplorerUITests`, `TextViewerUITests`, and `MapViewerUITests` were run in
  the VM.

### M7: Folders routed to the explorer

**Status:** DONE

- The catalog audit allows several alternates for a type that has an owner, and still reports a type with two owners,
  and a type with alternates and no owner
- The explorer claims `public.folder` as an alternate, the image viewer keeps its claim, and the audit reports nothing
- A folder dropped on the Dock icon or opened from Finder still opens in a terminal
- Open With on a folder offers the explorer, and a saved choice of the explorer sends folders to it
- A folder sent to an explorer pane opens as "A folder sent to an explorer pane opens as a tab" says
- A program's file open of a folder reaches the explorer only when the user saved the explorer as the choice for
  folders. It then follows "A folder sent to an explorer pane opens as a tab", and the program gets the identity of what
  it made
- UTERM-015 carries a "Superseded in part by UTERM-087" marker when its catalog rule changes

**As built:**

- A routed folder is listed with no check before it, as a picked folder's tab is. The listing's own open says that a
  folder is gone or cannot be read, and the tab never gives way to home.
- A folder sent to a pane lands after the selected tab and is selected, and a batch keeps its order. A viewer adds a
  routed file at the end of its bar. See Decision Log, 2026-12-24.
- The walk now takes a file or folder in place in an applet that adds a tab for it, and no longer by the single-source
  swap. No viewer changes. The explorer adopts no swap, so no panel pick and no sent content reaches it.
- A tab that the owner of the pane's group opens with `open-file` carries the mark that an `open-tab` tab does. See
  Decision Log, 2026-12-24.
- With the explorer saved for folders, `uniterm open` and an allowed open from another app make a new explorer pane for
  each folder, as they do for a viewer's files.
- Open With on a folder lists Terminal, Image Viewer, and File Explorer.
- No test drops a folder on the Dock icon or opens one from Finder. A package test pins that the shipped catalog routes a
  folder with no saved choice to a terminal. A person has to try both, with uniterm running and not running, before and
  after saving the explorer.
- A first run of the full package suite in the VM failed in
  `TerminalCommandTests.testClosingTheSessionDuringACopyWritesNothing`, which this change does not reach. Its cause is
  fixed apart from this milestone, and the suite then passed in full. The UI classes `FileExplorerUITests`,
  `FileOpenUITests`, `OpenPanelUITests`, `LaunchServicesOpenUITests`, and `ScriptOpenUITests` passed in the VM.

### M8: Dragging entries out

**Status:** DONE

- A row dragged onto a viewer pane opens its file there
- A row dropped on a pane that takes no files does nothing
- A row dragged to another app arrives as its file
- Every picked row travels in one drag, or none does. A drag of more than 500 rows, one with a name that is not valid
  UTF-8, and one from a folder whose real path is not known carry nothing. A popover beside the pressed row says why,
  and for bad names offers to take them out of the pick
- Starting a drag runs no file-system call of uniterm's own on the main thread. AppKit asks the disk about each dragged
  file there, so a drag starts only once the files have answered a look off that thread, and at most 4 such looks are
  out at once in the app. See "ADR Deviations"

**Pending override:** UTERM-089 M5 changed what the last check describes, and the user has not accepted the change. The
look runs in the lookup helpers, and at most 4 stuck ones are out for each drive, with no total for the app.
Recommended by work-queue (UTERM-089 M5).

Amended 2026-12-24; see Decision Log.

**As built:**

- A row's drag carries its file URL and no plain text. AppKit adds its own older forms of the URL to the drag
  pasteboard.
- The path is the folder's real path with the entry's name, so a link keeps to itself and a link to the folder shown is
  resolved. With no real path, nothing travels. `DescriptorPath.read` now gives no path for one that is not valid UTF-8,
  where it repaired it. The scoped open and the viewers' `open` and `show` commands then refuse such a file.
- Until the next listing, a folder replaced under the same path shows the old rows, while a drag names the new folder's
  entry of the same name.
- A drag from a picked row carries every picked row, and one from another row carries that row alone and leaves the
  pick. Pressing a row and moving now drags it, where it swept a selection before.
- A row whose name is not valid UTF-8 is neither opened nor entered. The status line names what an open left out,
  until the pick or the folder changes. It says such a name has invalid characters.
- A refused drag shows a popover titled "Nothing was dragged", and the status line carries the same words. Only the
  status line is announced, so VoiceOver reads the message once.
- Run best guesses on the popover. It lists at most 5 names, each cut at 80 bytes, and counts the rest. Deselect Them
  takes out every refused name, the counted ones too, found by their bytes. The button is left out when no row would be
  left. An open words a name that is not valid UTF-8 as one with invalid characters, as a drag does.
- The keyboard stays with the listing while the popover shows, so the pane's commands keep working. Escape there closes
  the popover. Return there presses Deselect Them when there is a button, and otherwise opens the pick as always. The
  button takes its first click.
- The names are judged before any look at the files, so a drag refused for them starts no check.
- The popover closes on Escape, a click elsewhere, a new press or drag, a change of the pick, and when its tab or pane
  goes or is hidden, as a zoom of another pane hides it. A close for a tab or pane leaves the keyboard alone. It also
  closes once the listing no longer holds every row of the refused drag, or learns a real path the popover said was
  unknown. It stays through other changes of the folder, and follows its row.
- A click on one of several picked rows picks it alone at its release. AppKit did so about half a second later, and a
  listing redrawn meanwhile cancelled it.
- Another app is offered a copy and a move, and uniterm a copy only. Delete is never offered. uniterm changes no file
  when a drag ends, whatever operation is reported.
- A press and a drag hold the listing's new rows through one mechanism. In the app in the `uniterm-ui` VM, AppKit asked
  for the URLs during `mouseDown`, returned from it, and only then told of the drag. So rows that arrived during the
  press can draw between the two, after the URLs are fixed. The next press drops a drag whose end was never told.
- The look at the files starts when AppKit asks for the first row's URL, which it does only once the pointer has
  moved, so a press that is no drag starts nothing. A package test pins that through the table's own tracking. The
  main thread then waits for the whole look, where one begun at the press had the time until the pointer moved. A
  local drag is no later for it, and a slow volume can be refused sooner.
- The looks run on a queue of the explorer's own, and at most 4 are out at once in the app. A drag of the same paths
  as a look still out, from any tab, waits on that one and starts no other. At that number a drag that needs a new look
  is refused at once, and the line says that earlier drags still wait for files that do not answer. A look that returns
  gives its place back. UTERM-089 M5 replaced this. The lookup helpers make the look, the limit is for each drive, and
  each drag starts a look of its own.
- The lister that every explorer pane shares holds the 0.5 second wait. A debug build raises it from
  `UNITERM_TEST_DRAG_PATIENCE`, so the UI test of 500 rows does not depend on how fast the files answer.
- A new attempt clears the line of the one before, and VoiceOver reads each refusal, also one in the same words. A
  look that did not answer reads "has not answered in time", since a healthy slow share can miss the wait too.
- AppKit calls `canDragRows` with every press, so the first row it asks a URL for decides whether the drag may start.
  After a refusal the table takes no selection until the release, since AppKit reads the rest of the press as a sweep
  over the rows.
- AppKit converts the frames of the dragged rows on several threads at once. That asked each view above the table for
  `isFlipped` off the main thread, which ended the app on a drag of many rows. Those four overrides are now
  `nonisolated`. A package test puts an explorer in a window and reads `isFlipped` off the main thread for every
  view above the table.
- AppKit's calls on each file, probed with an interposed library, run on the main thread: 4 a file. In a drag in the
  VM, the session took 0.07 seconds to start for 500 rows, 0.11 for 1,000, and 0.63 for 10,000, with the longest stall
  of the main thread 0.11, 0.14, and 0.66 seconds. With the URLs held back by a data provider, so that no call ran, the
  items and drag images took 0.04 seconds for 1,000 rows and 0.13 for 10,000. A provider only moves the calls to the
  drop, and its reads in the writing process took 0.4 seconds for 1,000 rows and 37 for 10,000.
- A drag inside uniterm offers a copy only, and the text fields tried take nothing from it. The Questions field refused
  the drop. The browser's address field and the data viewer's filter field passed it to their pane, which opened the
  file. The find bars were not tried.
- A UI test drags rows to a data viewer and to a terminal in one window, and another is refused a drag of 501 rows and
  then drops 500 on a data viewer, whose new tabs show that the drag started. They drag by coordinate, since a drag from
  one element to another released away from the target's middle. Neither tries Escape during a drag, or a drag to
  another app.
- Two more UI tests see the popover of a refused drag stay up after the release, one in each appearance, and keep a
  screenshot of it. One closes it with Escape. The other closes its tab with Cmd-W while the popover shows. No UI test
  reaches the popover with names and its button, since a local disk refuses such names. Package tests do.
- The package tests cannot start a drag. They do drive a click through the table's tracking, with the window ordered
  front far off screen and the release posted from a timer.
- The Dock's Trash was not tried. uniterm offers it no delete. Whether it takes a file from a source that offers a move
  is not documented and not proven. A Trash window open in Finder looks like any other move, and nothing refuses it.
- Left to a person: a drag of one row and of several to Finder and to another app, with Option, with Command, and across
  volumes. Also the Dock's Trash icon and a Trash window, Escape during a drag, the drag image and cursor, and a drag
  from a share that has stopped answering.
- The full package suite and the UI class `FileExplorerUITests` were run in the VM.

### M9: Dropping files in

**Status:** NOT STARTED

A drop moves files within one volume. Copies come in M10.

- Before a drop changes anything, it checks every item: the name is free at the destination, the destination can be
  written, the item is not going into itself, and the volume has the calls the drop needs
- An item that fails a check is refused before any item moves, and a notice names each refused item with its reason
- A test refuses every item of a drop and shows that nothing on disk changed
- Files dropped on the listing move into the shown folder, and files dropped on a folder's row move into that folder
- A row dropped on another explorer pane's listing is taken as a drop
- A row dropped back on its own listing does nothing and posts no notice
- A move within a volume that has no exclusive rename is refused before it starts, with a notice that says why
- A file whose name is taken at the destination is refused, nothing is overwritten, and a notice names each refused file
- Two moves that race for one name leave one winner and one refusal, and a test pins it
- The cursor shows what "The drag cursor shows a move or a copy once the volume is known" says
- A notice says what a finished drop moved, and to where
- A drop of a folder onto itself or into its own contents is refused with a notice, and the check compares resolved
  folders, so a link into the folder is caught
- No drop handling or move runs on the main thread

### M10: Copies

**Status:** NOT STARTED

- Holding Option copies
- A drag whose source allows only a copy is copied, and the source's file stays. A test pins it with a pasteboard
  fixture
- A drop from another volume copies, and a test pins it with an injected volume check
- A copy fills a staging entry in the destination folder and takes its final name only when it is complete, a folder
  included
- Before a copy writes anything, it adds up the size of what it will copy and compares that with the free space the
  destination volume reports. With too little room the copy is refused, and a notice says how much it needs and how much
  is free. A test pins it with an injected figure
- A staging entry is named with the final name, the marker, and a fresh identifier, and does not start with a dot
- A copy of an entry whose name is 255 bytes long stages under a cut name and finishes under the full one
- A user's file whose name only resembles a staging name is never treated as one
- A staging entry carries a creation date of 24 January 1984 while its copy runs, and the finished entry carries the
  source's dates. A test reads both
- A test ends a copy just before the entry takes its final name, and the entry left behind is still under its staging
  name
- A copy that runs out of room part way, though the check passed, stops and removes its staging entry
- A copy treats a failed `fsync` or `close` as a failed copy and removes its staging entry, and a test injects the
  failure at each
- The finished entry carries the source's dates when the source's creation date is later than its modification date, and
  a test pins it
- A test ends a copy at a full disk, at a stop, and at a crash, and in each nothing is left under the final name
- A copy or a promise onto a volume that has no exclusive rename is refused before the copy starts, with a notice that
  says why
- A notice says what a finished copy copied, and to where, and what a stopped one did and did not finish
- No copy runs on the main thread

Amended 2026-12-23; see Decision Log.

### M11: Copy progress, and copies that wait

**Status:** NOT STARTED

- While a copy or move runs, the pane shows what it is working on, and reports that it is running something
- The status line counts items and bytes done of the total, and the staging row shows a bar and a percentage
- The copy publishes its progress on the staging entry, and withdraws it when the copy ends, stops, or fails
- A second copy onto the same volume waits for the first, shows as waiting, and starts when the first ends. Two copies
  onto different volumes run at once
- A second copy is refused at the drop when the volume cannot hold it and what the copies ahead still need, and a test
  pins it with injected figures
- Stopping a waiting copy removes it, and the next one starts in its turn
- The staging row's bar shows in a second pane that lists the same folder
- With another tab selected, the status line still shows the pane's copy, and the tab that started it carries the mark
- With several copies, the status line counts them, and its list gives each a stop that ends only that copy
- The tab bar draws the mark only for a tab whose applet reports progress, and the UI classes for the other applets'
  tabs still pass

### M12: The close that waits

**Status:** NOT STARTED

- A close of a tab, the pane, or the window, and a quit, wait while a copy or move runs, with Cancel and a stop
- The explorer lists and stops its copies and moves through the same contract members and the same host code as a save
  under way. Where those name saves only, they are widened in place. No second waiting close exists beside the first
- The tests that cover a save under way still pass, and a test closes one pane that holds both a save and a copy under
  way
- A stop returns at once, even when the copy is stuck on a mount that does not answer
- A quit that stops a copy does not wait for the staging entry's removal, and an entry left behind is handled as "A
  staging entry left behind is marked, with an offer to remove it" says
- The staging entry of a copy still running, in this pane or another, is never treated as left behind
- UTERM-083 carries a "Superseded in part by UTERM-087" marker on "The applet contract for saves under way"

### M13: File promises

**Status:** NOT STARTED

- A dropped file promise is handled as "A drop takes a file promise" says
- The other app writes a promised file into a staging folder, and the explorer places it by the same rules as any copy
- A promised item shows as pending until it arrives, and a notice reports a promise that has not arrived by the timeout
- A promise onto a volume that has no exclusive rename is refused before the other app is asked to write

### M14: Rename and Move to Trash

**Status:** NOT STARTED

- Rename edits the picked entry's name in its row, and the row keeps its place in the sort order after the change
- A rename to a taken name, an empty name, or a name with a slash is refused in the row, with the reason
- A rename on a volume that has no exclusive rename is refused before it starts, with a notice that says why
- Cmd-Delete while a name is being edited deletes text and never trashes the entry
- A rename that changes only letter case, such as `Report.txt` to `report.txt`, works on a case-insensitive volume
- Move to Trash moves every picked entry to the system Trash, and the entries can be put back from the Trash in Finder
- Rename and Move to Trash sit in the menu, the palette, and a row's menu, under the same titles
- Each is unavailable with no row picked, and Rename is unavailable with several picked
- The keys in "Return opens, and Cmd-Delete moves to the Trash" are bound, and each is checked against uniterm's
  reserved keys
- Undo does what "Undo reverses a move, copy, rename, or Move to Trash" says
- An undo that would overwrite or lose a file, because the files changed since, is refused with a notice, and a test
  pins it
- An entry that cannot be renamed or trashed posts a notice that says why
- No rename or Trash call runs on the main thread

### M15: Screenshot, inspector, and docs

**Status:** NOT STARTED

- The screenshot commands capture an explorer pane and a tab
- A program's capture of an explorer pane is refused with `outside-read-scope` when its read scope does not hold the
  pane's folder, by its resolved path
- A capture of an explorer pane blanks the titles of tabs the program may not read
- A capture draws each remaining tab under its plain folder name, never the longer title that names a parent folder
- The Pane Inspector shows the explorer's tabs and their folders, and publishes no folder listing
- `README.md` and `docs/glossary.md` name the File Explorer among the applets, and `docs/scripting.md` lists it among
  the applets with tabs and says what a folder open does when the explorer is the choice
- `docs/glossary.md` says what a staging entry is, and that it carries the date Finder reads as an unfinished copy, with
  a note that Finder does not document the date
- The "File explorer applet" section leaves `spec/ideas.md`

Amended 2026-12-24; see Decision Log.

### M16: The user's check

**Status:** NOT STARTED

- The user browses, opens files, and uses tabs in a built app, and confirms the layout and the icons
- The user drags entries to another app and from another app, with and without Option, and across volumes
- The user starts a large copy and looks at the destination folder in Finder, and confirms the staging entry is greyed
  out while it runs and the finished entry is not
- The user renames and trashes entries, and confirms the keys
- The user confirms in Finder that the greyed staging entry carries a progress bar while the copy runs, and that the bar
  and the grey both go when it finishes
- The user confirms the status line during a copy: the item count, the bytes done of the total, the bar, and Stop
- The user confirms the bar and the percentage on the staging row, in the pane that started the copy and in a second
  pane that lists the same folder
- The user switches to another tab during a copy, and confirms the mark on the tab that started it and that the status
  line still shows the copy
- The user focuses another pane during a copy, and confirms the explorer's status line still shows it
- The user drops a second batch onto the same volume, and confirms it shows as waiting, starts in its turn, and has its
  own Stop in the list of copies
- The user drops a batch too large for the room that is left, and confirms it is refused at the drop with a notice that
  says how much is needed and how much is free
- The user stops a copy part way, and confirms nothing is left under the final name or the staging name
- The user closes the pane and quits during a copy, and confirms the wait, Cancel, and the stop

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
  screenshot, which "What the ADRs require of the explorer" now forbids, with checks on M2, M5, and M15. The close
  question gained the option that waits, as UTERM-083 does. M5's `list-panes` check contradicted M7's and is
  corrected. A check on M8 needed M9, and one on M3 needed M4, and both moved. UTERM-083 joined the dependencies.
  Dropping on a tab left M8, since no decision covers it. The implementation findings are checks on M2, M3, M9, and
  M14.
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
  M9, and M15.
- 2026-12-22: The closing re-check held all three changes and converged, after three passes. Its implementation
  findings are checks on M9 and M14.

- 2026-12-22: The user set the safety of the user's files as the first rule of every file operation. An unsafe step is
  refused, not done a less safe way, and the refusal comes before anything changes where that can be known.
- 2026-12-22: The user chose a copy that fills a staging entry and takes its name only when complete, with a refusal up
  front when the destination lacks room. That settles "What an interrupted copy leaves behind". What the listing does
  with an entry a crash leaves stays open, as a question of its own.
- 2026-12-22 (addition): The user chose that a close or quit waits while a copy or move runs, with Cancel and a stop,
  and that the waiting close keeps one implementation shared with saves, refactored where needed. It adds a stop
  control, widens UTERM-083's contract, and lists a deviation from ADR-05 P2.
- 2026-12-22 (new-proposal): The ADR-05 P4 deviation is listed with it. A stop cannot end a call parked in the kernel,
  which UTERM-083 lists for its own writes.
- 2026-12-22 (addition): The user chose to relax the catalog rule to one owner per type, with any number of alternates
  below it. The image viewer keeps its folder claim, so UTERM-006 is no longer impacted.
- 2026-12-22 (new-proposal): On volumes with no exclusive rename, the recommendation moved from reserving the name to
  refusing the step. Two things changed it. The user's safety rule ranks the option with no loss window first. And the
  reservation does not stop a program that saves by renaming its own file over the name, so it narrows the window
  without closing it. The volume reports the capability, so the refusal can come before a drop starts.
- 2026-12-22: M9 is split into M9, for drops that move, and M10, for copies and the waiting close. Later milestones
  moved up by one. Entries above name milestones by their new numbers, and "M9" in them covers M9 and M10.

- 2026-12-22: The user chose that a volume with no exclusive rename takes no new names from the explorer, which settles
  "How an entry gets its final name on a volume with no exclusive rename". The user accepted that nothing can then be
  put on an ExFAT volume. M1's probe of a name reservation is dropped with the option that needed it.
- 2026-12-22: The user accepted the ADR-05 P4 deviation. A call parked in the kernel is outside uniterm's control.

- 2026-12-22 (addition): The user chose that a staging entry carries Finder's date for an unfinished copy, 24 January
  1984, beside the staging rule, and that uniterm documents its reliance on that undocumented date.

- 2026-12-22 (new-proposal): The staging entry's name is a new open question. The downloads' hidden name would keep the
  entry out of Finder, where the user wants it seen.

- 2026-12-22: The user chose a visible staging name built from the final name, a marker, and a short identifier, in
  place of the downloads' hidden form.

- 2026-12-22: The user settled the open questions. A routed folder opens as a tab. An FSEvents stream and a look on
  focus keep the listing fresh. Several rows can be picked. The drag cursor shows a move or a copy once the volume is
  known. Return opens and Cmd-Delete trashes. A folder that cannot be listed says so and the pane stays. The path bar
  keeps a link's own path.
- 2026-12-22 (addition): The user chose that Undo reverses a move, copy, rename, or Move to Trash, that a drop takes a
  file promise, and that a staging entry left behind is marked with an offer to remove it.
- 2026-12-22: Pending override answered by the user, on "Entries drag out, and files drop in". The user's earlier choice
  was that a drop moves the files. The user now chose that a drop moves only when the drag's source allows a move, and
  copies otherwise.
- 2026-12-22: Pending override answered by the user, on "Programs get no command that changes files". The earlier text
  said a program opens a folder in the explorer through its existing file open. The user chose the corrected text, which
  names `open-pane`. Programs still change no files.

- 2026-12-22 (new-proposal): How a copy shows its progress is a new open question. The draft said only that the pane
  shows what it is working on.

- 2026-12-22 (addition): The user chose that a copy shows its amount in the status line and on the staging row, and
  publishes its progress to Finder.
- 2026-12-22 (new-proposal): Two questions follow from it and are open: how copies that overlap in time run, and where
  progress shows when the user looks at another tab or pane.

- 2026-12-22: The user chose that copies onto one volume run one at a time, with a space check at the drop that counts
  the copies ahead.
- 2026-12-22 (addition): The user chose that progress follows the copy: the staging row in every listing, the pane's
  status line on every tab, a list with a stop for each copy, and a mark on the tab. The mark changes the shared tab
  bar.

- 2026-12-22: M10 is split into M10 for copies, M11 for progress and waiting copies, M12 for the close that waits, and
  M13 for file promises. Later milestones moved up by three, and entries above name them by their new numbers.

- 2026-12-22: The user accepted the proposal, with every question settled.

- 2026-12-22: Scheduled as M1-M2, M3-M6, M7-M8, M9, M10-M12, M13-M15, and M16 in queue.md.

- 2026-12-23 (M1 implementer, override pending): on "A volume with no exclusive rename takes no new names", M1 found
  that FAT32 reports no exclusive rename though the call worked there. The recommendation is to follow the capability.
  M1 also found that a Mac's SMB share has no exclusive rename. The readings are in M1's As built block. The decision's
  text is unchanged, including its sentence that FAT32 and network shares are not yet probed, which M1 has now answered.
- 2026-12-23 (M1 probes): The risk on USB sticks said FAT32 and network shares were not yet probed. It now states what
  M1 found. It keeps the user's acceptance to ExFAT, which is what the user accepted, and points to the Pending override
  for the readings of an SMB share and FAT32.
- 2026-12-23 (M1 probes): The reading of an SMB share under "An FSEvents stream and a check on focus keep the listing
  fresh" is recorded in M1's As built block. The decision's text is unchanged, including its sentence that a network
  share has not been probed, which M1 has now answered.
- 2026-12-23 (M1 probes): The reading on Finder's progress bar, for "A copy shows how much is done, in the pane and in
  Finder", is recorded in M1's As built block. The decision's text is unchanged, including its sentence that the bar is
  not yet checked, which M1 has now answered.
- 2026-12-23 (M1 implementer, override pending): on "An FSEvents stream and a check on focus keep the listing fresh",
  the recommendation is that the filter also keeps an event on the watched folder itself, and lists the folder again. A
  share reports another Mac's add, remove, or rename only that way. The decision's text is unchanged until the user
  answers.
- 2026-12-23 (M1 probes): The risk on Desktop, Documents, and Downloads said nothing had checked what a listing does
  there. It said the likelihood was rated higher for that reason, and that M1 would probe it. The risk now states what
  M1 found. Its ratings are unchanged.
- 2026-12-23 (M1 implementer, override pending): on "A staging entry carries the date Finder reads as an unfinished
  copy", M1 found that the date greys a folder or an empty file, and not a file that holds data. The decision's
  statement that Finder greys any entry with the date does not hold on macOS 26.6.2, and nor does its statement that
  Finder's copies set the date, for a single file. The recommendation is to add Finder's `brok` and `MACS` marks to a
  staging file. The decision's text is unchanged until the user answers.
- 2026-12-23 (run best guess): M3 gains a check that a refused listing never shows an empty folder. M4's check on a
  folder that cannot be listed said only that it shows what the decision says, with its ways out. It now also asks for
  the permission message. The permission risk said "M1 probes each folder in a built app before the listing work starts,
  and records what the pane must show for a refusal", and its mitigation now names these two checks.
- 2026-12-23 (run best guess): M10 gains a check that a failed `fsync` or `close` fails the copy, since M1 saw `write`
  accept 2 GiB onto a full share. It gains a check on the dates of a source created later than it was modified, since M1
  set the two dates in one order only.
- 2026-12-23 (run best guess): "What the ADRs require of the explorer" says file work runs on queues of the explorer's
  own. M2's folder check first ran on the app's shared directory resolver, where explorer folders parked on dead paths
  would have queued every terminal's check behind them. The app now builds a second resolver for the explorer alone.
  UTERM-050 says the app has one resolver. The resolved-directory guarantee it rests on holds for both, since both are
  the same type and each checks before it makes one.
- 2026-12-23 (run best guess, for the user to rule on): "ADR Deviations" gains an ADR-05 P4 entry for a folder check or
  real-path resolve parked in the kernel when the pane closes. The accepted P4 deviation covers only a call parked when
  the user stops a copy or move.
- 2026-12-23 (review fix): A pane's check or resolve that still waited for a slot started after the pane closed, and a
  check also after Go to Home Folder. Both are now withdrawn. The run's P4 entry under "ADR Deviations" said such a
  call "returns after the close. uniterm cannot end the call, so it is neither bounded nor visible. Its answer is
  dropped. The terminal's directory check behaves the same way." A hard mount may never answer, and the entry now says
  so and covers only a call in the kernel.
- 2026-12-23 (review fix): "Impacts" gains UTERM-050, whose "one resolver" the explorer's second resolver supersedes in
  part. M10 carried two amendment markers and now carries one, for both of its amended checks.
- 2026-12-23: Pending override answered by the user, on "An FSEvents stream and a check on focus keep the listing
  fresh". The user's earlier choice, on 2026-12-22, filtered the stream to the folder's direct children. The user now
  chose that the filter also keeps an event on the folder itself, and that such an event lists the folder again. The
  decision also said that a network share had not been probed. It now states what M1 found.
- 2026-12-23: The user accepted the ADR-05 P4 deviation for a folder check or real-path resolve parked in the kernel
  when the pane closes, which the M2 run had added as a best guess. The user also widened it to a listing. The entry
  said only "a folder check or a real-path resolve", and gave no count of the calls that can be parked.

- 2026-12-23 (M3 implementer, override pending): a package shows the size of its directory entry, as "One view: a list
  of one folder" says, since only a folder shows none there. That size says nothing about what the package holds. A
  Pending override on the decision recommends no size for a package.
- 2026-12-23 (run best guess): M3's check said "Each row shows an icon, the name, the modified time, and the size, and
  a folder shows no size". It now adds that an entry that cannot be read shows no time and no size, since there is
  nothing to show. A folder that can be listed but not searched gives names only, and its entries are listed that way,
  so it never looks empty.
- 2026-12-23 (run best guess, for the user to rule on): M3 adds an ADR-07 deviation under "ADR Deviations", which held
  no entry for ADR-07. At most 8 listings run at once, shared by every explorer pane, so 8 that never return make every
  later one wait.
- 2026-12-24 (run best guess, addition): M4 adds Enclosing Folder and Go to Home Folder to the File Explorer menu and
  the palette. M4's check said "Back is in the menu and the palette under the title the browser uses, and it is
  unavailable with no history". It now adds that the two others are beside it. Enclosing Folder carries Cmd-Up, which
  "Return opens, and Cmd-Delete moves to the Trash" already gave it. Go to Home Folder is the addition, since "A folder
  that cannot be listed says so, and the pane stays" asked only for a way out to the home folder. A button alone would be
  gone as soon as the listing shows.
- 2026-12-24 (run best guess): M4's check on a refusal said "A refusal by macOS shows the permission message M1's As
  built block describes". The message now names the same setting for anything under Desktop, Documents, or Downloads,
  since macOS asks for those folders' contents. M1 probed only the folders themselves.
- 2026-12-24 (run best guess): opening several picked rows with a folder among them opens the files, enters no folder,
  and posts a notice. "Several rows can be picked" opens each folder in a tab, which arrives with M5.
- 2026-12-24 (run best guess): Back returns only to a folder that showed rows or was read to the end, so a folder the
  user only passed through while it loaded or failed is not a step. The history holds 100 folders.
- 2026-12-24 (run best guess): M5 gains a check that opening several picked folders opens each in a tab of its own. "Several
  rows can be picked" says so, and no M5 check carried it. It replaces the notice M4 shows.
- 2026-12-24 (run best guess): a move to the folder already shown lists it again once its listing has failed. Without
  this, Go to Home Folder did nothing when home itself could not be read. The message still offers no Retry.
- 2026-12-24 (run best guess): a double-click with Command or Shift held builds a pick, so it opens the pick only when
  the row under the pointer is in it.
- 2026-12-24: Pending override answered by the user, on "One view: a list of one folder". The text said "Each row is one
  entry, with an icon, its name, its modified time, and its size. A folder shows no size." The user now chose that a
  package shows no size either, since blank is better than inaccurate.
- 2026-12-24 (run best guess): a link to a package shows no size, as a link to a folder shows none. M3 showed the
  link's own size, a few bytes that read as the app's.
- 2026-12-24 (run best guess): the ADR-07 deviation now covers the explorer's folder checks too, since a restored pane
  checks every tab's folder.
- 2026-12-24: The user accepted the ADR-07 deviation for now, folder listings and folder checks alike. Eight that never
  return hold up every later one in the explorer.
- 2026-12-24 (run best guess): the ADR-17 line under "What the ADRs require of the explorer" read "\"New Tab\", \"Back\",
  \"Rename\", and \"Move to Trash\"". It now names Enclosing Folder and Go to Home Folder, which M4 added to the menu.
- 2026-12-24 (run best guess): opening more than 10 picked folders asks first, at the number the host asks about files.
- 2026-12-24 (run best guess): one folder picked among files opens in a tab, and one folder picked alone is entered.
- 2026-12-24 (run best guess): a program is told a tab's plain folder name. A title that shows the folders above would
  name a folder the program may not read.
- 2026-12-24 (run best guess): the mark that hands a program's tab back to the group's owner is not saved, since the
  payload stays at version 1.
- 2026-12-24 (run best guess): a reopened tab comes back with no pick and no history, and a folder that is gone stays.
- 2026-12-24 (run best guess): the ADR-05 P4 entry under "ADR Deviations", which the user accepted, said "a folder check,
  a real-path resolve, or a listing". M6 removed the real-path resolve, since focus now lists the folder. The entry
  names the two calls that remain, and nothing else in it changed.
- 2026-12-24 (run best guess): "What the ADRs require of the explorer" said "Each state that waits shows that it waits".
  A refresh keeps the rows on screen and says "reading again" only after 0.5 seconds, since a word that came and went at
  each refresh of a busy folder would only flicker. The line now names the delay.
- 2026-12-24 (run best guess, for the user to rule on): "ADR Deviations" gains an ADR-05 P4 entry for the end of a
  folder's watch. The accepted entry covers folder checks and listings only.
- 2026-12-24 (run best guess): the entry on the end of a folder's watch said it runs after "its tab or pane has closed,
  or has left the folder". ADR-05's close is the pane's close, so the entry now names that alone. It adds that ADR-07 is
  met, since nothing waits on an end. It still waits for the user's ruling.
- 2026-12-24 (run best guess): the ADR-07 line under "What the ADRs require of the explorer" said "A very large folder is
  listed in batches with bounded memory." Only the batches in flight are bounded, and every entry of a listing is kept,
  for every tab. The line now says so.
- 2026-12-24 (run best guess): the ADR-02 line there said "nothing addresses a tab by its position", which Select Tab 1
  to 9 does. ADR-02 asks that a program name a tab by identity, and the line now says that. The saved description still
  marks the selected tab by its position, in the envelope the viewers share.
- 2026-12-24 (run best guess): M15 gains two checks on a capture. It blanks the titles of tabs the program may not read,
  and it draws each remaining tab under its plain folder name. A longer title names a parent folder, which the program
  may not read.
- 2026-12-24 (run best guess): a tab that the owner of the pane's group opens with `open-file` is marked, as one it
  opens with `open-tab` is, so a change of control hands it back. The explorer is the first applet with marked tabs that
  also takes a routed source as a tab, and `docs/scripting.md` promises a member hands over the tabs the group's
  controller opened.
- 2026-12-24 (run best guess): two lines of decisions the user made are read as follows, and their text stands. Under
  "A folder sent to an explorer pane opens as a tab", "A program's open that names no pane is refused" means a script's
  `open-file`. `uniterm open` and an allowed open from another app make a new explorer pane, since that is what the
  same line does for the viewers it compares the explorer with. Under "Several applets may offer one type below its
  owner", "A type with alternates and no owner stays a fault" means two or more alternates. The reason given there is
  that only a tiebreak could pick one, and a lone alternate needs none.
  A routed folder's tab also follows a choice the decisions do not make. It lands after the selected tab and is
  selected, as the explorer's other new tabs are, though a viewer adds a routed file at the end of its bar.
- 2026-12-24: Decided by the user. A file dragged from the explorer to another app may be moved or copied. The app that
  takes the drop does the work, and undoing it is that app's.
- 2026-12-24 (run best guess): a drag carries the folder's real path with the entry's name. The typed path may hold a
  link that another program points elsewhere, and the taking app would then move another file of the same name. With no
  real path known, nothing travels.
- 2026-12-24 (run best guess, override pending): a name that is not valid UTF-8 is shown repaired, and the repair may
  name another file, so its row does not travel, and it is neither opened nor entered. The status line names it.
  "Several rows can be picked" says a drag and an open act on every picked row, and "The safety of the user's files comes
  first" ranks above it here.
- 2026-12-24 (run best guess): M8's check "Every picked row travels in one drag" now names the rows that stay behind. Its
  check "Starting a drag runs no file-system call on the main thread" now says uniterm's own calls, since what AppKit
  does with a file URL cannot be shown.
- 2026-12-24 (run best guess): a drag from a row that is not picked carries that row alone and leaves the pick, as AppKit
  does. Pressing a row and moving drags it, in place of sweeping a selection.
- 2026-12-24 (run best guess): a drag offers another app a copy and a move and no link, and offers uniterm a copy only
  until a drop can move. It offers no delete. Whether the Dock's Trash then refuses it was not tried.
- 2026-12-24 (run best guess): the drag carries the file URL and no plain text, since a name with a newline pasted into a
  shell would run as a command.
- 2026-12-24 (run best guess, override pending): a drag carries at most 500 rows, and one of more is refused whole. It
  starts only once the folder and its files have answered a `stat` off the main thread, waited for at most 0.5 seconds.
  "ADR Deviations" gains an ADR-08 entry for what is left, for the user to rule on. A data provider was not used, since
  it moves AppKit's calls to the drop and reads far more slowly, and a file promise cannot serve a move.
- 2026-12-24 (run best guess): M8's checks on every picked row and on starting a drag now give the limit and the look
  off the main thread.
- 2026-12-24 (run best guess): a descriptor's real path that is not valid UTF-8 is no path, in place of a repaired one
  that a scope check could judge and a viewer open.
- 2026-12-24: the risk "A slip during a drag moves the user's files" gave Undo as the mitigation of every drag. It now
  gives it for a drop on the explorer only.
- 2026-12-24 (run best guess): the look at a drag's files starts once the pointer has moved, not at the press. A press
  that is no drag then parks no thread on a dead mount. The main thread waits for the whole look for it.
- 2026-12-24 (run best guess): at most 4 such looks are out at once in the app, on a queue of the explorer's own, and a
  drag beyond that is refused as one that has not answered. A queue alone would not help, since it draws on the threads
  the whole app shares. M8's check on starting a drag now names the number.
- 2026-12-24 (run best guess): a refused drag or open is announced at each attempt, a new drag clears the line of the
  one before, and the words are "has not answered in time", in place of "is not answering".
- 2026-12-24 (run best guess, for the user to rule on): the ADR-08 entry under "ADR Deviations" now names the wait for
  the look, what a receiver reads, and a slow mount that answers. The answer of the look is no longer old when the
  button was held, since the look starts at the drag. "ADR Deviations" gains an ADR-05 P4 and ADR-07 entry for a stuck
  drag look.
- 2026-12-24: "Entries drag out, and files drop in" now says what the user decided on this day: a file dragged to another
  app may be moved or copied, the app which takes the drop does the work, and undoing it is that app's.
- 2026-12-24 (run best guess): a drag refused because 4 looks are out now says that earlier drags still wait for files
  that do not answer. The words of a late look blamed the current folder, which had not been asked.
- 2026-12-24 (run best guess): a look still out is not started again, from any tab of the app. Each tab had remembered
  its last look only, so a drag of one row, another, and the first again started the first look twice.
- 2026-12-24 (run best guess, override pending): the pending override under "Several rows can be picked" now also names
  the refusal of a drag whose files do not answer in time, and of drags while 4 looks are stuck.
- 2026-12-24 (run best guess, for the user to rule on): the entry under "ADR Deviations" on AppKit's lookups now names
  ADR-07 beside ADR-08, since a hang there takes every pane. The entry on a stuck look now gives the cap, not the queue,
  as the reason that the rest of the app is unaffected.
- 2026-12-24: ADR candidate (cuts across the system): uniterm never repairs a name or path and then judges or acts on
  the repaired text. It holds for the read scope, script input files, and the explorer's open and drag, and it replaces
  repair that had shipped. Written as ADR-19 on 2026-12-24, proposed, as part of a wider rule: uniterm acts on exactly
  what was meant, or on nothing. On 2026-12-25 the user had ADR-19 cut back to this candidate alone, as "Exact File
  Names", after a review found the wider rule unsound, and accepted it. Found in UTERM-087 M8.
- 2026-12-24: The user accepted the ADR-07 and ADR-08 deviation for a drag, with the hang that is left when a mount dies
  after the check.
- 2026-12-24: The user approved new words in the accepted ADR-05 P4 entry on folder checks and listings. It said that a
  waiting check is withdrawn when Go to Home Folder replaces it. Any later move replaces it.
- 2026-12-24: The user decided that the ADR candidate on repaired names becomes an ADR, once the places outside the read
  scope that still repair a name are fixed.
- 2026-12-24: The user accepted for now the ADR-05 P4 entry on the end of a folder's watch, and the ADR-05 P4 and ADR-07
  entry on a stuck drag check. A helper process that uniterm can end gets a proposal of its own.

- 2026-12-24: Pending override answered by the user, on "Several rows can be picked". The text said "A drag, Move to
  Trash, and an open act on every picked row." The override left a row whose name is not valid UTF-8 out of a drag,
  named it in the status line, and dragged the rest. The user chose that a drag is all or nothing, with a popover that
  says why, names with invalid characters shown in it with a Deselect Them button, and the same popover with no button
  for more than 500 files, no answer in time, four checks stuck, and an unknown real path. The status line and
  VoiceOver still say it. M8's checks and As built block now say so.
- 2026-12-24 (run best guess): the popover has no button when no row would be left, and lists at most 5 names, counting
  the others. An open words such a name as one with invalid characters too. M8's As built block records these.
- 2026-12-24 (run best guess, override pending): the override's part on an open was not part of that answer, so it
  stays under "Several rows can be picked". An open still leaves such a row out, opens the rest, and names it.
- 2026-12-25: Pending override answered by the user, on "Several rows can be picked". The text said "A drag, Move to
  Trash, and an open act on every picked row." The override left a row whose name is not valid UTF-8 out of an open,
  opened the rest, and named it in the status line. The user chose the override. An open changes no file, so a row left
  out does no harm, and one bad name does not hold back the others.
- 2026-12-25: Evidence that ADR-19 cuts across the system. A review traced the places that refuse or mark a name they
  cannot keep exactly: the explorer's open and drag, reads that a scope limits, the image viewer's folder listing,
  images in Markdown documents, the `uniterm` command and script input files, controller packages, the paths of
  running programs, and inherited search paths. UTERM-089 plans one more, for names sent to its helper. Not every place
  that acts on a file by name was listed and checked.
- 2026-12-25: ADR candidate (cuts across the system): when the file, row, or other item that was chosen has changed or
  gone by the time uniterm acts, uniterm stops or asks again, and does not act on what took its place. It was part of
  ADR-19 until the user had that cut back. Undecided: it must first say what counts as the same file, and three open
  bugs that need a design call bear on it.
- 2026-12-25 (run best guess, override pending): UTERM-089 M3 moved the explorer's folder checks and listings to the
  lookup helpers. "Impacts" said of UTERM-050 that "The explorer checks its folders through a second" resolver, and now
  says that the app has one resolver again. The ADR-05 P4 entry on folder checks and listings, and the ADR-07 entry on
  eight parked calls, no longer describe what happens. The user had accepted the first on 2026-12-23 and 2026-12-24, and
  the second for now on 2026-12-24. Their text stays, and a Pending override line beside each says what M3 changed. Part
  of that is narrower and part is wider. A stuck listing or check no longer holds back other drives. Watch starts can
  park 8 for each mount point with no total. The listings, checks, and link lookups of one drive share 6 places, where
  listings and checks had 8 each.
- 2026-12-25 (run best guess, override pending): on "Every entry is listed, folders first, sorted by name", a link whose
  kind is not known yet sorts among the files and moves once its drive answers. The text stays, since the user decided
  it on 2026-12-22.
- 2026-12-25 (run best guess): "What the ADRs require of the explorer" said of ADR-07 that "file work runs on queues of
  the explorer's own, so a call that hangs on a stalled mount cannot starve another applet". Listings, folder checks,
  and link lookups now run in the lookup helpers, where the applets on one drive share its places.
- 2026-12-25: UTERM-089 M4 moved each folder watch into the lookup helpers. Three M6 as-built lines changed. They said
  that uniterm started a watch in the listing's slot, that streams ended "on a queue that ends at most 8 at a time",
  and that only the next focus lists a folder on an ejected volume.
- 2026-12-25 (run best guess, override pending): in "ADR Deviations", the Pending override lines on a parked check or
  listing and on eight parked listings now say what M4 changed. The entry on the end of a watch gained one. The accepted
  text of each is unchanged.
- 2026-12-25: UTERM-089 M5 moved the check of dragged files into the lookup helpers. An M8 as-built line now says so.
  The entry on a stuck drag check, "Several rows can be picked", and an M8 check each gained a Pending override line.

## References

- ADR-03: restored state never runs a program
- ADR-05: P4, work kept alive after close is bounded and visible
- ADR-06: P1, an applet owns its saved state
- ADR-18: P2, saved state a build cannot read is kept as written
- `docs/saved-state.md`: when an applet's saved state takes a new version
- ADR-07: a failure in one part ends at most that part
- ADR-08: the main thread never waits on work whose duration uniterm does not bound
- ADR-14: P8, one granted power never silently grants another
- ADR-17: P1, the same action reads the same everywhere
- ADR-19: uniterm acts on a file by the exact name it was given, or refuses
- UTERM-050 "Motivation": the stalled-mount hazard a directory check carries
- UTERM-062: the tab store and the closed-tab record the viewers share
- UTERM-083 "The applet contract for saves under way": the contract this proposal widens
