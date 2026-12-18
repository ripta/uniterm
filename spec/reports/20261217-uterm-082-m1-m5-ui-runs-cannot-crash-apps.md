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
