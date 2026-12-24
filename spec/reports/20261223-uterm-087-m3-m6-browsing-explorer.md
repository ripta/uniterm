# UTERM-087 M3 to M6: A File Explorer That Browses

<!-- session-report owner: 394030fe-0087-40c5-8182-afb4fc2574a4 -->

Work-queue run started 2026-12-23 with this row. UTERM-087 M7-M8 joined it on 2026-12-24. This report carries the run
state. UTERM-087 adds an applet that lists a folder. M1 and M2 left an empty pane that holds a folder. This row makes it
list, move through folders, hold tabs, and refresh. See `20261223-uterm-087-m1-m2-explorer-probes-and-shell.md` for the
row before it.

## Status

| Milestone | Run status |
|---|---|
| UTERM-087 M3 | DONE |
| UTERM-087 M4 | DONE |
| UTERM-087 M5 | DONE |
| UTERM-087 M6 | DONE |
| UTERM-087 M7 | DONE |
| UTERM-087 M8 | DONE |

No row is held or blocked. The run is serial, with no row branch or worktree. The run and the row start from the snip
marker that follows "Call into the hidden inspector page so WebKit keeps it running, again". The specs live in this
repo, so the code commits are the specs commits.

`make ci-waiting-evidence` ran once at the start. Nothing it watches had fired. The pull request runs toward the next
first-try measurement stood at 18 of 50.

## The user's decisions at the start

"Refresh the explorer on a folder event, and accept a stuck listing" records them in the proposal.

1. An event on the watched folder itself lists the folder again. This answers a pending override.
2. The ADR-05 P4 deviation for calls stuck past a pane's close is accepted, and covers listings.

The user also asked to keep the helper process idea, which is in `spec/ideas.md`.

Two pending overrides stay open for later rows: the 1984 date on a file with data, and FAT32.

## Notes from the user during the run

- The user asked for a rebase of `develop` onto the upstream before the next milestone. It ran after M3, onto the merge
  of pull request 308 on `upstream/main`. The run still starts from the same snip marker. Neither of the run's commits
  changed content.
  - One conflict, in `spec/bugs/index.md`, where both sides added rows at the end. All rows were kept.
  - Three snips that ended up next to another snip were dropped, and the tree did not change.
  - `origin/develop` has the old history. Nothing was pushed.

## Best guesses from the plan

1. Plain text files do not open, since no applet claims their type. The explorer shows uniterm's existing notice.
2. A program sees a tab's plain folder name, never the longer form that tells two tabs apart. The longer form could
   reveal a hidden tab. Rests on ADR-14 P15.
3. A program's `open-tab` works on an explorer under the terminal's rules, including who owns the tab. Rests on "The
   explorer follows the rules other applets share".
4. Every tab is listed and watched, with the selected tab first in line. Rests on the ADR-03 line of "What the ADRs
   require of the explorer".
5. Two tabs on the same folder keep the same title.
6. A reopened or restored tab whose folder is gone keeps it and says so. A new tab falls back to home.
7. A package follows the router's rule: a folder is what conforms to `public.folder`.
8. "Bounded memory" means a bounded batch in flight. The listing holds one small record per entry.
9. Eight explorer folders stuck at once make a ninth wait, with the waiting view and its ways out.
10. Sizes use the file style the other applets use.

## Check scope

The project has no suite map, and its "Test Scope" rule governs. Each milestone runs `make fmt`, `make lint`,
`make check`, the full `make test-package`, and the UI classes its changes reach. Builds and tests run in the
`uniterm-ui` VM.

## Decided by the user during the run

- 2026-12-24: an app bundle's size is blank in the listing. A blank is better than an inaccurate number. This answers
  the pending override on "One view: a list of one folder". It is built alongside M5.
- 2026-12-24: the ADR-07 deviation is accepted for now. Eight stuck folder calls hold up every later one in the
  explorer.
- 2026-12-24: the row UTERM-087 M7-M8 joins the run. It starts once this row's review is done, and has its own report.
- 2026-12-24: a file dragged from the explorer to another app may be moved or copied. The app that takes the drop does
  the work, and undoing it is that app's. M8 builds this.

## Awaiting the user's ruling

The user accepted item 1 for now on 2026-12-24.

1. **Ending a folder watch may outlive its pane.** uniterm ends a watch after its tab or pane closes, at most eight at a
   time. On a dead NFS mount an end returned in under 1 ms. SMB was not probed, so a hang is not ruled out. If eight
   hang, later ends wait, and their streams stay open. It is a new ADR-05 entry under "ADR Deviations", marked as a run
   best guess.
2. **One line of the accepted ADR-05 entry was narrower than the code.** It said that Go to Home Folder withdraws a
   waiting folder check. Every move does. The user approved the new words on 2026-12-24.

## M3: the listing

