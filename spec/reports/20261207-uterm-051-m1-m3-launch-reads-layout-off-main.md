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
| UTERM-051 M2 | IN PROGRESS |
| UTERM-051 M3 | QUEUED |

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
