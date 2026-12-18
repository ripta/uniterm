# UTERM-082 M1 to M5: A Local UI Run Cannot Crash the User's Apps

Work-queue run of 2026-12-17, row 2 of 3. The run state is in `20261217-uterm-060-m7-evidence-at-time-limit.md`.

## UI runs stopped for this session

A UI run crashed Control Center as it ended. Per `CLAUDE.md` "UI Runs and Other Apps", the session starts no more UI
runs. Every UI class a later milestone names is recorded as not run.

- Report: `~/Library/Logs/DiagnosticReports/ControlCenter-2026-12-17-200936.ips`. It counts, since
  `XCTAutomationSupport` is among its loaded images.
- Control Center, pid 1086, had run since 2026-11-24. It died with `EXC_BAD_ACCESS` at `0x20`, at 20:09:32.94 local
  time. That was 50 ms after a `PaneInspectorUITests` run's tests finished.
- Crashed thread 6: `__66-[XCTAutomationSession initWithAccessibilityFramework:dataSource:]_block_invoke` +200, then
  `_dispatch_call_block_and_release`, `_dispatch_client_callout`, `_dispatch_root_queue_drain`,
  `_dispatch_worker_thread2`, `_pthread_wqthread`, and `start_wqthread`.
- The reach: at 20:07:22.142 local time, testmanagerd (pid 95534) logged "Found interrupting elements" naming pid 1086,
  while it checked a uniterm window. It then resolved pid 1086 to `com.apple.controlcenter` and opened a session for the
  runner, pid 95231. The test running then was
  `PaneInspectorUITests.testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem`. That is the test M3 chases for the
  WezTerm reach. The evidence points at testmanagerd's interrupting-element check, which reaches the app whose element
  sits over the target.
- The kept log is `.build/DerivedData-test/ui-test-kept-log.txt.gz`.

## M1: Tests stop naming the user's apps

Status: DONE.

### What changed

- A test-owned app, `UITestOtherApp`, builds from `UITestFixtures/` as its own target. The UI test target depends on
  it. Nothing embeds it in `uniterm.app`, and its App Sandbox is off.
- The six sites that named Calculator call `bringOtherAppForward()`. It launches the fixture by URL from this build's
  products, and terminates it in teardown. A missing fixture fails the test, so a dropped dependency cannot pass six
  tests unrun.
- `MenuBarUITests.testTheDropDownRendersLikeASystemMenu` no longer reaches Control Center.
- `scripts/check-sandbox-off.sh` checks the fixture. It fails when any build file names the fixture's product, whatever
  the copy phase is called. `make check` runs its new `--self-test` first.
- The other path-list checks scan `UITestFixtures` too.

### Checks

| Check | Result |
|---|---|
| `make lint` | pass |
| `make check` | pass |
| `make test-ci` | pass |
| `make test-app`, the full suite, before the review fixes | pass: 485 tests, 0 failures, 61.7 min |
| The five touched classes, before the fixes | 78 tests, 1 failure in `TextViewerUITests` |
| `TextViewerUITests` alone, before the fixes | the same test failed again, while Chrome and WezTerm took the front |
| The five touched classes, after the fixes | 78 tests, 2 failures in `PaneInspectorUITests` |
| `PaneInspectorUITests` alone, after the fixes | 23 tests, 1 failure; this run crashed Control Center |

The scope was the plan's: the full suite, since `OtherAppForeground.swift` is a shared UI test helper and the fixture
joins the UI test bundle.

### Unowned failures

None of these tests uses the fixture. Each passed in the full suite and in the first scoped run, and no file they read
changed between those runs.

- `TextViewerUITests.testAnEditedFileReloadsInPlaceAndByRename` failed twice before the fixes, with two different
  messages. Its traced run shows the fixture terminated before the test began. The second run had Chrome and WezTerm
  take the front. The sighting is in `spec/flaky-tests.md` under Potential. The test now asserts that the launcher
  opened a text viewer, with a focus report, so the next sighting names which step failed. It passed with that
  assertion.
