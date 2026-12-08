# UTERM-051 M1-M3: the launch reads the layout off the main thread

This is the only row of the `/work-queue` run that started on 2026-12-07 with no arguments, which means `next 1`. It
carries the run state.

## Run state

- Base commit: "8< --- snip ---", on top of "Correct two notes in the UTERM-050 and UTERM-048 proposals".
- The run is serial, in the main checkout. No row branches or worktrees.
- Specs live in the code repo, so each milestone commit carries its proposal edits and this report.

| Milestone | Run status |
| --- | --- |
| UTERM-051 M1 | DONE |
| UTERM-051 M2 | DONE |
| UTERM-051 M3 | DONE |

No row is held or blocked.

Planning notes:

- `proposals.py next` skipped UTERM-029 M1-M3, because UTERM-026 has no queue row for its unfinished milestones.
- `make ci-waiting-evidence` reported the UTERM-060 M5 and M7 checks as WAITING. Neither row is in this run. The
  first-try count reads 26 of 50, so that check is still WAITING. GitHub would not serve 26 app jobs' logs. They bear
  only on UTERM-060, so the run left them unread.
- The plan asked no question.

## Check scope

`CLAUDE.md` "Test Scope" governs. The project has no suite map, so the gating and first-try factors were skipped.

- Every milestone: `make fmt-check`, `make lint`, `make check`, `proposals.py check`, and the full `make test-package`.
  Each milestone changes WindowKit or AppletKit, which every package test target depends on.
- M1 and M2: the full `make test-app`. The command dispatch path and the launch are app-wide code.
- M3: `make test-app-select` on the UI classes that close and reopen panes.
- The implementer runs the sandboxed checks. The coordinator runs each UI suite through `cg_run` under
  `caffeinate -dimsu`.

## Best guesses from the plan

- UTERM-052 M2 has not landed. M2's restore value carries each browser record's tree, and nothing adopts it yet. The
  proposal's own risk "UTERM-052 M2 lands after M2" covers this. If wrong: nothing changes until UTERM-052 M2.
- The delegate's `earlyOpens` moves into WindowKit. It rests on M1's "the app delegate only forwards". If wrong: the
  array moves back, with no behavior change.
- A Hide from outside the app is seen through `NSApplication.didHideNotification`. It rests on M1's second check. If
  wrong: the Dock menu's Hide during a launch is undone by the launch's activate, as today.
- M2's and M3's "does not grow" checks assert a count of main-thread typed decodes. Timings are recorded, not
  asserted. It rests on `CLAUDE.md` "Flaky Tests". If wrong: a timing assertion is added.
- The launch thread and the close-time step get an explicit stack size. It rests on M2's "A layout at the codec's
  deepest nesting decodes on the thread the launch uses". If wrong: a deep layout overflows a default 512 KB stack.
- The terminal's build reads and deletes scrollback files on the main thread. The proposal does not cover it, so the
  run files a bug and leaves it.
- The user's decisions stay as written: the early wait with no pending pane, Quit during the read, and the terminal's
  ADR-08 deviation.

## M1: User commands wait for the launch

Commits: "Hold app commands until the launch finishes". A separate commit, "Log a palette title test failure with
hardware keys in its terminal", records the unowned failure below and files a bug.

### What was built

- `LaunchGate`, a `@MainActor` class in WindowKit, holds app-scope command IDs until the launch finishes. It replays
  them in arrival order through the active controller, or with no window when none is open.
- The hold sits in `CommandMenu.performCommand` and `CommandRegistry.runWithoutWindow`, where menu clicks and key
  equivalents meet. Quit is exempt. Pane-scope and window-scope commands are not held, since no window is key during a
  launch.
- The registry owns the gate's replay closure. `CommandMenu.init` sets `registry.appCommandRunner`, and the registry
  reads it at replay time. The order of building the menu and assigning the gate does not matter.
- The gate owns the activate. `finish()` activates the app once, then replays. The delegate calls only
  `launchGate.finish()`.
- A held Dock click answers `false` and replays as "open a window only if none is open".
- The delegate's early Finder-open array moved into the gate. `receiveOpen` keeps opens until `connectOpens` hands
  them to the coordinator, in order.
- A held Hide, and a Hide from outside the app seen through `NSApplication.didHideNotification`, set one flag. The
  gate hides once after the whole replay.
