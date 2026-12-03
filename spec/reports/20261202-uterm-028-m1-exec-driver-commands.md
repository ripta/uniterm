# UTERM-028 M1 exec driver commands

<!-- session: work-queue coordinator, 2026-12-02 -->

The user approved the work-queue plan on 2026-12-02. The run is `next 1`, which is this one row. UTERM-024 is implemented and UTERM-063 M2 is done. The row has no deployment gate and no pins.

## Run state

| Milestone | Status |
| --- | --- |
| M1 Driver commands | DONE |
| Row review | DONE |
| Final review | DONE |

The run started on branch `agent/petunia` at the commit "8< --- snip ---". Specs and code live in the same repository. The run is serial, in the main checkout.

The planner ran `make ci-waiting-evidence`. It reported FIRED for the launcher clean-run recount and the remapped shortcut failure, and WAITING for the app timeout check, which holds UTERM-060 M7. None of those rows is in this run.

## Approved plan

- Add the `declare-commands` frame and the app's `invocation` and `commands` frames at exec protocol version 0, validated with UTERM-024's command and key rules.
- Tag the outbound queue so revocation and run end drop only queued invocation frames.
- Grant the power per run through a Pending Requests row that offers Allow for This Run and Deny, and lists the keys.
- Name the driver with its PID in chrome, the palette, and the panel.
- Make a driver's commands live at its anchor in any access mode and in the remote-controlled members of its groups, with the driver taking keys at its own anchor.
- Revocation ends the grant, withdraws a pending declaration, and pushes the `commands` ended frame.
- Document the frames in `docs/scripting.md`.

Check scope: `make fmt-check`, `make lint`, `make check`, `make fuzz`, full `make test-package`, full `make test-app`, and `proposals.py check`. The project rule saves a full run for a milestone, and the change reaches a wire format and control authority.

## Best guesses from the plan

- An invocation's `pane` is the pane identity string from the hello's `pane-id`, as UTERM-024's built event carries. It is not a raw node ID. The proposal is amended to match. If wrong, the field changes in place at version 0.
- The exec wire's documentation is `docs/scripting.md` "Exec Drivers", since no other wire document exists.
- The panel row gets its own option for "no Allow Once", beside `onceOnly`, which means the opposite.
- A denial uses the panel's per-run denial, with Ask Again hidden for this kind.

## M1 Driver commands

### Commits

- Code and specs: "Let an exec driver declare palette commands and keys the user allows for the run".

### What was built