- `PaneInspectorUITests.testAMapsOwnMonitorNeverSeesAPickClick` failed at line 769, "a right-click ended pick mode".
  Chrome took the front 9 s before it.
- `PaneInspectorUITests.testPickingABackgroundTabExpandsItWithoutSelectingOrClosingIt` failed at line 473, with no
  other app in front.
- `PaneInspectorUITests.testAPickClickOnAWindowThatIsNotKeyLeavesItUnkeyedAndBehind` failed at line 646. The run waited
  on the screen lock behind another session's UI run, from `.claude/worktrees/develop-canvas-applet`.

The three `PaneInspectorUITests` failures are not yet in `spec/flaky-tests.md`. The Control Center stop came first.

Other crash reports seen did not count. They were `xctest` reports from `test-ci`'s stuck-test fixtures, and about 40
`elastane` reports. Neither loads `XCTAutomationSupport`.

### Review

- A missing fixture skipped tests: fixed, it fails them.
- The `TextViewerUITests` failure: traced. The fixture is not involved, and the cause stays unresolved.
- The embed check missed a copy phase not named "Embed": fixed, with self-test cases.
- A false claim in the fixture's header, a long line, and reasons repeated at three sites: fixed.
- The As built block read as a code description: cut to decisions and residuals.
- `adr-impact`: consistent with ADR-10, since the fixture is not a shipped helper. No conflicts.

### Restart

The first implementer stalled 35 minutes on a permission prompt for a direct script run. It was stopped. A fresh
implementer continued from its partial work, with a closed list of commands.

### Best guesses

- The fixture's bundle ID is `dev.uniterm.UITestOtherApp`. Nothing depends on it, since later milestones classify by
  path.
- Its window is 96 by 64 points at the screen's bottom-left corner. The lowest frame a test plants starts at y 80.

## M2: Each run lists the processes it reached

Status: DONE. The run stopped after this milestone, at the user's request. M3, M4, and M5 did not start.

### What changed

- `scripts/ui-run-reaches.py` reads the run's `testmanagerd` lines and the runner's own marks. It lists each process
  outside the build that the run opened a session into, with its bundle ID, pid, path, and the running test.
- `scripts/run-ui-tests.sh` calls it on every exit path: pass, fail, Ctrl-C, and SIGTERM. Its output goes to standard
  error, so the class list on standard output stays clean. A passing run whose list fails exits nonzero.
- The runner logs "Runner bundle:" at each test's start and "Launched uniterm" after each launch.
- `scripts/report-crash-reports.py` no longer calls every path under `/Users/` the build's own. A redacted report
  counts as the build's own when its main image's UUID matches an executable in the products, or `xctest` started it.
- `ui-run-reaches.json` sits beside the kept log, for the later milestones. It is written only when the list was read.
- `CLAUDE.md` "UI Runs and Other Apps" says what a session does with the list.

### Checks

| Check | Result |
|---|---|
| `make lint` | pass |
| `make check` | pass |
| `make test-ci` | pass, with fixtures for the parser, the exit paths, and the crash classifier |
| `xcodebuild build-for-testing` | pass. It compiles the UI test bundle and runs no test |
| The parser on the 2026-12-12 log, with a runner mark added | 46 endpoints: WezTerm and Calculator outside, as the proposal says |
| The parser on the 2026-12-17 log, with a runner mark added | Chrome, Control Center, and WezTerm outside |
| The parser's patterns on a CI kept log | match all 162 endpoint lines, 2,736 session lines, and 700 bundle lines |

The scope was the plan's, less the UI classes.

### UI checks not run

UI runs stopped this session. So these did not run:

- `make test-app-select UI_TESTS='PaneInspectorUITests MenuBarUITests'`, the end-to-end proof of the after-run step.
- The failing-run case through a real UI run.

No log yet holds the new runner marks. The first real UI run is the first proof that they arrive. A real run should
print a count of endpoint requests above zero, or a list. "No UI test ran in this window" after a real run means the
runner's bundle path did not match the products folder.

The step's own `log show` predicate has not run on CI. The CI kept log above used the kept-log predicate.

