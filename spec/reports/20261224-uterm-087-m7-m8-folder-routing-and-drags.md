# UTERM-087 M7 to M8: Folders in the File Explorer, and Files Dragged Out

<!-- session-report owner: 394030fe-0087-40c5-8182-afb4fc2574a4 -->

The second row of the work-queue run that started on 2026-12-23. The user added it on 2026-12-24 and approved its plan.
The run state is in `20261223-uterm-087-m3-m6-browsing-explorer.md`. M7 lets a folder open in the File Explorer. M8 lets
a row be dragged out of it. Nothing in this row changes a user's file by itself.

The row starts after "Finish the UTERM-087 M3-M6 row".

## The user's decisions

- 2026-12-24: a file dragged from the explorer to another app may be moved or copied. The app that takes the drop does
  the work, and undoing it is that app's.

## Awaiting the user's ruling

The user accepted items 1 and 2 on 2026-12-24, and answered item 3 the same day.

1. **A drag can still hang the app when a network mount dies at the wrong moment.** macOS looks up each dragged file on
   the main thread, and no public way to hand over a file avoids that. uniterm first checks away from the main thread
   that the files answer. The main thread waits for that check, for at most 0.5 seconds. A mount that dies after the
   check, or answers it from its cache, can still hang the app. So can a pane in uniterm that reads the files as the
   drag enters it. It is a new ADR-08 entry under "ADR Deviations", marked as a run best guess.
2. **A check that is stuck on a dead mount outlives its tab.** At most 4 can be stuck across the app. While all 4 are,
   drags are refused, and nothing else is affected. It is a new entry for ADR-05 and ADR-07, marked the same way.
3. **A drag does not always carry every picked row.** The user decided that it does. A row whose name is not valid UTF-8
   stays behind, and a drag of more than 500 rows is refused. The pane says so each time. It is a pending override under
   "Several rows can be picked".

   Answered 2026-12-24: a drag is all or nothing, with a popover that says why. See the Decision Log of UTERM-087.

## Check scope

Each milestone runs `make fmt`, `make lint`, `make check`, the full `make test-package`, and the UI classes its changes
reach, under the project's "Test Scope" rule.

| Milestone | UI classes | Reason |
|---|---|---|
| M7 | `FileExplorerUITests`, `FileOpenUITests`, `OpenPanelUITests`, `LaunchServicesOpenUITests`, `ScriptOpenUITests` | Folder routing, Open With, and each way a folder must still open in a terminal |
| M8 | `FileExplorerUITests` | The drags, and the clicks that share the table's mouse handling |

## Best guesses from the plan

1. `uniterm open` on a folder makes a new explorer pane when the user saved the explorer for folders. Only a program's
   `open-file` that names no pane is refused.
2. One alternate with no owner is not a fault in the catalog audit. Two or more are.
3. With no explorer pane in the window, a folder opens in one new pane beside the origin, and a batch shares it.
4. The nearest explorer is found by the walk the viewers use.
5. Dragging a row that is not picked carries that row alone.
6. A folder's row dropped on a viewer acts as a folder dropped from Finder does today.
7. Inside uniterm, a drag offers a copy only in M8. M9 adds the move, with the place to drop it.
8. The Dock's Trash takes no row. M14 owns Move to Trash.
9. `docs/scripting.md` changes in M15, apart from what M7 makes untrue.

## M7: folders routed to the explorer

### What landed

One commit, "Let folders open in the File Explorer". A folder still opens in a terminal by default, on every way in.
File Explorer is an alternate that the user picks from Open With, or saves for folders. "Fix a flaky test of closing
during a copy" landed before it.

### Checks

All ran on the final files.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,224 tests, 45 skipped, 0 failures |
| The five UI classes of the scope table | 28 tests, 0 failures. No session opened outside the build |
| `proposals.py check` | The two known pending overrides on UTERM-087 |

- **Scope:** the plan's. The copy test's file is outside its paths, and the package suite covers it.
- **Crash reports:** three from the package run, all from the build's helpers through the tests' fault injection.
- **Test cost:** the project has no `test-cost` target.

### Review findings

The review found no fault in the product code. The ADR check found no conflict.

