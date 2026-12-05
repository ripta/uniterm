# UTERM-066 M1 driver packages

<!-- session-report owner: work-queue coordinator, 2026-12-03 -->

This is the second row of the run whose state, check scope, and plan best guesses live in `20261203-uterm-065-m1-m2-driver-read-scope.md`. The row starts after UTERM-065 is implemented.

## Best guesses from the plan

- The launch approval and the review of declared powers come in one prompt. M1 has no remembered powers to list, since remembered approvals are M2.
- UTERM-048's inspector is not built. M1 exposes the verified identity on the pane's attachment. UTERM-066 M1's inspector check is amended to point at UTERM-048 M2. UTERM-048 M2 gains the check that a verified driver is labeled with its identity.
- If M1 cannot express a packaged script driver, the check that an unpackaged import runs with no warning moves to M3 by amendment, since interpreter entries arrive there.
- A driver package's native entry gets a native controller's admission checks: digests, signature, Mach-O load commands, and code signature. The app reads the package itself. The snapshot is removed at transport end.
- A package launch offers Allow Once and Deny. It has no Allow in This Pane, and no in-pane grant covers it.
- The driver kinds include pane capture, so UTERM-055 M1 can declare it.

## M1 Package declarations and a verified spawn

### Commits

- "Let an exec driver run from a verified package"

### What landed

**The descriptor**

- It names a role. A driver has its own permission kinds, including `driver-commands`.
- It lists the environment keys a declaration may supply. A `DYLD_` key is refused when the package is signed or read.
- It names folders to skip at any depth, and may declare its starting folder as its read scope.
- A packaged path may start with `_`.
- A driver package's entry must be native. Interpreter entries are M3.

**The declaration and the layout**

- An exec declaration may name a package.
- The layout envelope is version 4. A program's layout request can carry a package.

**The launch**

- The app reads the package, then snapshots and verifies it off the main thread, before the prompt. Verification covers digests, signature, Mach-O load commands, and the entry's code signature.
- One prompt shows the identity and the declared powers. It offers Allow Once and Deny only.
- No `host-launch` grant or in-pane grant covers a package.
- At `start`, the entry's code-directory hash is checked again, so a copy swapped while the prompt waited never runs.
- The copy lasts until the transport ends.

**The powers**

- A request for an undeclared power is refused with no prompt. The one gate is `askDriver`, plus the commands and read gates.

**The policy file**

- The policy file reader refuses a `driver-commands` entry and keeps it aside. Before, a crafted file could reach a force-unwrap.

**The app**

- `AppDelegate` sets the driver runs root, and builds controller settings before the listener starts.

### Checks

| Check | Result |
| --- | --- |
| `make build` | succeeded |
| `make fmt-check`, `make lint`, `make check` | pass |
| full `make test-package`, before the gap and review rounds | pass, about 13 min |
| `make test-package-select` on 13 classes after the gap round | 181 tests, 0 failures |
| `make test-package-select` on 8 classes after the review fixes | pass |
| `proposals.py check` | only the row-finish finding the coordinator owns |

The implementer ran the full package suite once, on its own initiative. That went beyond the scoped list.

- After the gap round, the 13 classes were ExecPackageDriverTests, ConsentWindowTests, BrowserDriverTests, ControllerPolicyTests, ControllerKeptEntriesTests, ControllerPolicyFuzzTests, ControllerDescriptorTests, ExecDriverReadTests, ExecDriverCommandsTests, ExecPaneTests, ExecLaunchIsolationTests, LayoutPackageParseTests, and PackageSourceTests.
- After the review fixes, the 8 classes were ExecLaunchIsolationTests, ExecPackageDriverTests, ConsentWindowTests, BrowserDriverTests, ExecPaneTests, ExecDriverReadTests, ExecDriverCommandsTests, and ExecLayoutTests.

No UI test was added or changed, so none ran under the narrowed UI scope. The end-of-run full suite covers the Pending Requests and exec-pane UI classes this change reaches.

### Best guesses

These are recorded as run best guesses in UTERM-066's Decision Log:

- One prompt with Allow Once and Deny. Allow Once covers only the launch. Each declared power still asks when used.
- The copy and the run binding last until the transport ends.
- The read scope is the `path-read` directories, plus the start folder when the package declares `"read-start-folder": true`. Requests are compared by real paths.
- `driver-commands` carries no scope.
- The no-inspection check moved to M3, since M1 builds native entries only.
- The inspector label moved to UTERM-048 M2, which gained a check.
- The UTERM-048 "What the panel shows" bullet is amended in place to follow the accepted UTERM-066.
- An undeclared-power refusal compares power kinds only.
- The package name is escaped in the pane label.

### Gaps closed before review

The first report named these gaps. The coordinator sent them back as plan gaps.

- An audit of every driver ask site, with two browser-gate tests and a clipboard test.
- The policy reader trap.
- A Pending override on UTERM-048, which the coordinator briefed by mistake. The review round replaced it with an in-place amendment, per the project's rule that a newer user decision updates older text.

The app's `driverRunsRoot` wiring has no test. `AppDelegate` has no unit-test host, and `make build` compiles it.

### Review

1. PLAUSIBLE, confirmed, fixed. Making `start` internal let a script path skip the launch prompt unseen. `ExecLaunchIsolationTests` would not have caught it.
   - `start` is private again.
   - The package prompt takes a `begin` closure.
   - The isolation test names the package symbols and asserts their caller sets.
   - A planted forbidden name failed the test, and was then removed.
2. PLAUSIBLE, fixed. Nothing rechecked the entry between Allow Once and the spawn. `start` now compares the entry's code-directory hash, which `testAnEntrySwappedWhileThePromptWaitsIsNotRun` covers. The test was not run against the code before the fix.
3. Fixed. Overlong and ragged lines in three amended UTERM-066 sections were reflowed.
4. Fixed. The UTERM-048 Pending override was replaced by an in-place amendment.
5. Fixed. The `ExecPackageRun` doc wording.

ADR impact found no conflict. The row's ADR check corrected one point: M1 does not exercise the ADR-14 P9 deviation under C2 that the proposal lists. It builds native entries only and remembers no approval, so P9 engages only in M2 and M3. It also found one ADR text oddity for the user: ADR-14's second amendment of 2026-11-26 says it removed "starts the interpreter with a command line those verified files fix", but C2's body still says it.

The implementer named two ADR candidates: the verified-driver trust model, and layout envelope 4. Neither passes the bar. The proposal and ADR-14 C2 already state the trust model, and the envelope bump is ADR-06's routine case. So no candidate is recorded.

## Row review (UTERM-066 M1)

### Commits

- "Move UTERM-066 M1's row to history"

The row review found nothing at any severity. It confirmed that the five milestone-review fixes hold. It traced every M1 check to code or a test. `proposals.py freeze --row-commit` reports no hunk for UTERM-048 or UTERM-066. The other hunks it reports are the ones that predate the run.

The reviewer raised one nit, not counted as a finding, and it was left as is. The `isDeclarationOnly` doc looks ahead to stored driver approvals. M2 must act on that note.

The row's ADR impact found no conflict or supersession. It found the work consistent with ADR-14 P1, P7, P8, P9, P11, P13, and P15, and with ADR-03, 06, 07, 08, and 13. It found no uncovered decision that clears the ADR bar.

The proposal stays accepted, since M2 and M3 are still queued.