### Facts for M3

The 2026-12-17 run that crashed Control Center reached three processes outside the build, not one:

- Chrome, pid 4023, at 20:07:21.054, in `testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem`.
- Control Center, pid 1086, at 20:07:22.150, in the same test. That is 8 ms after the "Found interrupting elements"
  line that names it.
- WezTerm, pid 69378, at 20:07:56.016, in `testExpandingACollapsedTerminalTabShowsItsProcess`.

### Best guesses

- **The CI-only checks moved to a new M6, by amendment.** M6 takes M2's read on every CI shard, M3's CI cross-check,
  and M4's throwaway-branch proof. It also turns the CI failure on. The run never pushes. A queue row for M6 follows
  the M1-M5 row. If this is wrong, the three bullets go back, and M2 to M4 wait on CI runs.
- **The other-worktree check moved from M2 to M3, by amendment.** It needs a local UI run, and M3 is the next
  milestone with one.
- **Exit codes.** The list exits 1 when `log show` fails, when a runner launched uniterm and no endpoint line names
  its session, or when endpoint lines name a session that is no known runner. It exits 0 when the window holds no
  endpoint line and no runner of this build.
- **An identity must come before the reach.** A reach with no identity line at or before it counts as outside. Every
  reach in both real logs had one, 27 of 27 and 46 of 46.

### Pending override for the user

The decision "What does a run do when its after-run list names a process outside the build?" says a process is the
build's own when "its responsible process does" sit under the build products. That half is not built.
`testmanagerd`'s lines never name a responsible process, and most reached processes have exited by the run's end. So a
process uniterm starts outside the products, such as a WebKit content process, counts as outside. The decision's text
is unchanged. A `**Pending override:**` line sits under it.

### Review

- M2 marked DONE with a check not run: fixed, the check moved to M3.
- The dropped responsible-process rule: recorded as a pending override.
- An unrecognised runner passed empty: fixed, it fails and names the session pids.
- A failed list still wrote its JSON and a clean summary line: fixed.
- The crash classifier matched by executable name: fixed, it matches the main image's UUID.
- A reach borrowed an identity line from after it: fixed, the fallback is gone.
- A stale usage line in a bug file, a long As built line, and a comment about another file: fixed.
- A second Ctrl-C could skip cleanup: fixed.
- `adr-impact`: no conflicts, and no uncovered decision.

### Left open

- Landing M2 turns the launch guard on in CI. If CI's log lacks the lines under the new predicate, every UI shard
  fails. The line shapes match on a CI kept log, which is the evidence so far.

## Second Run: M3 to M5

A second work-queue run on 2026-12-17 took `next 1`, with UTERM-060 held, since its M5 trigger is WAITING. This report
carries that run's state.

| Milestone | Run status |
|---|---|
| UTERM-082 M3 | DONE |
| UTERM-082 M4 | DONE |
| UTERM-082 M5 | DONE, with its real UI run not run |

### Correction before the milestones

"Drop the responsible-process half of UTERM-082's ownership rule, which nothing can read" removed the part of two
decisions that named a responsible process, along with the Pending override on it. Nothing logs a responsible
process, so it was never a choice. It is a correction of fact.

### UI runs held

`testmanagerd` pid 95534, which served the run that crashed Control Center, went inactive at 21:09:24. launchd logged
"service inactive: com.apple.testmanagerd". It left no crash report. The daemon exits on its own after about an hour
idle. Chrome, pid 4023, and WezTerm, pid 69378, still hold sessions from it, and the next UI run starts a new daemon.
This exact test reached both of them. So no UI run starts until the user reopens both. The user was told at once.

`CLAUDE.md` "UI Runs and Other Apps" says the daemon does not restart by itself between runs. The idle exit above
contradicts that.

### M5's first check, measured early

`log show` with the list's predicate over 3 days, from 2026-12-14 22:05, took 48.0 s and returned 17,869 lines with 799
endpoint lines. The earliest line was at 17:49:20 on 2026-12-17. A `testmanagerd` read from 2026-12-12 to 2026-12-17
12:00 found 5,142 lines, none of them endpoint, session, or test-mark lines. So the 2026-12-12 endpoint lines are gone
at 5 days. `log show` also refuses to run in the sandbox: "Cannot run while sandboxed".