### What landed

One commit, "List a folder's entries in the File Explorer". The pane lists every entry of its folder, folders first,
with Modified and Size. Entries and the real path come from one open of the folder, so a program's read scope is always
judged on the folder whose rows show.

### Checks

All ran on the final files. Builds and tests ran in the `uniterm-ui` VM.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,111 tests, 45 skipped, 0 failures, and the smaller runs after it passed |
| `FileExplorerUITests` | 1 test, 0 failures. No session opened outside the build |
| `proposals.py check` | Three pending overrides on UTERM-087, one of them new |

- **Scope:** the plan's. The read-scope boundary is a known reach, so the full package suite was in it from the start.
  Nothing widened.
- **Crash reports:** 11 from the package run, all from the build's own helpers. The one stack read was a deliberate
  abort from the tests' fault injection, and the rest were taken to be the same.
- **Test cost:** the project has no `test-cost` target.

### Review findings

| Finding | Disposition |
|---|---|
| Showing no size for a package changed a user decision | Fixed. The decision stands, with a pending override |
| The test of a retargeted link asserted before anything was delivered | Fixed, with a second case |
| Text said a link to a folder has a size | Fixed |
| The icon test compared images with themselves, and no UI test read the time and size | Fixed. The behavior was right |
| Withdrawing a waiting listing at Go to Home Folder had no test | Fixed. The behavior was right |
| A second listing after a focus check showed no sign that it waits (ADR-08) | Fixed. The status line says "reading again" |
| Eight stuck listings stop every later one (ADR-07) | Recorded as a deviation, for the user to rule on |
| Each snapshot searched for every picked row by name comparison | Fixed. The pick is a set of names |
| `.` and `..` were read before they were dropped | Fixed. No test can see it |
| The listing and the focus check spelled one folder's path two ways | Confirmed by a failing test, and fixed. An unopenable folder was also listed again at every focus, from the same cause |
| A link into a dead mount stalls the listing of the folder that holds it | Left. Showing a link to a folder as a folder needs the lookup |
| `proposals.py freeze` hunks of origin `other` on UTERM-003, 017, 042, 058, 071, 072, and 075 | For the user. The run did not make them |

### Best guesses

- An entry that cannot be read is listed with no time and no size, so its folder never looks empty.
- A link's time is its own. A link to a folder shows no size.
- A date after today shows as a date.
- The name column takes the width that is left, and no column is resized by hand.
- VoiceOver reads a row from its cells. A label on the row did not reach the accessibility tree.
- A read scope written as `/System/Volumes/Data/...` holds no explorer folder, so it hides instead of shows.

### Left open

- The focus check itself shows no wait. On a dead mount the old rows stay with a finished-looking status. M6 lists on
  focus, which shows it.
- A listing that stalled after its first rows had no way out. M4 added them.
- Light and dark, narrow widths, and VoiceOver have not been looked at by a person.

## M4: moving through folders and opening files

### What landed

Two code commits:

- "Accept a path whose first name starts with a combining mark" fixes shared code that the review led to.
- "Move through folders and open files in the File Explorer" is the milestone. It adds the path bar, Back, Enclosing
  Folder, Go to Home Folder, opening files, and a message with ways out for a folder that cannot be listed.

"File two bugs found while building the explorer's navigation" holds the bug files.

### Checks

All ran on the final files, on the rebased tree.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,109 passed, 45 skipped, 0 failures |
| `FileExplorerUITests`, `DirectoryWaitUITests`, `ShortcutOwnershipUITests` | 17 tests, 0 failures. No session opened outside the build, and no crash report |
| `proposals.py check` | The three known pending overrides on UTERM-087 |

- **Scope:** the plan's. The files went past the assumed paths into `DirectoryResolution` and `AppletDirectory`. The
  full package suite and `DirectoryWaitUITests` already cover those, so nothing widened.
- **Test cost:** the project has no `test-cost` target.

### Review findings

| Finding | Disposition |
|---|---|
| A folder name that starts with a combining mark lost a breadcrumb, and Enclosing Folder skipped a level | Fixed, in the explorer and in the shared directory checks |
| Go to Home Folder did nothing when the home folder itself failed to list | Fixed. Such a move lists again |
| No M5 check carried the user's decision that several folders open in tabs | Fixed. M5 has the check |
| The Back check changed with no marker | Fixed |
| No test showed the Files and Folders sentence reaching the pane | Fixed. The behavior was right |
| No test pressed the ways out of a restored pane whose folder is missing | Fixed. The behavior was right |
| The accessibility order put the current folder before those that hold it | Fixed |
| In a small pane, the message covered the path bar and lost buttons | Confirmed by a render, and fixed. Both views scroll |
| A comment restated the code, wrongly | Removed |
| A modified double-click could open rows without the one under the pointer | Fixed |
| A refusal under `~/Library` on a network home named the wrong setting | Confirmed by a failing test, and fixed |
| Opening a file on a stalled mount shows nothing while the host routes it | Left. The host's open path does this for every applet |
| Two proposal lines about ADR-05 and ADR-17 are narrower than the code | Goes to M5, which edits the same sections |
| A name that is not UTF-8 opens nothing, and a file that became a folder still goes to the host until M6 | Left as notes |

