# UTERM-065 M1-M2 driver read scope

<!-- session-report owner: work-queue coordinator, 2026-12-03 -->

The user approved the work-queue plan on 2026-12-03. The run is `next 3`, which takes three rows: UTERM-065 M1-M2, UTERM-066 M1, and UTERM-055 M1. Every dependency is met. No row waits on a deploy, and the run has no pins.

## Run state

| Row | Milestone | Status |
| --- | --- | --- |
| UTERM-065 M1-M2 | M1 The driver read grant | IN PROGRESS |
| UTERM-065 M1-M2 | M2 Driver read access in replies and events | QUEUED |
| UTERM-065 M1-M2 | Row review | QUEUED |
| UTERM-066 M1 | M1 Package declarations and a verified spawn | QUEUED |
| UTERM-066 M1 | Row review | QUEUED |
| UTERM-055 M1 | M1 Exec capture frames | QUEUED |
| UTERM-055 M1 | Row review | QUEUED |
| Run | Final review and full suites | QUEUED |

The run started on branch `agent/petunia`, at the commit "8< --- snip ---". Specs and code live in the same repository, so each specs edit rides its milestone's commit.

The run is serial, in the main checkout. All three rows touch the exec wire, the driver channel, and the window's exec code. So they share files, and none can run beside another.

Later row reports:

- `20261203-uterm-066-m1-driver-packages.md`
- `20261203-uterm-055-m1-exec-capture-frames.md`

The planner ran `make ci-waiting-evidence`:

- UTERM-045 M4: FIRED, at about 47 clean runs of the 33 needed.
- UTERM-060 M5: FIRED, at one failed shard.
- UTERM-060 M7: WAITING.

None of these rows is in this run.

## Check scope for the run

The user asked this session for tests of the changes only, with the full suite once at the end. The plan extended that note to the package suite and fuzz, so it covers more than the full UI suite.

Each milestone, and each round of review fixes, runs these checks:

- `make fmt-check`, `make lint`, and `make check`.
- `make test-package-select` on the package classes the change reaches.
- `make test-app-select` on the UI classes the change reaches. The coordinator runs these.
- `proposals.py check`.

After the final review, the run takes the full `make test-package`, `make fuzz`, and `make test-app`.

## Best guesses from the plan

- The run is serial, because the rows' file sets overlap.
- The read grant's panel row reuses the run-only row that UTERM-028 built.
- The walk bound counts a driver channel in its own key space.
- A driver with no declared directory resolves relative paths against home, as its launch does.
- The pending reply authority carries a read-grant generation. So pending replies fail when the grant ends.

## M1 The driver read grant

### Commits

- "Let an exec driver ask for a read scope the user allows for the run"

### What landed

- The `request-read` frame, its reply that waits for the user, and the pushed `read` ended frame, at exec protocol version 0. The docs are in `docs/scripting.md`, "Driver read access".
- A run-only Pending Requests row. It offers Deny and Allow for This Run. It lists up to 8 directories, then a count of the rest, with their protected locations. Its text says the grant governs what uniterm opens and reports for the driver.
- The driver's path commands use the controller's resolve, walk, and scoped open. This covers the driver's own pane and its members.
  - Walks are bounded at 4 per driver run, in a key space of their own.
  - A path outside the scope gets the one `unreadable` error.
  - A path inside the scope keeps its cause.
  - A command before the grant answers "holds no read grant". After a Revoke it says the grant ended.