- A command that arrives during the replay goes to the end of the line.
- `AppCommandHooks` gained a `quitApp` hook, which defaults to `NSApp.terminate(nil)`, so a test can drive Quit.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check` | pass, before and after the fix round |
| `proposals.py check` | no finding on UTERM-051; one on UTERM-048, below |
| `make test-package-select PACKAGE_TESTS=LaunchGateTests` | 19 tests pass, 1.5 s |
| full `caffeinate -dimsu make test-package` | pass, 863 s; after the fix round, pass, 919 s |
| `xcodebuild build-for-testing` with the Makefile's flags | TEST BUILD SUCCEEDED |
| full `caffeinate -dimsu make test-app` | 411 of 412 pass, 3,096 s; the one failure is below |
| `caffeinate -dimsu make test-app-select UI_TESTS=CommandPaletteUITests` | 22 of 22 pass, 144 s |

### Unowned failure

`CommandPaletteUITests.testAProgramTitleShowsNeutralizedAsATab` failed once in the full run, at
`CommandPaletteUITests.swift:382` with "the title was not neutralized".

- Attempt: the class alone on the same tree passed 22 of 22. A passing rerun proves nothing, so the log was read too.
- Evidence: the kept log shows two hardware `keyDown` records, `source_pid=0`, in the test's terminal just before it
  typed its `printf`. A hardware Command press followed, and WezTerm took the front 2.2 s later. Someone was typing as
  uniterm took the front. No synthesized key stalled or went missing.
- The change does not own it. The gate holds only app-scope commands, and the test's chords are a window command and a
  terminal command. Both ran. `finish()` activates the app where the delegate did before, so launch timing is the same.
  The test has three earlier sightings in `spec/flaky-tests.md`, all before this change.
- Uncertain: which keys landed, and what the terminal held. The recorder keeps no key code for a hardware key.
- `spec/flaky-tests.md` has the new sighting. No fix follows, since no test change cures outside input.

A side finding from the diagnosis: the test's `openTab` helper returns in about 0.2 s, likely satisfied by the first
tab's prompt, so its wait proves nothing about the new tab. It is not this failure's cause. It is filed as
`spec/bugs/20261207-palette-ui-test-open-tab-wait-proves-nothing.md`.

Scope: the planned one, with nothing widened. The changed files stayed inside `WindowKit/**`, its tests, and
`App/AppDelegate.swift`. The reach check was not run as a separate step, since M1 already takes the full suite and a
reach could add nothing.

Test cost: `LaunchGateTests` runs 19 tests in 1.5 s. `make test-cost` was not run.

### Best guesses

- **A held Hide applies once after the whole replay, not at its arrival position.** M1's first check says held
  commands replay in arrival order, and its second says a held Hide leaves the app hidden once the windows are up. A
  Hide replayed in place is undone by a later Settings, Controllers & Permissions, or routed open, each of which
  activates the app. The second check is the narrower one, so Hide yields its position. If wrong: Hide replays in
  place, and a later held command can show the app again.
- **"Today's placement" of a Finder open plus a Cmd-N is a model.** The test compares a Cmd-N pressed after
  `launchFinished()` returns with a Cmd-N held and replayed. Both give one window with two panes. The real app's order
  of the coordinator's drain task against the next event is not settled by a package test. If wrong: the held Cmd-N
  and the Finder open land in a different arrangement than today's launch gives.
- **The missing-layout-folder path is tested as a model.** The delegate owns that branch with no `LayoutPersistence`.
  The test makes the same calls and cannot prove the delegate takes the branch. The failed-lock and second-instance
  paths run the real `LayoutPersistence`.
- **The gate takes an `activate` closure.** The plan had the delegate call finish after `NSApp.activate()`. The review
  found that order untested, so the gate now owns it.

### Review findings

| Finding | Disposition |
| --- | --- |
| The replay-after-activate order lived only in the delegate, and no test failed if it moved | fixed: the gate activates, then replays; `testTheGateActivatesTheAppBeforeItReplaysAnything` |
| A held Hide ahead of a window-opening command may end with the app visible (PLAUSIBLE) | trace confirmed it for Settings, Controllers & Permissions, and routed opens; fixed: Hide applies once after the replay |
| Assigning the gate after the menu was built would replace the menu's replay closure (PLAUSIBLE) | fixed: the registry owns the closure; a test assigns the gate after the menu |
| Two test names overclaimed: the missing-folder case and the Finder-open placement | fixed: split, renamed, and each doc says what it cannot prove |
| Two comments packed several ideas into one block | fixed |
| The status bar's `onCommand`, `onActivate`, and `onDismiss`, and the palette's `attempt`, reach app commands without the gate | no finding for M1, since both need a window; recorded in the As built block as a condition on M2 |
| ADR check | no conflict, no new deviation; ADR-08, ADR-04, ADR-07, and ADR-03 consistent |

No ADR candidate passed the bar. The ADR check named two local choices, the hold with Quit exempt and the unheld pane
commands, and both are already in the proposal's settled decision.

### Bugs found

None.

### Left for the user

- `proposals.py check` reports UTERM-048: the settled decision "A floating panel" carries a `**Pending override:**`
  the user has not answered, and the proposal is implemented. This run did not make that edit and left it alone.
- `proposals.py freeze` reports hunks with origin `other` on three implemented proposals. This run made none of them.
  - UTERM-003: the REPL's event loop text, amended 2026-12-07, and its Decision Log entry.
  - UTERM-017: the refused-drop banner bullet, amended 2026-12-06, and its Decision Log entry.
  - UTERM-042: the two-line menu item bullet, amended 2026-12-06, and its Decision Log entry.

### M2 lookahead

A read-only planner wrote M2's plan while M1 was in review. It wrote no file in the repo. The M2 implementer gets the
plan, and reads M1's commit before it writes.

## M2: The launch reads and decodes off the main thread

Commit: "Read and decode the layout off the main thread at launch".

### What was built

- `AppletRestoration` in AppletKit pairs a `@Sendable`, synchronous step with a `@MainActor` build, in one
  registration. An `async` step does not compile. `AppletRestorers.prepare` never throws. A step that throws, or an
  unregistered type, gives a build that throws, and the host makes a placeholder that keeps the exact bytes.
- All eight applet types, the launcher, and the debug fixtures register pairs. The browser's and the launcher's
  decodes moved out of their inits. `BrowserRestoreValue` carries each record's `JSONValue` tree in `recordTrees`.
- `LayoutStore.readForLaunch` runs off the main thread: marker, file, decode, marker write, then every pane's step.
  It moves nothing aside. `commitMoveAside` and `abandonLaunch` run on the main thread. `beginLaunch` is gone.
- The read runs on a thread whose stack is the larger of the main thread's and 8 MiB.
- `LayoutPersistence.launch` takes a completion. The restored windows open and the completion runs in one main-thread
  turn. The completion runs `launchFinished`, the palette sync, the gate's finish, the debug error post, and the hooks.
- A quit during the read answers `terminateLater`. The completion then opens no window, moves nothing, replays
  nothing, restores the marker's count, releases the store, and replies.
- `UnitermApplication.terminate(_:)` drops a repeated terminate while that quit is held. See "A bug the UI run found".
- The kept-aside copy runs on the saver's queue through `LayoutSaver.runBeforeSaves`, ahead of any save.
- Undo reopen runs the step and the build back to back on the main thread, until M3.
- `App/LayoutReadHoldTestHook.swift`, DEBUG only, holds the read until a release file exists. It watches with a
  dispatch source. It also writes a file when the delegate takes a quit, so a UI test can wait for it.

### Timings

Debug build, with a stub build, so view building is not counted. Recorded, not asserted.

| Browser tabs | Off the main thread | Main-thread commit | Main-thread typed decodes |
| --- | --- | --- | --- |
| 5,000 | 114 ms | 47 ms | 0 |
| 50,000 | 1,030 ms | 35 ms | 0 |

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check` | pass, after each fix round |
| `proposals.py check` | no finding on UTERM-051; the UTERM-048 one stands |
| full `caffeinate -dimsu make test-package` | pass, 845 s; after the review fixes, 880 s; after the quit fix, 851 s |
| `xcodebuild build-for-testing` | TEST BUILD SUCCEEDED |
| `make test-app-select UI_TESTS=LayoutUITests`, first run | 14 of 15; the second-quit test asked for a signal that never comes |
| the same, second run | 14 of 15; the reshaped test found the bug below |
| the same, after the fix | 15 of 15, 52 s |
| `make test-app-select` on `RestoredGroupAdoptionUITests`, `PlaceholderPaneReviewUITests`, `WindowsUITests`, `BrowserUITests` | 28 of 28, 169 s |

The plan named the full UI suite for M2. The user objected when it started, so it was stopped after about 12
minutes. The run used the classes that restore a layout, show a placeholder, or restore browser tabs. CI runs the
full suite on the pull request.

Scope: the planned one. The file list stayed inside the assumed paths, plus `App/Main.swift` and
`App/UnitermApplication.swift` for the quit fix, which `App/**` already covered.

### A bug the UI run found

A second Cmd-Q during the launch read ended the process at once, while the read still ran.

- How it showed: `testARepeatedQuitKeyDuringTheHeldReadStillEndsInTheFirstQuit` failed with "the app quit before the
  read ended". There was no crash report, so it was an exit.
- Why it matters: the completion never ran. The marker was not put back, so a quit counted as an unfinished launch.
  It broke M2's check that a second quit "neither cancels nor repeats the first".
- Evidence: the first run's test waited for the delegate to be called a second time, and it never was. The app's input
  record of the second Cmd-Q was the last line the process logged.
- Fix: `UnitermApplication.terminate(_:)` returns while `LayoutPersistence.isHoldingQuit` is true. The first quit
  still goes through `applicationShouldTerminate`.
- Unresolved: the exact point where AppKit exits is inferred, not observed. A second `terminate(_:)` with a
  `terminateLater` reply pending ends the process without asking the delegate. Whether a logout's quit event also
  goes through `terminate(_:)` is not confirmed. The As built block says both.
- The test failed on the unfixed code for the reason the bug describes, and passes after the fix.

### Best guesses

- **The hold sits after the marker write and before the steps.** That way the quit tests exercise the marker's
  restore. If wrong: the hold moves ahead of the read, and the app's quit tests no longer cover the restore.
- **A failed move restores the marker's earlier count.** Today a launch that throws never counts. If wrong: a failed
  move counts toward the crash bound.
- **The repeat branch in the delegate answers `terminateLater` and stores no second reply.** The keyboard cannot
  reach it after the fix. It rests on M2's "neither cancels nor repeats". If wrong: a caller that reaches it leaves
  AppKit waiting for a reply that the first quit's reply already gave.
- **The marker clears in a main-queue hop after the completion.** It rests on M2's "cleared only after the launch
  finishes".

### Review findings

| Finding | Disposition |
| --- | --- |
| A second quit answered `terminateCancel`, which may cancel the first (PLAUSIBLE) | trace could not settle it by reading; changed to an answer that cannot cancel; the UI run then found the real defect above |
| The quit UI test released the read before the app had handled Cmd-Q (PLAUSIBLE) | fixed: the hook writes a file when the delegate takes the quit, and the test waits for it |
| No test ran a real applet build under the decode probe | fixed: browser, terminal, and text viewer builds assert a count of 0 |
| Two `@unchecked Sendable` wrappers looked unneeded (PLAUSIBLE) | trace confirmed; removed, and it compiles under Swift 6 |
| The probe counts three entry points only (PLAUSIBLE, low) | its doc comment now says the count is a convention |
| M2 marked `DONE` with its UI checks unrun | the commit waits for the UI run instead |
| The windows open and the gate finishes in one main-thread turn, M1's condition | satisfied; `testTheRestoredWindowsOpenAndTheCompletionRunsInOneMainTurn` pins it |
| ADR check | no conflict; ADR-08 deviates as the proposal records; ADR-03, 05, 06, 07, and 18 consistent |

The delegate's completion wiring has no test of its own. Only `LayoutPersistence` is pinned. The reviewer read the
delegate and found no suspension between the windows opening and the gate's finish.

### ADR candidates

None passed the bar. The implementer named three: the restore pair contract, quit during the launch read, and the
read and commit split. The ADR check found each one either internal to one component or already stated by ADR-03,
ADR-06, ADR-08, and proposed ADR-18.

### Bugs found

- Fixed, in M2's commit: the second quit that ended the process, above.
- Filed: `spec/bugs/20261207-terminal-restore-reads-scrollback-files-on-main-thread.md`. The terminal's build reads
  and deletes scrollback files on the main thread. Confirmed by reading the code. It needs a design call on where the
  read happens. The ADR check notes that the proposal's ADR Deviations entry does not name this file I/O.
- Closed: `spec/bugs/20261122-layout-launch-read-runs-on-main-thread.md` is marked fixed.

### M3 lookahead

A read-only planner wrote M3's plan while M2 was in review. It wrote no file in the repo. It found that all four M2
steps already read the undo state inside the step.

### The test scope rule changed mid-run

The user asked why the full UI suite ran. Nothing required it. The plan read "app-wide code" in `CLAUDE.md` "Test
Scope" too broadly, and the rule's own text saved a full run for a milestone. The rule now says a milestone and a
review run the classes that check the changed behavior. Commit: "Scope UI runs at milestones and reviews to the
changed behavior". M1's full run, about 50 minutes, had already been spent.

## M3: Undo reopen prepares its restore value when the pane closes

Commit: "Prepare a closed pane's restore value off the main thread".

### What was built

- `ClosePreparation` is a reference-type box. One condition guards the prepared applet.
- A pane close starts the step on its own thread, with the launch read's stack size and user-initiated priority. It
  captures the description and the restorers, holds the box weakly, and captures no controller.
- `reopenPane` checks the fit, waits on the box only if the result is absent, then builds. The wait is a true block.
- An entry that does not fit, or whose insert fails, keeps its box. Eviction, removal, and a window close drop it.
- The spawn calls `pthread_create` directly, which reports failure. If the thread cannot start, the first reopen
  runs the step itself. That fallback decodes on the main thread.
- The four steps already covered their undo state, so no step changed.

### Timings

Debug build, browser pane, 512 bytes of history per tab, stub build. Recorded, not asserted.

| Browser tabs | Main-thread close | Step off the main thread | Main-thread reopen | Main-thread typed decodes |
| --- | --- | --- | --- | --- |
| 5,000 | 2 ms | 15 ms | 11 ms | 0 |
| 50,000 | 2 ms | 136 ms | 10 ms | 0 |

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check` | pass, after each round |
| `proposals.py check` | the two lifecycle findings the row's finish clears; the UTERM-048 one stands |
| full `caffeinate -dimsu make test-package`, before the review fixes | pass, 5,987 tests |
| the same, twice after the review fixes | 2 failures each, both in `ImageZoomTests`; see below |
| the same, a third time, run by the coordinator | pass |
| `xcodebuild build-for-testing` | TEST BUILD SUCCEEDED |
| `make test-app-select` on `PaneTreeUITests`, `TabsUITests`, `MapViewerUITests`, `BrowserUITests`, `PlaceholderPaneReviewUITests` | 60 of 60, 355 s |

Scope: UI classes that reopen a closed pane. The implementer reverted the change once, and three tests failed for the
reasons they name.

### Unowned failure

`ImageZoomTests` failed in two full package runs, a different test each run:
`testAZoomedFrameInAnHDRSpaceIsChargedAtHalfFloatSize`, then
`testAFrameForAnOldLevelArrivingLateIsNeitherShownNorKept`. Both timed out on a 20 s wait for sharp frames.

- M3 does not touch the image viewer. The class passes alone, and with M3's new test classes.
- Other sessions ran UI tests and builds on the machine during both runs. A third full run, with less beside it,
  passed. That does not prove the cause.
- A separate agent could not confirm the cause. Its hypothesis for the first failure: the wait needs three zoomed
  frames held while the animation plays, and a slow decode keeps that window from filling. The second failure has no
  named cause.
- Commit: "Stop two image zoom tests from waiting on a playing animation". The two tests stop the animation first.
  Every sharp-frame assertion now prints the zoom state and the warnings. The entry is in `spec/flaky-tests.md` under
  "Potential", unresolved.
- Uncertain: whether M3's new tests add the load that tips the wait over.

### Best guesses

- **One thread per close, with no cap.** A shared worker would make a reopen wait out earlier closes, past the bound
  of one pane's decode in the ADR-08 deviation. If wrong: a script that closes thousands of panes at once spawns that
  many threads, each with an 8 MiB virtual stack. A cap or a pool is a design call the run did not make.
- **A thread that cannot start falls back to the reopen running the step.** If wrong: that reopen decodes on the main
  thread, which the milestone exists to prevent. The other choice was a reopen that could hang.
- **The step holds the box weakly.** A dropped entry frees its value at once, and a step that has not begun is skipped.
- **The step starts after `describe()` returns.** The close's own encode stays on the main thread. Bug
  `20261122-browser-close-encodes-every-tab-history-on-main-thread` tracks it.

### Review findings

| Finding | Disposition |
| --- | --- |
| Five check bullets had no test or a partial one | fixed: failed insert, throwing build, priority, controller release, and a filled box freed after its step |
| The implementer amended the release check to "while its step is held" | restored to cover both the held and the ended case, each with a race-free test |
| If thread creation fails, the reopen blocks forever (PLAUSIBLE) | trace could not confirm what `Thread.start()` does; fixed by the fallback above |
| Each entry keeps the description and the typed value (PLAUSIBLE) | traced: storage is shared; the value adds about 7 MB at 50,000 tabs; no bug |
| One thread per close has no bound (PLAUSIBLE) | recorded in As built; left as a design call |
| As built listed test symbols; Decision Log entries had no tag | fixed; the run's entries carry `(autonomous, work-queue best guess)` |
| The held-step test assumes `reopenClosed` does not suspend after the build | stated in the test's comment |
| ADR check | no conflict; the wait stays inside the ADR-08 deviation accepted on 2026-11-22 |

Left untested: the real `pthread_create` failure, a script message through the script host, and the real terminal
and browser applets through the window's ledger. Their own pair tests cover the prepared path.

### ADR candidates

None. The ADR check called the thread-per-close box an implementation choice under ADR-08's recorded deviation.

### Bugs found

- Closed: `spec/bugs/20261122-undo-reopen-decodes-pane-on-main-thread.md` is marked fixed.
- Refuted: the lookahead's worry that the map viewer parses its unsaved document on the main thread. The parse runs
  in a concurrent function.

## Row review and final review

The row holds the whole run, so both reviews cover the same range. They ran as one review, with the ADR review
included. That departs from the command's two passes.

Commit: "Mark UTERM-051 implemented".

It found nothing to fix in code. It traced the quit path end to end and found no state where a terminate is lost
and never retried. It found no reopen that can run before the launch finishes, and no ADR conflict.

| Finding | Disposition |
| --- | --- |
| M2's As built said the UI tests were built and not run | fixed: it now gives the three tests that ran and what the third found |
| The Risks bullet on quitting during the read named `beginLaunch` | fixed as a correction of fact, with a Decision Log entry quoting the old text |
| The delegate's quit comment repeated another comment and narrated run history | fixed, comments only |
| This report's run state table listed M3 as in progress | fixed |
| The ADR Deviations section does not name the terminal's scrollback file reads | left for the user; see below |

Checks after the fixes: `make fmt-check`, `make lint`, and the test build pass. `proposals.py check` reports only the
UTERM-048 finding. No package or UI run was needed for comment and spec edits.

The proposal is `implemented`. The row moved from `queue.md` to the end of `history.md`.

## Left for the user

- **The terminal's scrollback reads and ADR-08.** The terminal's build reads and deletes scrollback files on the main
  thread. The acceptance of 2026-11-22 covered one tab per stored tab, not file reads. Bug
  `20261207-terminal-restore-reads-scrollback-files-on-main-thread` is filed. Whether the deviation text should also
  name it is the user's call.
- **One thread per close has no cap.** A cap or a pool is a design call the run did not make. A bug file holds the
  options.
- **Quit routes that skip `terminate(_:)`.** A logout's quit was not confirmed to pass through the guard. If it does
  not, it is held by `applicationShouldTerminate`, not dropped.
- **UTERM-048.** `proposals.py check` reports an unanswered Pending override on an implemented proposal. Not this
  run's edit.
- **Freeze hunks on UTERM-003, UTERM-017, and UTERM-042**, origin `other`. Not this run's edits.
- **`ImageZoomTests`** stays under "Potential" in `spec/flaky-tests.md`, cause unconfirmed.

## Verification the plan named and the run skipped

- **Viewing the held-read tests' screenshots.** Not done. A later UI run replaced the result bundle before it was
  read. The tests' own assertions are the evidence.
- **Launching the built app by hand with the hold hook.** Not done. The three held-read UI tests drive the same hook
  in the real app, and the run stopped taking the screen for more than its scoped runs.

## Crash folder

One report appeared during the run: `xctest-2026-12-07-214229.ips`, a `SIGABRT`. Its process is a copy of `xctest`
under the system temp folder, and its crashed thread sits in `nanosleep`. No frame is in uniterm's code. It reads as a
stand-in process that a package test ends on purpose. The other new reports are `ImageDecoderHelper` and
`DocumentDecoderHelper`, the helper processes the viewer tests crash on purpose. No `uniterm` report appeared.

## Bug filed at the end

`spec/bugs/20261208-pane-close-starts-a-thread-with-no-cap.md`, open and not confirmed, with three options.