The ADR check found no conflict.

### Best guesses

- Back returns only to folders that showed rows or were read to the end. It holds 100, and is not saved.
- Enclosing Folder and a breadcrumb pick the folder the user came from.
- The pane's directory changes as soon as a move starts.
- A listing that stalls keeps the rows it has.
- Go to Home Folder is a command, which M4's checks did not name.
- The Files and Folders setting is named for Desktop, Documents, Downloads, what is in them, and network volumes. Only
  the folders themselves and a share were probed. Nothing under `~/Library` names it.
- With files and folders picked together, the files open and a notice asks for one folder at a time. M5 replaces it.
- A double-click with Command or Shift opens the pick only when the row under the pointer is in it.
- The explorer's waiting and message views scroll in a small pane. The terminal's waiting view does not.

### Bugs found

- Fixed, in the milestone: a click below the last row took the keyboard from the listing.
- Fixed, in its own commit: the shared directory checks read some absolute paths as relative.
- Filed: `20261224-a-name-that-starts-with-a-combining-mark-hides-a-slash-from-path-checks.md`.
- Filed: `20261224-the-data-viewers-filter-row-overlaps-in-a-narrow-pane.md`.

### Left open

- A real refusal of Desktop, Documents, or Downloads, seen by a person. Watch for an extra prompt, since asking about
  those folders was only seen to work after "Don't Allow".
- Light and dark, narrow widths, and VoiceOver by a person. The implementer looked at screenshots of the first two.

## M5: tabs

### What landed

Two code commits:

- "Show no size for a package in the File Explorer" builds the user's decision of 2026-12-24.
- "Give the File Explorer tabs" is the milestone. It adds New Tab, close, reopen, restore, the tab commands, titles that
  tell two folders of one name apart, a tab for each picked folder, and a program's `open-tab`.

### Checks

All ran on the final files.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,178 tests, 45 skipped, 0 failures |
| `FileExplorerUITests`, `ShortcutOwnershipUITests` | 16 tests, 0 failures |
| `DirectoryWaitUITests`, `LayoutUITests` | 18 tests, 0 failures |
| The plan's seven UI classes, before the review fixes | 133 tests, 0 failures |
| `proposals.py check` | Two pending overrides on UTERM-087: the 1984 date, and FAT32 |

- **Scope:** the plan's seven classes ran once, before the review. The fixes changed no viewer, `AppletKit`, or
  `WindowKit` code, so the four viewer classes did not run again. The fixes did change `DirectoryResolver`, which
  layouts and the terminal's waiting view reach, so those two classes ran on the final files.
- **Crash reports:** five from the package run, all from the build's helpers through the tests' fault injection. No UI
  run opened a session outside the build.
- **The two commits:** they were built and tested together. The first was split out afterward, and was not tested alone.
- **Test cost:** the project has no `test-cost` target.

### Review findings

| Finding | Disposition |
|---|---|
| No test showed that the selected tab is listed first | Fixed. The new test found that its folder check was not reliably first, which is fixed too |
| No test showed that a change of folder is saved | Fixed. The behavior was right |
| A test of a program's tab and the keyboard proved half of its claim | Fixed. The behavior was right |
| Text in `docs/scripting.md` split two sentences that belong together | Fixed |
| The question for many folders promised a second question that may never come | Confirmed by reading, and fixed |
| "One view" had no Amended marker, and a log entry said more than the user decided | Fixed |
| No test drove a scripted `open-tab`, or closed the pane during the question | Fixed. The behavior was right |
| An over-long comment line | Fixed |
| The ADR-05 entry names only Go to Home Folder as what withdraws a waiting folder check | For the user, who accepted its text. Every move does so now |

The ADR check found no conflict. It left two notes for later work. A capture of the explorer, in M15, must blank the
titles of tabs a program may not read. An applet whose tab titles say something about other tabs must answer
`programTitle(of:)`.

### Best guesses

- Opening more than 10 picked folders asks first, as for files. The user's decision that each opens in a tab holds once
  the user confirms.
- The mark of a tab that a group's owner opened stays in memory. The saved description stays at version 1.
- One folder picked among files opens in a tab. Picked alone, it is entered.
- A reopened tab has no Back history and no pick.
- A folder that a program names is checked by the host's shared resolver, as `open-pane` does.
- A hidden tab's real path is read again when the user selects it with the keyboard in the pane.
- A link to a package shows no size. A link to an ordinary file still shows its own.
- There is no limit on tabs.

