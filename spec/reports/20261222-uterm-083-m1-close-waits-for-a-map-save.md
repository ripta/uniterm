# UTERM-083 M1: A Close Waits for a Map Save Under Way

<!-- session-report owner: bc01193b-4667-4098-aa84-ca2d58b24d72 -->

Work-queue run started 2026-12-22, row 1 of 2.

## Run state

The run's base commit is "Follow the shared applet rules in the file explorer idea", on `develop`. `develop` was
rebased onto `upstream/main` after planning and before this base was recorded, and no file's content changed. The specs
live in this repo, so the code commits are the specs commits.

| Milestone | Run status |
|---|---|
| UTERM-083 M1 | DONE |
| UTERM-084 M1 | DONE |
| UTERM-084 M2 | DONE |
| UTERM-084 M3 | DONE |
| UTERM-084 M4 | DONE, the user's checks await |

Both rows are finished: UTERM-083 and UTERM-084 are implemented, and their rows moved to `history.md`. The second
row's report is `20261222-uterm-084-m1-m4-form-choices-and-new-question-types.md`. No row is held or
blocked, and `proposals.py next` skipped none. The run is serial, with no row branch or worktree. No
pins.

This Mac has no Xcode, so builds and package tests run in the Tart VM `uniterm-ui`, and UI classes run through
`make test-app-select`.

`make ci-waiting-evidence`, run once after plan approval: the remapped shortcut test check is WAITING with no new
failure, and the first-try measurement is at 13 of 50. Every flaky-test Count line is WAITING. GitHub would not serve
71 app job logs, which the command lists. None of these checks belongs to a row in this run.

## Best guesses from the plan

- A window close or last-pane close keeps no Reopen record, so its wait says the edits are lost. Pane and tab waits say
  the edits stay for Reopen until uniterm quits. If wrong, the window wait takes the Reopen wording and a window close
  must keep its records.
- The lost-edits text at a quit shows in the wait, and in the later question when there is one.
- The wait steps down while the save asks its own question, and never runs as a modal alert, which could keep the save
  from ending the wait.
- Save As from the menu counts as a save under way.
- A write that lands late on a tab still open records its bytes as saved.
- A stopped write that later fails says nothing. A replace the backstop refuses with no stop posts a warning.

## M1: A close answer is honored for a map write under way

Status: DONE. Commit: "Make a close, a quit, and a discard wait for a map save under way", which carries the proposals,
the closed bug file, and this report.

### What it does

- The applet contract lists the saves under way, waits for them, and stops the ones the user's sheet named. The save
  call takes the entries a question listed. Every applet but the map takes the defaults.
- A file replacement asks one last time, between closing its staging file and the replace, whether it may go on. The
  map answers from one lock-guarded state that holds the stop, the backstop, and whether the replace began, so a stop
  and a landing are never both reported.
- A pane, tab, or window close, a quit, Clear File Pins, and opening another file each wait for the map's save, with
  Cancel and Stop Saving, then ask only about what is still unsaved. The wait shows after 300 ms, steps aside while the
  save asks its own question, and is shown again when the set of saves changes.
- A stopped save ends at once for its tab, though its thread may stay parked. A write that lands after a stop says the
  file was saved after all, and a tab whose file holds exactly its pins shows as saved.
- The pane inspector names the saves under way.

### Regression test