## M4: CI fails on a reach outside the build

Status: DONE.

- `scripts/ui-run-reaches.py --check <json> --on-outside warn|fail` reads a shard's list. With `fail`, any entry
  outside the build fails the shard, whether or not the process still runs. A list that is missing or damaged fails
  with `fail` and warns with `warn`.
- The `app` job's step "Check the processes this shard reached" ships with `warn`. Changing it to `fail` turns the
  failure on. The step has a 1-minute limit, and the job limit rose from 69 to 70.
- The check step makes the only annotations. The list itself makes none, so no entry shows twice.

### Checks

`make test-ci`, `make lint`, and `make check` passed. A Ruby YAML parse of `ci.yml` passed. `shellcheck` showed no new
findings. No UI class ran, since the UI targets did not change. The step has not yet run on CI.

### Review

- A docstring with a chained sentence and a repeated reason, and a redundant fixture comment: fixed.
- The As built block repeated the Decision Log's reasons: fixed.
- `adr-impact`: no conflicts. ADR-18 is a loose fit, advisory only.
- Note for M6, not acted on: once the check fails a shard whose tests passed, the kept log is not collected and the
  list is not uploaded. M3-style digging would then lack the gesture records. A cheap fix is to collect the log when
  the check step fails, and to add `ui-run-reaches.json` to the upload paths.
- The freeze shows hunks with origin `other` on UTERM-003, 010, 017, 042, 058, 072, and 075, left for the user.

### Best guesses

- A missing or damaged list fails closed once the failure is on.
- The check step owns the annotations.
- The switch is a required `--on-outside` option with no default.

## M5: A run warns and stops for an app a past daemon reached

Status: DONE. Its real UI run did not run, since Chrome, WezTerm, and Finder still hold sessions from the daemon that
exited. The review found Finder's reach at 18:51.

### What changed

- `scripts/ui-run-record.py` keeps the per-user record in `~/.local/state/uniterm/ui-run-record/`, behind its own lock
  and atomic renames. `scripts/run-ui-tests.sh` runs its start step after the screen lock, and its finish step from
  the exit trap.
- A start refuses while a recorded app still runs and the daemon that reached it does not. The refusal gives a step
  for each kind of process. There is no override.
  - The Makefile UI recipes set `UNITERM_UI_RECORD_DIR=''` literally, so no variable can move a run off the record.
    `make test-ci` reaches a scratch record by calling the script directly.
- A run ended by SIGKILL leaves a marker. A witness `logger` line marks its window, and the marker is written after it.
  The next start reads that window first. A window that aged out of the log refuses.
- The closing summary tells the user to reopen each reached app now.
- `CLAUDE.md`:
  - It corrects the daemon fact: the daemon exits after about an hour idle.
  - It forbids a session from acting on a refusal or a closing summary.
- The start-of-run read since the last read is not built. The log keeps too little.

### Checks

`make test-ci`, `make lint`, and `make check` passed, with about 50 new fixtures. `bash -n` passed, and `shellcheck`
showed no new findings. No UI run.

### Review

Nine findings, all fixed:
- the record-folder variable worked as an override
- a decision narrowed only in the log
- an untagged Decision Log entry
- two facts in As built: the `logger` line lands, and the log holds about 5 hours
- the marker was written before its witness line
- a false warning after SIGTERM
- CLAUDE.md's "any idle gap"
- the never-act rule, extended to the closing summary
- stacked clauses in printed text

`adr-impact` found no conflicts. ADR-18 is outside its scope.

### Cost to know about

The log store held about 5 hours at 22:45. A run ended by SIGKILL, followed by a gap of a few hours, makes every later
start refuse until the user logs out and deletes the marker. That is the fail-closed choice the user made on
2026-12-16. A silent window sticks the same way, though no real input is known to make one.

### Best guesses