### Bugs found

Both were fixed in the milestone:

- The control badge could cover the path bar.
- Folder checks asked for in order could join the line out of order.

## M6: the listing refreshes

### What landed

One commit, "Refresh the File Explorer when its folder changes". An FSEvents stream watches the folder of each tab, and
an event on the folder or a direct child lists it again. Focus lists it again too, which catches a change that sends no
event.

### Checks

All ran on the final files.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,206 tests, 45 skipped, 0 failures |
| `FileExplorerUITests`, `TextViewerUITests`, `MapViewerUITests` | 64 tests, 0 failures. No session opened outside the build |
| `proposals.py check` | Two pending overrides on UTERM-087: the 1984 date, and FAT32 |

- **Scope:** the plan's, and the text and map viewer classes. Those viewers share the code that merges bursts of
  changes.
- **Crash reports:** four from the package run, all from the build's helpers through the tests' fault injection. One
  more came from a probe that slept past the runner's limit.
- **Test cost:** the project has no `test-cost` target.

### Probes on a dead NFS mount

- A stream start on the dead mount had not returned after 20 seconds. It holds a listing slot, which the accepted ADR-07
  entry covers.
- With eight such starts stuck, a start on a healthy folder took 1.8 ms, and events arrived on it and on a running
  stream.
- Ending a stream whose mount had died returned in under 1 ms.

### Review findings

| Finding | Disposition |
|---|---|
| Leaving a slow refresh showed "Reading ... again" over the next folder | Confirmed by a failing test, and fixed |
| With `/System/Volumes/Data` shown, any change on the volume listed it again | Confirmed by failing tests, and fixed |
| During a mouse press, a program's scope was judged on the new folder while the old rows showed (ADR-14) | Confirmed by a failing test, and fixed. Rows and path change together |
| No test failed when the watch started after the entries were read | Fixed. The behavior was right |
| The test on real events could pass without the event it names | Fixed |
| No test covered the thread of event handling, or a real mouse press | Fixed. The behavior was right |
| Ejecting a volume sends nothing to a watched subfolder | Recorded in As built. The next focus shows it |
| Ending a watch is not covered by the accepted ADR-05 entry | Recorded as an entry of its own, for the user |
| Two comments | Fixed |

### Best guesses

- A subfolder's Modified time waits for the next focus, since a deeper change causes no refresh.
- Dropped events, a changed root, and an event that cannot be placed list the folder again.
- Focus means a click or a command that gives the pane the keyboard, a tab selected in such a pane, or the window
  becoming key.
- A renamed entry loses its pick, since a pick is kept by name.
- A refresh that fails replaces the rows with the message.
- Waking from sleep has no trigger of its own.
- A folder that cannot be watched is logged, and shows no notice.
- "Reading again" shows after 0.5 seconds.
- Rows that arrive during a mouse press wait for its release. A double-click opens only when both clicks hit one name.

### Left open

- A change made by another Mac on a real network share, and VoiceOver during a refresh, by a person.

## The row review

The review of the four milestones together found no security, stability, or read-scope defect. "Tidy the File Explorer
after its review" holds the fixes.

| Finding | Disposition |
|---|---|
| In a small pane, "Reading ... again" drew over a failure message's buttons | Confirmed by a render, and fixed |
| Two lines of M2's As built block were out of date | Fixed |
| A test repeated what two later tests prove | Retired. Its one assertion of its own moved |
| `Restore.folder` was called only by tests | Removed |
| A test on real events could fail when the system splits one change across two reports | Fixed. It judges each event by its path |
| No test closed a tab while the question for many folders showed | Fixed. The folders open beside the tab selected then, which the code already did |
| `docs/scripting.md` named only the terminal and the browser where an explorer tab now behaves the same | Fixed |
| Two lines of "What the ADRs require of the explorer" were wider than the code (ADR-02, ADR-07) | Fixed |
| A capture in M15 would draw titles a program may not read | M15 has two new checks |
| `ExplorerTab`, `FolderTableView`, and `FileExplorerApplet` have grown past their shape | Left for M8 and later. M8 needs one way to hold a refresh while the mouse is down, and builds it |
| A restored folder whose parent cannot be searched says "cannot be found" until the first focus | Left as a note |
| `proposals.py freeze` hunks of origin `other` | For the user, as in M3 |

The final files passed `make fmt`, `lint`, and `check`, 8,207 package tests with 45 skipped, and the 4 tests of
`FileExplorerUITests`.

The ADR check found no conflict. It named one possible amendment, for the user: ADR-05 P4 could carve out a system call
that uniterm cannot end. This proposal, UTERM-083, and the terminal's directory check all meet that case.