| Finding | Disposition |
|---|---|
| Two readings of the user's decisions were in no Decision Log entry | Logged as run best guesses. The decisions' text stands |
| An assertion compared an expression with itself | Deleted |
| A failed test was recorded without its name | Named, and its cause fixed |
| Nothing would catch an applet that takes routed tabs without marking them for its group | A catalog test now does |
| The reason "a routed folder would open a terminal" is true only by default now | Left. It is in a decision of the user's |
| `proposals.py freeze` hunks of origin `other` | For the user, as in the first report |

### The failed test

`TerminalCommandTests.testClosingTheSessionDuringACopyWritesNothing` failed in the first full run. On even rounds it
yielded before closing the terminal, so the copy could finish first. Forcing that order gave the same messages. The
product was right. The fixed test fails when the copy's own check for a closed terminal is removed, which the old one
did not.

### Best guesses

- The decision "a program's open that names no pane is refused" is read as a program's `open-file`. `uniterm open` and
  an allowed app's open make a new explorer pane.
- One alternate for a type with no owner is not a fault. Two or more are.
- A routed folder is listed with no check first. A missing or unreadable one says so in its tab, and never falls back to
  the home folder.
- A routed folder lands after the selected tab, where the viewers append at the end.
- A tab that a group's owner opens with `open-file` joins the group, as an `open-tab` one does. The plan did not hold
  this. The review found that the shared tab rule asks for it.

### Bugs found

- The flaky test above, fixed.
- `spec/bugs/20261222-open-with-lists-other-claimants-in-declaration-order.md`, already filed, now shows for folders.

### Left open

- Dropping a folder on the Dock icon, and opening one from Finder, with uniterm running and not running, before and
  after File Explorer is saved for folders. Both need a person.
- The branch that leaves a tab unmarked has no test. The review found no way to reach it.

## M8: dragging entries out

### What landed

Two commits. "Refuse a real path that is not valid UTF-8" fixes shared code that the review led to. "Drag files out of
the File Explorer" holds the milestone. Another app may move or copy the file. Inside uniterm a drag copies only.

### Checks

All ran on the final files.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,249 tests, 45 skipped, 0 failures |
| `FileExplorerUITests` | 6 tests, 0 failures |
| 12 more UI classes | 146 tests, 0 failures |
| `proposals.py check` | Three pending overrides on UTERM-087: the 1984 date, FAT32, and the one above |

- **Scope:** wider than the plan. The fix to real paths reaches every applet that opens a file, so these classes ran
  too: `TerminalLink`, `FileOpen`, `ScriptOpen`, `LaunchServicesOpen`, `OpenPanel`, `TextViewer`, `DataViewer`,
  `ImageViewer`, `MapViewer`, `PaneControl`, `ControllerConsent`, and `ControllerRun`.
- **Crash reports:** three from the package run, all from the build's helpers through the tests' fault injection. Two of
  uniterm itself came from UI runs before the crash below was fixed. The final runs left none.
- **Test cost:** the project has no `test-cost` target.

### What a drag costs

Measured in the VM with a real drag, before the cap. The work grows with the count, since macOS makes four file calls
for each file on the main thread.

| Rows | Longest stall of the main thread |
|---|---|
| 500 | 0.11 s |
| 1,000 | 0.14 s |
| 10,000 | 0.66 s |

The proposal's As built block lists the ways that were tried. Giving the file only when a receiver asks moves the same
calls to the drop, and makes them slower.

### Review findings

| Finding | Disposition |
|---|---|
| Starting a drag looks up each file on the main thread (ADR-08) | Bounded, and left for the user as above |
| The cost of a large drag had no bound (ADR-08) | Fixed with the cap |
| Dragging many rows ended the app, since macOS reads the view layout on other threads | Found while measuring, and fixed |
| A refresh could cancel a click's narrowing of the pick, so extra rows stayed picked | Fixed. The pick narrows at the release |
| A row with a repaired name could open another file | Fixed. The row is refused, and the pane says why |
| A repaired real path could mislead a program's read scope | Confirmed by reading, and fixed in shared code |
| A test did not prove that rows hold until the mouse is released | Fixed |
| The user's "every picked row" was narrowed with no pending override | Added |
| The risk on slips promised an Undo that uniterm does not have for other apps | Fixed |
| A text field would take a dropped row's path as text | Not confirmed. The find bars were not tried |

### Best guesses

- A row sends its folder's real path, so a link pointed elsewhere cannot send another file. With no real path, nothing
  travels.