`testDontSaveAtACloseLeavesAFileWhoseWriteIsUnderWay` held a write open, closed the tab with Don't Save, and released
the write. On the unfixed code it failed with "XCTAssertEqual failed: ("234 bytes") is not equal to ("138 bytes") - the
declined pins reached the file". The new flow asks nothing while a save runs, so
`testStopAtATabCloseLeavesTheFileAndReopenBringsThePinsBack` replaced it. The new UI test never ran on the old code,
since it needs the new hold hook.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make fmt-check`, `make lint`, `make check` | pass |
| Full `test-package`, in the VM | 7832 tests, 45 skipped, 0 failures |
| `MapViewerUITests`, `PaneInspectorUITests`, `WindowsUITests`, `PaneTreeUITests`, `TabsUITests`, `LayoutUITests`, in the VM | 94 tests, 0 failures |
| Widened: `BrowserUITests`, `CanvasUITests`, `DataViewerUITests`, `ReplUITests`, in the VM | 66 tests, 1 failure the work did not cause |

The final package run left 5 crash reports in the VM: `ImageDecoderHelper` (2), `DocumentDecoderHelper` (2), and
`ListConverterHelper` (1). The first package run left 11 of the same three kinds. Each crashed thread is an `abort()`
from the tests' own fault injection, with `xctest` as the parent and no `XCTAutomationSupport` loaded. None is
uniterm's, and none counts. No UI run left a crash report or reached a process outside the build.

### Scope

The plan's list ran as approved. The reach check found a reach into persisted data: the user's map files, and the
shared file replacement that screenshot saves, canvas exports, and browser tab saves also use. The full package suite
already covered it. The UI list widened by the four classes that save through that path. No shared UI test helper
changed. The project's Test Scope rule decides the UI classes, so no full UI run was taken.

The project has no `test-cost` target, and no per-file cost was measured.

### Failure the work did not cause

`BrowserUITests.testADescriptionFromANewerVersionIsNotRestoredAsABrowser` fails at `UITests/BrowserUITests.swift:116`
with "XCTAssertFalse failed". It failed in the four-class run and again alone. The test plants a browser description at
version 2 as the newer one, and "Mark the tabs a group's controller opens" raised the current version to 2, so the
build now restores it. The test file and the browser code have no diff in this milestone. It was not run on a clean
checkout, so the cause comes from reading the code. The test is fixed in its own commit. See Bugs found.

### Best guesses and deviations

- The wait sheet shows only after 300 ms, so a save that ends at once shows nothing. The sleep is injected. If wrong,
  the delay changes in one place.
- Each unsaved entry carries an edit count, so a later edit is asked about again.
- Cancel at the wait after a Save answer leaves the running save alone and starts no save for an entry that has not
  begun. The reviewer's note prompted it, and it replaced the implementer's first guess. If wrong, the loop saves the
  remaining entries after Cancel.
- Stop Saving stops only the saves the sheet named. The contract's stop takes those tabs. The contract and quit
  decisions are amended to say so.
- A pane that becomes the last one during its wait gets the wait again with the lost-edits text before a stop counts.
- Quit settles saves again after the running-programs question.
- A tab that moves after a Save As write passed its last check keeps its old file. The new file is written.
- A test-only accessor for a save's work stays. A stopped save ends at once by design, and no contract member says
  when its write and the code after it have finished.

Each amendment has a Decision Log entry marked as a run best guess. No line the user decided changed.

### Review

- CONFIRMED, data loss: Stop Saving stopped saves the wait never named and let their tabs go without a question.
  Fixed, with a test that failed first.
- CONFIRMED: the wait after a Save answer listed files already stopped or failed. Fixed, with a test that failed first.
- Plan gap: no test ran Stop Saving at the wait after a Save answer. Fixed with three tests.
- CONFIRMED: two tests passed with the code they pin deleted. Fixed. Each now waits on a signal, and fails with its
  gate removed.
- Plan gap: the inspector report, the end of a stopped save's own question, and the delay had no test, and the delay
  was a real sleep. Fixed. Each test was shown to fail with its code removed.
- Proposal: one amended check lacked its marker. Fixed.
- Comment: three doc comments went stale. Fixed.
- Note, traced and confirmed: a pane that becomes the last one during its wait was told its edits stay for Reopen.
  Fixed, with a test that failed first.
- Note, traced and confirmed, outside the milestone: an edit a driver makes during the running-program question at a
  window close is dropped. See Bugs found.
- `adr-impact`, PLAUSIBLE against ADR-05 P4: a replace under way at Close and Stop Saving outlives the pane, with no
  bound on a mount that does not answer. Not confirmed as a conflict, since P4 may cover only work an applet chooses to
  keep. The proposal now lists it under ADR Deviations, with no code change. ADR-07, 08, 02, 11, and 14 consistent. The
  code stays inside the listed P2 deviation.
- `adr-impact`, uncovered decisions: the not-saved warning, matching disk content counting as saved for any change,
  and the wait bringing a hidden window forward. None earns an ADR, since each is local to one component. Each has a
  Decision Log entry.
- `adr-impact`, notes not acted on: each parked write holds a dispatch thread, and an applet that omits the edit count
  is never asked again about a later edit. Only the map reports unsaved work today.

### Bugs found

- A window close dropped an edit made while the running-program question was up. The window closed on the
  confirmation without settling unsaved work again, as quit already did. Fixed in "Ask about an edit made while a
  window's running-program question is up". Its two tests failed first, one with "the window closed without asking".
  Checks: 47 WindowKit classes in the VM, 880 tests, 0 failures, and `WindowsUITests`, `MapViewerUITests`, and
  `PaneTreeUITests`, 46 tests, 0 failures. Only package tests with a fake applet cover it. No test runs a real driver
  against a real map during that question. No applet can both run and hold unsaved work, so the pane close is
  unchanged.
- A browser UI test's newer-version fixture went stale when the current version rose to 2. Fixed in "Plant a browser
  description version that stays newer in the UI test". `BrowserUITests` then ran 18 tests with 0 failures. The
  package tests already used the current version plus one, and no other stale fixture turned up.

### Left to the user

Nobody has looked at the wait sheet. The UI test attaches a screenshot named `quit-waits-for-a-save`.

### Edits this run did not make

`proposals.py freeze` reports hunks with origin `other` in UTERM-003, UTERM-017, UTERM-042, UTERM-058, UTERM-072,
and UTERM-075. `proposals.py check` reports pending overrides on UTERM-048, 049, 052, 053, and 080. They are left for
the user.

## Row review

The review ran over the run's three commits. Its fixes are in "Wire the save wait into each pane's host, and stop
every named save", which carries the proposal and this report.

- CONFIRMED by trace, and then in the app: the app never showed the wait for a map tab close, Clear File Pins, or
  opening another file. Each applet's host in the app forwarded the confirm question and not the three members the wait
  needs, so the contract's defaults answered. The wait ran in silence, with no Cancel and no Stop Saving. The package
  tests used a recording host, or called the window directly, so none went through the app's own host. Fixed. The three
  members lost their defaults, so a forwarding host that drops one no longer compiles. Four package tests go through a
  real pane's host, and three UI tests drive the app. Each failed first, the UI ones with "the tab close showed no
  wait" and "the clear showed no wait". Opening another file has no test through a real pane's host.
- CONFIRMED: after one Stop Saving, a cancelled save panel no longer ended the Save loop, so the next pane asked.
  Fixed. After the next item no test can isolate the line, since a stop now starts no later save at all.
- Design call, taken as a best guess: Stop Saving after a Save answer reached only the running save, and a later file
  the sheet named was still written. The quit decision says the stop stops each write the wait named. Stop Saving now
  covers every file its sheet named, begun or not, and the settlement saves one entry at a time. The close and quit
  decisions are amended. If wrong, a named file that has not begun is saved after the stop. The sheet's "stops each
  write" wording does not say apart that an unstarted file's edits go the same way.
- Comment: two doc comments packed several ideas into one block. Fixed.
- Note, fixed: a Cancel click could lose to the wait's own end, and the close went on. The sheet now answers stop,
  cancel, or ended, and a clicked Cancel always counts. Two tests cover it, one against the real dialog.
- Note, fixed: one test's guard depended on task order, and two waits had no timeout. The test is now two
  deterministic tests, each failing with its guard removed.
- `adr-impact`, PLAUSIBLE against ADR-05 P4: the listed entry left out that the replace is not shown as a save under
  way, and that a parked write is left to return. The entry is wider now, with no code change. Whether P4 covers a
  call an applet cannot interrupt stays unresolved, and the entry is listed as a deviation either way.
- `adr-impact`, PLAUSIBLE against ADR-14 P15, confirmed by reading and not by a test: a program that edits a map
  while each question is up keeps a close or a quit asking. Not fixed, since the bound is a design call. Filed as a bug.
  The run keeps asking again, since that guards the user's own edits.
- `adr-impact`: the ADR-05 P2 deviation describes the code, and nothing widens it. ADR-07 and ADR-08 consistent.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make fmt-check`, `make lint`, `make check` | pass |
| Full `test-package`, in the VM | 7843 tests, 45 skipped, 1 failure the work did not cause |
| `MapViewerUITests`, `PaneInspectorUITests`, `WindowsUITests`, `PaneTreeUITests`, `TabsUITests`, `LayoutUITests`, in the VM | 97 tests, 0 failures |