- The finish step reads the log over its own window, not the list's JSON.
- An `application.*` launchd label goes by activation policy.
- Endpoint lines from a session with no runner mark are recorded as outside the build.
- The record runs on CI too. A fresh runner has no record, so it never refuses there.

## Final review of the second run

No code findings. The review checked how M2, M4, and M5 fit: the JSON the CI check reads, what the finish step reads,
the exit path's order, and the record on CI. It also checked the range for ADRs, and it adds or edits none.

- The correction left the two narrowed decisions without an Amended marker: fixed. Both now say `Decided by: user,
  2026-12-17`, since the user approved the fix that day.
- A Makefile comment sat above the wrong definition: fixed.
- A leftover short line in M2's As built: rewrapped.

`make test-ci` passed after these fixes.

The row stays in `queue.md`, since M3 is held. No row review ran, since the row is not finished.

### Commits of the second run

1. "Drop the responsible-process half of UTERM-082's ownership rule, which nothing can read"
2. "Report each process a CI shard reached outside the build, as a warning for now"
3. "Refuse a UI run while an app an earlier daemon reached still runs"
4. "Mark UTERM-082's two narrowed decisions as amended, and move a Makefile comment off the wrong definition"
5. "Record the end of the UTERM-082 M3-M5 run"

## M3: The reach into WezTerm is found and removed

Status: DONE. The user told the run to go ahead with UI runs, and later not to open any other app.

### The crash

The first UI run opened Chess, as the plan's best guess. It failed before testing: "Timed out while enabling
automation mode." Chess was closed before the next run, and no run opened another app after the user forbade it.

The rerun of `PaneInspectorUITests/testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem` at 23:19 reproduced the
reach, and crashed WezTerm, pid 69378, as the run ended.

- The report is `wezterm-gui-2026-12-17-231925.ips`. It shows `EXC_BAD_ACCESS` at `0x20`, in `XCTAutomationSupport`
  `__66-[XCTAutomationSession initWithAccessibilityFramework:dataSource:]_block_invoke` +200.
- It counts under `CLAUDE.md`. The user said WezTerm runs inside a terminal multiplexer, so no work was lost. The user
  then asked for the narrowed UI runs below.

### Cause and fix

- The test clicked a tab header 49 points below the inspector panel's visible part. XCUITest auto-scrolled at the
  last pointer position, which lay over no uniterm window. testmanagerd opened a session into WezTerm between its two
  interrupting-element checks.
- `clickInScrollView` in `UITests/UITestWheel.swift` wheels the scroll view until the target is visible, then clicks
  it through a window-relative point. A wheel that moves nothing turns the direction around. The two tab-header tests,
  three other panel clicks, and `TextViewerUITests.testTheContentsSidebarListsMarkdownHeadings` use it.

### Checks

| Check | Result |
|---|---|
| `make lint`, `make check`, `build-for-testing` | pass |
| The three changed tests, after the fix | 3 passed, no session outside the build in 3 endpoint requests |
| `PaneInspectorUITests` whole | 23 tests, 1 failure, no session outside the build in 24 endpoint requests |
| The three changed tests, after the review fixes | 3 passed, no session outside the build in 3 endpoint requests |

No new crash report followed any of these runs.

The one class failure was `testAPickClickOnAWindowThatIsNotKeyLeavesItUnkeyedAndBehind`, at line 46 in
`openFromWindowMenu`: "point.x != INFINITY". WezTerm, pid 68607, was in front from 23:31:28.88 to 23:31:31.76. The
change does not touch that line. What brought WezTerm forward is not confirmed. A Command key from outside the run
showed in the 23:19 log, which may mean the person at the machine switched apps. M1's run failed this test too, at a
different line, for a different reason.

### Review

Three findings, all fixed:
- the wheel direction never flipped on a machine whose scroll setting is the opposite one
- a false claim that M1's run failed the same way
- a repeated doc comment

`adr-impact` found no conflicts.

### Not run

The rerun with an app outside the build in front, and the run with another worktree's uniterm open, did not run. The
user forbade the run from opening any other app. M3's checks are amended to match.