- Dragging a row that is not picked carries that row alone, and leaves the pick.
- A press that moves drags the row. It no longer sweeps a selection.
- Other apps are offered a copy and a move, with no link and no delete.
- The drag carries the file's URL, and uniterm adds no plain text.
- The cap is 500 rows, and the wait is 0.5 seconds.

### Bugs found

- Two more places repair a path or a scope root that is not valid UTF-8: `ScopedOpen.swift` and `ScriptInputFile.swift`.
  The row review's fixes cover them.
- A repaired name and a real name with the same text share one pick. Filed.

### Left open, for a person

- Drags of one file and of several to Finder and another app, with Option, with Command, and across volumes.
- A drop on the Dock's Trash. uniterm offers no delete, but whether the Dock then refuses the file is not proven. An
  open Trash window in Finder looks like any other move.
- Escape during a drag, the drag image, and the cursor.
- A drag from a share that has stopped answering.

## The row review

Two commits hold the fixes: "Refuse names and links that are not valid UTF-8", and "Limit the checks that a drag can
leave stuck".

| Finding | Disposition |
|---|---|
| Each press on a row could leave a check stuck on a dead mount, with no limit. About 64 would stall listings and other work across the app (ADR-05, ADR-07) | Fixed. A check starts only when a drag does, and at most 4 are out |
| "Nothing was dragged" stayed after the next drag worked | Fixed |
| VoiceOver heard a repeated refusal only once | Fixed |
| The UI test of 500 rows passed when its second drag never started | Fixed |
| The package drag tests rested on a real wait of 0.5 seconds | Fixed |
| A slow share was called "not answering" | Fixed. It "has not answered in time" |
| Only one UI test guarded against the crash with many rows | A package test guards it too |
| Older code in the read scope repaired names, links, and roots | Fixed. The link case was confirmed on a local disk, in two places |
| The user's decision on drags to other apps was in the log only | Added to the decision's text |
| The ADR-08 entry did not say all that is left | Rewritten |

The final files passed `make fmt`, `lint`, and `check`, 8,257 package tests with 45 skipped, and 177 UI tests in 16
classes. Beyond the classes M8 ran, `ScriptRun`, `Presentation`, and `ExecPane` ran, since they read files for scripts.
The runs left three crash reports, all from the build's helpers through the tests' fault injection.

- **Cost of the limit:** the check no longer starts at the press, so a slow volume can be refused sooner than before.
- **Approval panel:** a folder whose real path is not valid UTF-8 still shows as written, and Allow then grants nothing.
  The panel does not say so.
- **Bug filed:** seven more places outside the read scope repair a name or a path.

## The final review of the run

The review covered both rows, M3 to M8. It found no security, stability, or read-scope defect, and no ADR was added or
edited. "Give a drag its own words when checks are stuck" holds the fixes.

| Finding | Disposition |
|---|---|
| A test of the drag limit rested on a fixed sleep | Fixed. It waits for the checks themselves |
| With four checks stuck, a refusal blamed a folder that was never asked | Fixed. The case has its own message |
| Dragging A, then B, then A started the check of A twice | Fixed. Checks still out are shared across the app |
| The UI test of 500 rows rested on the product's 0.5 seconds | Fixed. A hook in debug builds raises the wait for the test |
| The pending override left out two ways a drag is refused | Added: no answer in 0.5 seconds, and four checks stuck |
| The entry on a drag's lookups named ADR-08 only | It names ADR-07 too, since a hang takes every pane |
| The entry on the drag check gave the queue as the reason, where the limit is | Fixed |
| The flaky-test entry named a commit that does not exist | Fixed |
| The package check can miss a file with an invalid name | Traced. Harmless, since only files that the package lists are read and copied |
| An open on a dead mount can park every shared thread (ADR-07) | Confirmed by reading. Older than this run, and shared by every way of opening a file. Filed |
| An approval panel shows a folder whose Allow grants nothing | Left as a note. It behaves as a missing folder does |
| Three commit messages opened with a recap of the state before | Reworded. No tree changed |
| `proposals.py freeze` hunks of origin `other` | For the user. They are on UTERM-003, 017, 042, 058, 071, 072, and 075 |

The final files passed `make fmt`, `lint`, and `check`, 8,258 package tests with 45 skipped, and the 6 tests of
`FileExplorerUITests`. The runs left three crash reports, all from the build's helpers through the tests' fault
injection.

An ADR candidate is in the proposal's Decision Log as Undecided: uniterm never repairs a name or path and then judges or
acts on the repaired text.