After those runs only one code comment and one proposal bullet were rewrapped. The package run left 4 crash reports in
the VM: `ImageDecoderHelper` (1), `DocumentDecoderHelper` (2), and `ListConverterHelper` (1), each an `abort()` from
the tests' fault injection. Their parent process and loaded libraries were not read this time, since the next run
replaced the files. The UI runs left no crash report and reached no process outside the build.

The scope is the milestone's list again. The fixes' files stay in the same paths, and no shared UI test helper changed.

### Failure the work did not cause

`ImageZoomTests.testZoomingAnAnimationPastTheBitmapBudgetIsRefusedAndRevertsToFit` failed at `ImageZoomTests.swift:405`
with 4328192 where 4320000 was expected. Its message printed `prefetched=n.png:8192 gap=0`, which the test's entry in
`spec/flaky-tests.md` names as the sign that confirms its prefetch lead. `ImageZoomTests` alone then passed 29 of 29,
which proves nothing about a flake. The fixes touch no image viewer code.

### Bugs found

- A close of one map tab with unsaved pins did nothing in the app. The app's host did not forward the unsaved
  question, so the default answered Cancel. It dates from "Give the map viewer a tab for each file", and a UI run on
  the unfixed code confirmed it. No UI test closed one of several tabs with unsaved pins. Fixed in the row review's
  commit, since the fix is the same forwarding in the same file. Its tests are `testAMapTabCloseOverUnsavedPinsAsks`
  and the UI test `testClosingAnEditedMapTabAsks`.