- The exec wire gains `declare-commands` from the driver, and `invocation` and `commands` from the app, in place at version 0. The hello is unchanged.
- The outbound queue tags each frame. Revocation and run end drop only queued invocations. A frame being written finishes whole.
- The Pending Requests row offers Allow for This Run and Deny. It lists eight commands with their keys and counts the rest. A denial holds for the run with no Ask Again.
- The driver's name carries its PID in chrome, the palette, the panel, and its own status rows. One function formats it.
- A driver's commands are live at its anchor in any access mode, and in the remote-controlled members of its groups. At a pane that is both an anchor and a member, both controllers' rows list, and keys go to the driver alone.
- Revocation clears the grant, withdraws a waiting declaration, drops queued invocations, and tells a driver that held the grant. The driver keeps its own applet commands and events.
- `docs/scripting.md` gains a "Driver commands" section.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check` | pass, both rounds |
| `make fuzz` | pass, 30 tests, 397 s |
| `make test-package`, first round | pass, 5085 tests, 769 s |
| `make test-app`, first round | 306 tests, 1 unowned failure, 2095 s |
| `make test-package`, after review fixes | pass, 5090 tests, 767 s |
| `make test-app-select` on `ExecPaneUITests`, `CommandPaletteUITests`, `PendingRequestsUITests` | 21 tests, 1 unowned failure, then a pass on the rerun |
| `proposals.py check` | only the finish steps the coordinator owns |

Scope: the approved list, with no widening. The reach check is settled, since the plan already took the full suites for the wire and authority reach. The review fixes ran the full package suite and the UI classes they reach. They touched no shared UI test helper, so the project's Test Scope rule needs no second full UI run. `Package.swift` and `ExecResultHoldTests.swift` changed outside the assumed paths. Neither adds a suite.

No uniterm or xctest crash report appeared. The decoder helper reports during the package runs match the tests that crash those helpers on purpose. That source was inferred from the pattern. The reports were not opened.

The project has no per-file test cost target. The new package tests take 0.04 s to 0.2 s each. The new UI test takes about 15 s to 30 s.

### Unowned failures

- `CommandPaletteUITests.testATabThatClosesWhileThePaletteShowsKeepsItsRowUntilTheQueryChanges` failed once in the first full UI run, at "the closed tab's row left the open palette". It passed alone twice, and in its whole class once. It passed again in the scoped run after the fixes. `spec/flaky-tests.md` records an earlier sighting under its old name. The reviewer traced the palette changes and found nothing that reaches a terminal tab's row. The test's tab exits after 8 s while the test may wait up to 10 s, which a slow full run can exhaust. Not reproduced. The original order was not repeated, and the base commit was not run. The diagnosis stays unresolved.
- `ExecPaneUITests.testADriverDeclaresCommandsTheUserAllowsRunsFromThePaletteAndRevokes` failed once in the first scoped run, at "the palette never showed". XCTest reported Google Chrome as the frontmost app, and closing the panel took 12 s against under 1 s elsewhere. It passed in the same order on the rerun. That points to a focus loss to another app, but the failure was not reproduced, so the diagnosis stays unresolved.

### Best guesses

- The invocation's `pane` is the hello's `pane-id` identity string. The proposal was amended to match.
- The exec wire's documentation lives in `docs/scripting.md` "Exec Drivers".
- A new run-only option on the panel row, rather than a reuse of `onceOnly`.
- At run end the per-run commands state resets, so a new run asks again.
- At a pane two controllers share, the anchor's driver takes the keys, and the group owner's come back when the grant ends.
- Key refusals on the exec wire spell keys with no colon, since the wire's spelling has none. The Janet text is unchanged.
- `ExecDriver` depends on `ControllerPackage` for the command and key rules. A smaller value-type module would be cleaner later. No finding asked for it.
- The channel takes its status producer as a closure that receives the PID. The name is then fixed once the PID exists. The alternative was a settable property, which leaves a window where it is nil.

### Review

The reviewer found no correctness or security defect. Its findings and their dispositions:

- The transport queue test released its child after a fixed one-second sleep, so a slow run could drain the queue first. Fixed: the child waits on a named pipe.
- The As built block listed test names and repeated a Decision Log best guess. Fixed. The check-to-test map is below.
- `docs/scripting.md` said the grant is checked before each invocation is written. Confirmed, and fixed: it is checked when the invocation is queued, and revocation drops the queued ones.
- A proposal ID in a test comment, six dense comment blocks, and two caller notes. Fixed.
- The driver's own status rows named it without its PID, since the source name was fixed before the process started. Traced, confirmed, and fixed. A regression test failed before the fix with `perl (driver 1)`.
- Three weak tests. One gained a doc comment saying what it owns. The docs test now reads only the new section. The half of a queue test that could not fail was replaced.
- Four checks were only partly proven. Each gained a test: run end with invocations queued, a revoked driver's own-pane command, the key indicator at a shared pane, and a connected anchor. Each new test was mutation-checked.

Left for the user:

- UTERM-004's Decision Log entry of 2026-11-16 still says the app's exec hello offers the versions it speaks. M1 shipped with the hello unchanged and no offer. UTERM-004 is frozen, and this run did not make that entry, so a correction of fact there is the user's call.
- `proposals.py freeze` reports hunks with origin `other` in UTERM-001, 002, 004, 005, 007, 009, 013, 047, and 069. This run touched none of those files.

The ADR review found no conflict with an accepted ADR. It raised two advisory points:

- ADR-17 is proposed. The driver's panel row reads "Declare commands and keys", while a Janet controller's consent line reads differently. The two may be different items, a run-scoped request and a remembered consent line. Recorded, not changed.
- ADR-14 P12 says remembered permission does not override a disconnected pane. A driver's grant is per run and never remembered, so a disconnected anchor keeping its rows is consistent. The user kept that rule at UTERM-028's review gate on 2026-11-16.

No uncovered decision passes the ADR bar. The implementer named two near candidates: the per-run driver grant, and the driver taking keys alone at a shared pane. The ADR review checked both and found neither passes. So no candidate is recorded.

### Check-to-test map

- Rows after the answer, and an invocation that carries the command, the pane, and the input: `ExecDriverCommandsTests` and the new `ExecPaneUITests` driver-commands test.
- A driver that declares nothing gets no command frame: `ExecLayoutTests`.
- The version stays 0 and the hello is unchanged: `ExecCommandFramesTests`, and `make check`'s external-versions script.
- The docs name the frames, fields, and codes: `ExecCommandFramesTests`, which reads the "Driver commands" section alone.
- One declaration per run, and no power from the launch approval or a host-launch grant: `ExecDriverCommandsTests`.
- A denial holds with no Ask Again, and the row offers no Allow Once: `ExecDriverCommandsTests`, `PendingRequestsTests`, `PermissionRequestsTests`, `ControllerReviewTextTests`.
- The driver's name with its PID in the palette, chrome, panel, and status rows: `ExecDriverCommandsTests`, `ExecLayoutTests`.
- Keys live in an opted-in member and past a disconnected anchor, and a connected anchor alike: `ExecDriverCommandsTests`.
- Two controllers at one pane, the key indicator there, and Revoke All there: `ExecDriverCommandsTests`.
- A declaration resent after a bad list: `ExecDriverCommandsTests`, `ExecDriverChannelTests`.
- The success reply before any invocation, and the `commands` frame: `ExecDriverChannelTests`.
- Queued invocations dropped, the frame in flight kept whole, and run end writing nothing queued: `ExecTransportQueueTests`, `ExecDriverChannelTests`.
- The reply codes, a withdrawn declaration, and no frame for a driver that never held the grant: `ExecDriverChannelTests`, `ExecDriverCommandsTests`, `PermissionRequestsTests`.
- A groupless anchor's rows and Revoke All, and its own pane working after a revoke: `ExecDriverCommandsTests`.

No UI test presses a driver's key. No exec-capable applet has an opted-in body today, so the key path is proven in package tests only. The UI test reaches the commands through the palette.

### Bugs found

- The driver's status rows had no PID. Fixed in the milestone commit, since the fix belongs to its naming check.

## Row review

Commit: "Correct where a driver's commands list, and trap the Allow Once answer a run-only row never gets".

The row reviewer traced the seams between the wire, the transport, the channel, the panel, the palette, the key route, and revocation. It found them consistent. It raised two findings, both confirmed and both fixed:

- A Decision Log line said an Allow Once answer withdraws the declaration. The store ignores Allow Once on a run-only row, so the declaration keeps waiting. The line now says that.
- `docs/scripting.md` said a driver's commands list in any pane of its groups. They list only in remote-controlled ones. Disconnecting ends them in a member, and leaves them only at the driver's own pane. The docs now say so.

The row ADR check confirmed the milestone verdicts on the final range. No accepted ADR conflicts. The ADR-17 advisory stands, and it is sharper now. The driver's commands row is the only driver row with its own title. The other driver rows take their title from the same power text the Janet consent uses. Recorded, not changed. The check also noted that UTERM-028's References cited ADR-09 and not ADR-14, which supersedes it. ADR-14 is now listed beside it.

Best guess: the unreachable Allow Once case in the answer handler is a `preconditionFailure`. Folding it into the withdrawn case would turn a regression of the store's guard into a silent loss of the user's answer. The codebase traps other invariants the same way. A precondition cannot be asserted in a test, so this change has no regression test. The store's guard has one. If the trap is wrong, the case folds into `.withdrawn`.

Not changed: UTERM-028's risk line says a disconnected driver's rows stay live "at its anchor and members". That holds only while the members are remote-controlled. The decision text states it correctly, so the risk line is loose, not false.

Checks: `make fmt-check`, `make lint`, and `make check` passed. The full `make test-package` passed in 777 s. `proposals.py check` raised only the two finish steps. The change reaches the permission-answer path, so the full package suite ran. No UI file changed.

The row finished in "Mark UTERM-028 implemented and move its row to history". The proposal, the index, the queue, and the history moved together, and `proposals.py check` came back empty.

## Final review

Commit: "Fail closed on an Allow Once answer to a run-only row, and refresh the queue notes that named UTERM-028 M1".

No ADR is added or edited in the run. The final ADR check found no conflict with an accepted ADR. It found the trap consistent with ADR-07, since only uniterm's own state could reach it. The ADR-17 advisory is unchanged.

The final reviewer confirmed by tracing that no path delivers Allow Once to the declaration row. Its two findings:

- The trap would end the whole app, with every shell, if the store's guard ever regressed. The handler from the first commit already failed closed at no cost. The row review's reason for the trap was also wrong. It said folding the case would drop the user's answer silently. But the old handler replied to the driver, and the row left the panel. That best guess was decided again by robustness. The case is now an `assertionFailure` followed by the fail-closed reply. It is loud in debug and test builds, and in release it degrades without a crash. A new window-level test drives Allow Once at the real declaration row. It checks that the row keeps waiting, nothing is denied, and Allow for This Run still releases it. The test passed before the change too, since it pins the store's guard. The release fallback has no test, because the assertion traps first in test builds.
- Two queue notes pointed at the UTERM-028 M1 row, which had moved to history. Both were reworded. The Depends on cells that name it stay, since a finished dependency reads as met.

Checks: `make fmt-check`, `make lint`, and `make check` passed. The full `make test-package` passed in 781 s. `proposals.py check` came back empty. `proposals.py freeze` shows no hunk for UTERM-028, and none with origin `row`. A comment was trimmed after the full run. The `ExecDriverCommandsTests` class and the static checks ran again on the final source.