- Relative paths resolve against the driver's starting folder, through a new path transform in the dispatcher, before the arguments are checked.
- Revoke, run end, and pane close end the grant. Queued reads fail at delivery. The badge counts a driver that holds only the read grant, and its menu names the scope.
- ExecDriver now depends on SourceAccess, for `ReadScope`.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check` | pass |
| `make test-package-select` on 13 classes, after the review fixes | 187 tests, 0 failures |
| `make test-app-select` on `ExecPaneUITests/testADriverAsksToReadAFolderTheUserAllowsAndRevokes` | pass (12.9 s), before and after the review fixes |
| `proposals.py check` | clean |

The 13 classes are:

- ExecReadFramesTests
- ExecDriverReadTests
- ExecCommandFramesTests
- ExecDriverCommandsTests
- ExecDriverChannelTests
- ExecStrictDecodeTests
- ExecTransportQueueTests
- PermissionRequestsTests
- PendingRequestsTests
- ExecLayoutTests
- PathReadWindowTests
- ControlDispatcherPathTests
- ControllerReviewTextTests

Scope: the approved list. It narrowed once, at the user's word mid-run. The user asked for the minimum UI testing. So each milestone now runs only the UI test methods it adds or changes, and the other UI classes it reaches wait for the end-of-run full suite.

The first scoped UI run, of three classes, never started. Its Touch ID prompt was declined. Then the narrower run went ahead.

The reach check was not rerun, since the plan already marks the reach on the wire format and authority. The session override defers the full suites to the end of the run.

Test cost: the 13 package classes take about 19 s of test time. ExecDriverReadTests runs 15 tests in about 2 s.

### Best guesses

- The panel row and the badge menu list up to 8 directories, then a count of the rest. The user settled "bounded with a count of the rest" for the row. The number 8 matches the driver-commands detail.
- Member commands share the driver run's walk bound.
- The walk bound lives on the window controller, so a test can lower it.

### Review

The reviewer had five findings:

1. CONFIRMED, fixed. The As built and the test said a missing path inside the scope answers `unreadable`. That contradicts the user's settled "inside the scope, failures keep their causes". A trace showed the code already kept the cause. The test's fifth concurrent read had hit the 4-walk bound. The test now raises the bound and expects the cause. The As built is corrected, and the best-guess Decision Log entry is removed.
2. CONFIRMED, fixed. The host-launch bullet had no test. The As built said wrongly that no covered launch exists. `ExecDriverCommandsTests.testAHostLaunchGrantNeverGivesTheDriverTheReadScope` now covers it.
3. Dismissed. The finding asked to list all 32 directories in the approval row. The user's settled "The driver asks at run time" says the row is "bounded with a count of the rest".
4. PLAUSIBLE, traced, unchanged. A path command waits for its walk, so a later path-free command can overtake it. A controller's `sendCommand` has the same shape, so the driver matches its controller twin.
5. PLAUSIBLE, fixed. A request that failed the `drives()` guard left the read state pending. It now resets. There is no test, since the window is a race that no cheap test can cut.

ADR impact found no conflict. Its two uncovered points do not pass the ADR bar:

- The in-scope missing path. The settled decision covers it.
- The shared walk bound. A tuning choice.

### Freeze hunks not made by this run

`proposals.py freeze` reports hunks of origin `other` in UTERM-001, 002, 004, 005, 007, 009, 013, 047, and 069. They predate this run, and the run left them alone.

## M2 Driver read access in replies and events

### Commits

- "Build every reply and event to an exec driver with the read access it holds"

### What landed

- One builder, `driverReads(of:)`, gives every driver path the attachment's read access: own-pane and member commands, with or without paths, and the `find` reply.
- Applet events carry the access through a new `readAccess` on the event sink, which defaults to the empty access. The image viewer's `shown` now carries path, index, count, and partial when the driver's scope holds the source. That meets UTERM-006 M5's bullet for `shown`.
- The read grant has a generation. The dispatcher samples a grant token at delivery, and a pending reply built under the grant fails with `refused` when the grant ends. This fires at revalidation or at completion. The driver's channel stays connected.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check` | pass |
| `make test-package-select` on 10 classes, after the review fixes | 232 tests, 0 failures |
| `proposals.py check` | only the row-finish findings the coordinator owns |

The 10 classes are:

- ExecDriverReadTests
- ExecReadFramesTests
- ExecDriverChannelTests
- ExecDriverCommandsTests
- ControlDispatcherTests
- ControlDispatcherPathTests
- ImageViewerControlTests
- TextViewerRemoteTests
- MapRemoteTests
- PathReadWindowTests

No UI test was added or changed. Under the narrowed UI scope, no UI test ran.

Test cost: the 10 classes take about 28 s of test time.

### Best guesses

These are recorded in the proposal's As built:

- The `find` reply to a driver carries the attachment's access, under "every reply".
- The resolution is captured when the scope is resolved, and not refreshed. A changed link can only hide paths.
- `controllerSentRoot` stays nil for a driver.
- A pending reply built under the grant fails when the grant ends, whatever it carries. It fails with the existing `refused` code.
- The channel's new init parameter is `currentReads`.

### Review

There were no correctness findings.

- Fixed: a test type had moved a doc comment off `Call` in ImageViewerControlTests.
- Reverted: a Decision Log line in UTERM-006 that recorded no decision. The M5 link now lives in UTERM-065's As built.
- Dismissed: the reset at a new run's start does not revalidate. The reviewer marked it PLAUSIBLE and non-blocking. The old run already ended through `endDriverClipboard`, which does revalidate.

ADR impact found no conflict, and found the change consistent with ADR-11 and ADR-14 P7, P11, and P15. Its candidate, "every reply and event to a driver uses its current access", is UTERM-065's own settled decision. No ADR candidate is recorded.

## Row review (UTERM-065 M1-M2)

### Commits

- "Split the read scope's best guesses into one line each"
- "Mark UTERM-065 implemented and move its row to history"

### Findings

The holistic review found no correctness, security, plan, or doc-mismatch issue. It confirmed:

- The M1 grant lifecycle covers every path M2's token depends on: run start, run end, pane close, revoke, and the failed `drives()` guard.
- A driver's read access has one rule.
- `docs/scripting.md` matches the code.

It had two minor findings:

1. Fixed. The M2 As built's best-guesses bullet ran about 190 columns. It is now split into one line per guess.
2. Left for the user, no change. The range 88e94acd..HEAD also holds "Confirm the Controllers detail overflow on a layout probe, and estimate it as a small fix". That is a bug-triage commit another session made on this branch during the run. It is not part of this row.

The row's ADR impact found no conflict, deviation, or supersession, and no uncovered decision that clears the ADR bar.

The fix touched only proposal text, so the only check it took was `proposals.py check`.