- A program that keeps editing a map holds a close or a quit at its question. Open. Filed as
  `spec/bugs/20261222-a-program-that-keeps-editing-a-map-holds-a-close-or-a-quit-at-its-question.md`, committed as
  "File that a program that keeps
  editing a map can hold a close open". It lays out four options for the bound.

## Final review

The final review ran over the run's sixteen commits, with every specs commit, and was also the run's ADR review. Its
fixes are in "Record the final review's corrections", which carries this report.

- No correctness or security defect in the code it read. The range adds or edits no ADR. The two rows do not collide:
  the members that lost their defaults are the host's, so no applet's conformance changed, and a Questions pane with an
  unanswered form closes and quits as before.
- Style: ten commit bodies opened by telling what the code did before, which the commit style forbids. None was pushed,
  so each was reworded. Two subjects over 72 characters were shortened. Every tree, author, and date is unchanged, and
  the branch moved only by a compare-and-swap of its old tip.
- Proposal, a correction of fact in UTERM-083, which is frozen: Impacts said every applet takes the defaults for the
  new members. The map viewer overrides them. Corrected, with a Decision Log entry that quotes the old text.
- Proposal, the same file: an amendment marker led to an entry that did not name its decision or quote it. A
  correction entry now does.
- Note, fixed: UTERM-084's last As built block said one UI test keeps the screenshots. Two do.
- Note, fixed: the flaky-test entry for the file replacement test said the tree touched no file-replacement code. The
  change under test did not, and an earlier commit of the day did, without causing the failure.
- Note, not acted on: three seams that exist for tests ship in release builds. All are internal.
- `adr-impact`, PLAUSIBLE against ADR-14 P15, not confirmed as a conflict: a program that keeps editing a map brings
  an unsaved question back after each answer. Cancel still ends it. The same loop is in the two discard questions, which
  the bug file did not name. The bug file is wider now, and UTERM-083's References link it. No deviation was added to
  the frozen proposal, since nobody chose this departure. Keeping the behavior needs a carve-out in ADR-14, and the
  fix the bug file leans to may clash with ADR-15, which is proposed. The ruling is the user's.
- `adr-impact`: the two ADR-05 deviations describe the final code. The P4 entry was written and widened by the run,
  and the user has not seen it. ADR-13, ADR-07, ADR-08, ADR-06, and ADR-14 C1 consistent. No decision earns an ADR.

The fixes changed only spec files and commit messages, so no test ran again. `proposals.py freeze` reports nothing
on UTERM-083, UTERM-084, UTERM-022, UTERM-016, or UTERM-048.

No ADR candidate came up in the run. No pinned guesses. No stash. No row is held or blocked.
