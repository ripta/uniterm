# UTERM-066 M2-M3 remembered driver approvals and script drivers

<!-- session-report owner: work-queue coordinator, 2026-12-05 -->

The user approved the work-queue plan on 2026-12-05. The run is `next 3`, which takes three rows: UTERM-066 M2-M3, UTERM-075 M1-M2, and UTERM-076 M1-M2. Every dependency is met, or met inside the run. UTERM-076 waits on UTERM-075 M1. No row waits on a deploy, and the run has no pins.

## Run state

| Row | Milestone | Status |
| --- | --- | --- |
| UTERM-066 M2-M3 | M2 Remembered approvals for a verified driver | DONE |
| UTERM-066 M2-M3 | M3 Verified script drivers | DONE |
| UTERM-066 M2-M3 | Row review | DONE |
| UTERM-075 M1-M2 | M1 The budget, with input | DONE |
| UTERM-075 M1-M2 | M2 Opening, selecting, and forms | DONE |
| UTERM-075 M1-M2 | Row review | IN PROGRESS |
| UTERM-076 M1-M2 | M1 The icon | QUEUED |
| UTERM-076 M1-M2 | M2 The menu | QUEUED |
| UTERM-076 M1-M2 | Row review | QUEUED |
| Run | Final review and full suites | QUEUED |

The run started on branch `agent/petunia`, at the commit "8< --- snip ---". Specs and code live in the same repository, so each specs edit rides its milestone's commit.

### Rebase onto upstream main

The branch was rebased twice, both times at the user's request. The second rebase ran after UTERM-075 M2's commit, and is described at the end of this section.


The user asked mid-run to rebase the branch whenever safe. The rebase ran after the commit "Remember a verified driver's approvals by version or identity", with a clean tree and no agent running. The run's base commits moved to the rebased "8< --- snip ---" before that commit.

- 93 of the branch's commits had not landed upstream, and were replayed.
- Git's recorded resolutions settled three conflicts. Each was checked by hand: two in `PaneAreaView.swift` keep upstream's code beside the branch change, and one in `spec/bugs/index.md` keeps upstream's "fixed" row.
- The history-cursor bug was fixed upstream by a different change. The branch's own fix, "Keep the message history's row cursor across a rebuild", was dropped, along with its triage and design-call text for that bug. The other five bugs in "Record the design calls for six bugs, and mark the controller bound bug proposed" kept their edits.
- "Confirm the message history cursor bug and name its open decision" and the branch's "Log the presenter's slide pane missing the keyboard on CI" were dropped as already upstream.
- "Log the inspector handoff cleanup failure on CI" kept only its TextAside sighting. Its inspector entry duplicated upstream's.
- The rebase brings in upstream's "Record the adapter digest and WebKit record for the cleanup tracing", which fixes the stale-digest package failure.

The second rebase found that upstream had merged most of the branch. Only 20 commits replayed.

- The user said to expect conflicts in `spec/flaky-tests.md`, `PaneAreaView.swift`, and the history cursor files. They said to take upstream's merged versions while keeping every change of this branch.
- Two commits conflicted, and upstream held both under the same subjects: "Log the CI flakes from the UTERM-030 batch and the palette test fix" and "Record the design calls for six bugs, and mark the controller bound bug proposed". Upstream's side was taken, after a check that each entry they added was already upstream. Both were then skipped.
- "Log a refused native run's snapshot folder that outlives the refusal" and "Log the slide refit failures and more refused-run folder sightings" replayed cleanly, but added second copies of entries upstream held. Both were dropped.
- Redundant snips were dropped. Seven run commits remain on one snip. `spec/flaky-tests.md` differs from upstream only by this run's two new entries.
- The full `make test-package` passed on the rebased tree.

The run is serial, in the main checkout. The rows share `MainWindowController+Exec.swift`, `ScriptProtocol.swift`, `uniterm_janet.c`, `ControllerDescriptor.swift`, and `docs/scripting.md`.

Later row reports:

- `20261205-uterm-075-m1-m2-budget-for-keyboard-and-screen.md`
- `20261205-uterm-076-m1-m2-menu-bar-icon-and-menu.md`

The planner ran `make ci-waiting-evidence`. UTERM-060 M5 and UTERM-060 M7 are WAITING. Neither is in this run. `next` skipped UTERM-029 M1-M3, because UTERM-026 has unfinished milestones with no queue row.

## Check scope for the run

There is no suite map. The project's `CLAUDE.md` "Test Scope" is the stated rule. Each milestone runs:

- `make fmt-check` and `make lint`
- the full `make test-package`, since every milestone reaches the trust store, a wire format, or the policy file
- `make test-app-select` on the UI classes it adds, changes, or reaches

The full `make test-app` runs at the UTERM-075 row review, since the focus gate is app-wide code. It runs again after the final review, with `make fuzz`.

## Plan best guesses

These are from the approved plan. Each names the document it rests on.

1. UTERM-075 keys a controller outside a terminal by its controller ID, or its file hash when it is unsigned, not by its connection as the status code does today. It rests on "A budget per source".
2. UTERM-075's limit line bypasses the app-wide refusal fold, so a second source's first refusal is never hidden. It rests on M1's fold bullet.
3. UTERM-075 keys a driver's own-pane commands by the run's owner ID, not by the pane. It rests on "One focus gate".
4. UTERM-039 M1 is not started, so its 17-tab test does not exist. UTERM-075 M2 amends UTERM-039's M1 check in place. The current 17-open browser test advances the budget clock.
5. UTERM-075 M2's amendment of UTERM-062's rate bound rests on the user's own answer of 2026-11-29.
6. A browser `open` spends one Opening turn and no Keyboard turn, though it moves the keyboard twice.
7. UTERM-076 dims from the stop state UTERM-043 M1 observes, since UTERM-043 M2's palette rule is not built.
8. UTERM-076 M1's checks that need the user's hardware or settings split by amendment into a new milestone: the notched display, the "Allow in the Menu Bar" setting, and the System Settings list name.
9. UTERM-076's tint route follows a screen capture of the real menu bar.
10. UTERM-066 M2 adds a seam from WindowKit to the trust store, makes `driver-commands` storable for driver entries, and groups Controllers & Permissions entries by ID and key.
11. UTERM-066 M3 proves its interpreter variants with fixtures. A real Homebrew Python runs too when one is present.

## M2: Remembered approvals for a verified driver

Commit: "Remember a verified driver's approvals by version or identity".

### What was built

- Driver entries are their own artifact kind in `policy.json`, with version and identity selectors that match only driver runs. A driver entry may store `driver-commands` and a read scope with no 32-folder cap.
- A `DriverTrust` object beside the script host holds a live copy of the driver entries. The launch review offers Trust This Version and Trust This Identity, and names powers already held. The launch itself stays Allow Once or Deny.
- Clipboard, browser, commands, capture, and read check the live policy and the run's binding at the effect. A revoke takes effect at once and fails queued capture reads.
- Controllers & Permissions sorts a controller entry and a driver entry of one ID and key together. Each name carries its role, and the detail names the sibling.
- A package's listed read folders now resolve to real paths before the prompt, so a remembered scope stores what requests are compared against.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint` | clean |
| `proposals.py check`, `freeze` | no findings |
| full `make test-package`, round 1 | 5263 tests, 1 failure, not this change (see below) |
| full `make test-package`, round 2 | 5271 tests, 2 failures, neither from this change |
| `make test-app-select` PendingRequestsUITests, ControllerConsentUITests, ExecPaneUITests, round 1 | 19 tests, 3 failures, each passed alone |
| same, round 2, original order | 19 of 19 pass |

Scope: the approved list, with nothing widened. The project names no reach globs. Its "Test Scope" rule already sets the scope, so the reach check could not change it and was not run.

### Unowned failures

- `PrivateCapabilityTests.testTheCommittedDigestMatchesTheModulesSources` fails at the run's base. The branch commit "Name why an inspector cleanup failed" changed BrowserInspector without moving the digest. Upstream main carries the fix, "Record the adapter digest and WebKit record for the cleanup tracing". The rebase the user asked for brings it in.
- `InspectorContractTests.testAConnectThatFailsBeforeAnySessionClosesTheFrontendAndNamesTheFailure` failed once with `InvalidTransition` in round 2's full suite. It passed in round 1 and alone. `spec/flaky-tests.md` already logs this family. The cause is not established.
- Round 1's UI run failed `ControllerConsentUITests.testAPathReadingFilesReviewShowsItsDirectoriesForReading`, `ControllerConsentUITests.testControllersAndPermissionsShowsAndRevokesTheApproval`, and `PendingRequestsUITests.testADenialReachesTheProgramAndClearsTheIndicator`. All three passed alone and in the original order in round 2. The reviewer found no path from this diff to them. The last two already have entries in `spec/flaky-tests.md`. The cause stays unexplained.

### Best guesses (in the proposal's Decision Log)

1. The window reaches the store through a concrete `DriverTrust`, not a protocol. If wrong, a protocol seam replaces it without changing behavior.
2. Held powers and "difference only" are computed from the union of every matching entry. Trust This Version does not replace older version entries.
3. A trust choice saves every declared power, with the read scope widened by the resolved start folder.
4. Grouping is by sort order, role names, and a sibling note. Revoke removes only the selected entry.
5. Revoking a remembered capture also frees the run's capture handles, as the badge's revoke does.

### Review findings

- Effect sites proven only for clipboard: fixed, with tests for commands, read, capture, browser, and revoke at each.
- Stale use only partly tested: fixed, with a real clipboard write after revoke, a released snapshot, and a closed channel.
- Grouping not asserted: fixed. Rows are asserted adjacent, and names carry roles.
- As built pointer and grouping wording: fixed.
- Any trust change ended an Allow Once capture: CONFIRMED by a test that failed first, and fixed.
- Browser checks use the current run: not confirmed. An earlier run's request is refused first by its owner check. No change.
- Snapshot leak when a launch ends during the lookup: CONFIRMED by a test that failed first, and fixed.
- adr-impact, ADR-14 P11 across processes: traced. Drivers match controllers: another process's write is read at the next launch or consent, and an in-process revoke ends use at once. No change.

### ADR candidates

adr-impact named the cross-process revoke semantics as a possible ADR candidate. It is not recorded. The trace shows drivers follow the same rule as controllers, so this milestone made no new decision. Driver entries as a new artifact kind fall under ADR-18's consequences and need none.

### Test cost

The Makefile has no `test-cost` target. The full package suite ran about 13 minutes, as in earlier runs.

## M3: Verified script drivers

Commit: "Run a verified script driver under the interpreter the user binds".

The implementer started from a lookahead plan written while M2 was in review. It checked the plan against M2's commit before writing.

### What was built

- A driver package's entry may be an interpreter entry: a bare `command`, an optional `suggested-path`, and `flags`. The descriptor fixes the whole command line: the user's interpreter, the flags, the verified copy of the script, then the declaration's arguments.
- The first launch asks for the interpreter's absolute path, pre-filled with the suggestion. The pick is kept in `interpreters.json` beside `policy.json`, keyed by package ID, command, and signing key. That store keeps what it cannot read, and is never written over when unreadable. A pick made then applies to that run only, and the prompt says so.
- Controllers & Permissions shows each binding's command and key, and changes one binding alone.
- A layout request or a saved declaration that names an interpreter path is refused. The launch decision drops a path for a package that is already bound.
- Before the spawn, the copy is checked against its digests again, and the bound path must be an executable regular file.
- Skip names compare as APFS compares names, in the signer, the reader, and the copy.
- The review names what stays unverified: the interpreter and its install, its startup files, imports from outside the package, and settings such as `HOME`.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint` | clean, after the last edit |
| full `make test-package`, round 1 | 5307 tests, 0 failures, before the last pending-requests edit |
| full `make test-package`, round 2, first run | 5308 tests, 1 failure: a Controllers window race the change widened. Fixed |
| full `make test-package`, round 2, second run | 5308 tests, 1 failure: the inspector flake, not this change |
| `make test-package-select` InspectorContractTests and ControllersWindowTests | 31 tests pass |
| `make test-app-select` ExecPaneUITests, PendingRequestsUITests, ControllerConsentUITests, in order | 20 tests, 0 failures |
| `proposals.py check` | only the row-finish findings, done after the row review |

No full `make test-package` finished with exit 0 on the final tree. The second run stopped after the inspector flake, so the two LogStoreTests after it did not run. Scope: the approved list, with nothing widened.

ExecScriptDriverTests covers:

- the system perl, a re-executing C launcher, a locally built copy of it, and a pyenv-style shim, each keeping a remembered approval across the re-launch
- a venv Python and the machine's Homebrew Python, with a vendored `__init__.py` and `_internal.py`, a skipped `__pycache__`, and an unpackaged import that runs with no warning

### Best guesses (in the proposal's Decision Log)

1. The interpreter entry is spelled `command`, `suggested-path`, and `flags`. A command is one bare name of at most 64 characters, with at most 32 flags.
2. A binding save that fails after the prompt said it would be kept starts nothing, and says why.
3. A layout request that names `interpreter` or `interpreter-path` is refused by name. A saved declaration that names one reads as damaged.
4. Skip names fold at parse, which refuses a superset of what any volume equates. The walk compares per volume.
5. An older build refuses an interpreter package by naming the unknown field `command`, as it refused M1's driver package by naming `role`. That meets "refuses ... by name" through strict parsing. A test runs the old member set and checks the message.
6. The bound path must be an executable regular file before the spawn.

### Review findings

- The old-build check argued from the new parser's order: CONFIRMED, fixed. The coordinator ruled the field-named refusal meets the check, as in M1 (best guess 5). The Decision Log, the As built, and a new test now state the real old-build message.
- Comment lines past 100 columns: fixed.
- adr-impact: no conflict. ADR-14 C2's conditions are each met. The docs overstated the hook-key refusal, which applies only to unlisted keys. Fixed. adr-impact also noted that C2 does not mention a descriptor's suggested path. The proposal's user decision of 2026-11-26 allows the suggestion, and the user still picks the path. No change.
- The Controllers window race: the change made the refresh read bindings after the policy file, which widened the race that `testARefreshThatOvertakesTheReadWithTheReapprovalNoticeStillShowsIt` guards. The refresh now reads bindings first. The test passed in the next full run. Timing races are not proven gone by a pass.

### Unowned failures

- `InspectorContractTests.testAConnectThatFailsBeforeAnySessionClosesTheFrontendAndNamesTheFailure` failed with `InvalidTransition` in round 2's second full run. This is its second local sighting today. See "Flake follow-up" below.

### ADR candidates

None. The binding store's keep-unreadable rule is ADR-18. A separate store for bindings is a local, reversible choice.

## Flake follow-up

`InspectorContractTests.testAConnectThatFailsBeforeAnySessionClosesTheFrontendAndNamesTheFailure` failed twice in this run's full package suites. The project's rule fixes a flake in the same session, so the coordinator ran it as its own work before the row review.

- Commit: "Close an inspector WebKit shows again after the host closed it".
- `InvalidTransition` is not in the repo or the build. It sits in the macOS dyld shared cache. The error the host threw was `userInspectorOpen`.
- Cause: a product race. After a failed connect, the host closes the inspector while its frontend still loads. WebKit then shows the reused frontend again, about 0.25 s later. The next connect refused that window as the user's.
- Fix: a visible inspector within two close settles of the host's own close is closed once more, and the connect re-checks. Anything visible after that is still the user's. The connect claims its state before the wait, so a second connect cannot attach to the same inspector. A test drives two connects into that window, and it failed with the claim removed.
- A cause fix was tried: stopping the frontend's load at the close. It still failed 2 of 5 runs, so it was reverted. The private inspector API has no call that stops WebKit's reload.
- Best guess: the two-settle window rests on one observation. A user who opens their own inspector within 0.5 s of the host's close has it closed once. `spec/flaky-tests.md` records both.
- Evidence: the test failed 3 of 7 runs on the `BrowserInspectorTests` filter before the fix, and passed 5 of 5 after. A pass proves little for a race, so the entry reads "fixed, awaiting clean CI runs".
- A reviewer checked the fix. It found the re-entrancy hole, a stale refusal snapshot, duplicated duration code, and comment craft. All were fixed.

## Row review

A fresh reviewer and an `adr-impact` agent reviewed the range from the rebased base to M3's commit. A fresh implementer fixed the findings.

Commit: "Close the gaps the driver trust review found".

### Findings and dispositions

1. A stale lookup could undo a revoke. `DriverTrust.lookUp` adopted its read after an await, with no check for a write since. CONFIRMED by a test that failed first, and fixed. The implementer then named a residual: two writes in this process could adopt out of order. CONFIRMED by a test that failed first, and fixed. The trust store now stamps each write with a sequence under its lock, and the window copy adopts only newer state.
2. A removal seen at a lookup did not end live runs' remembered commands and read grants. Fixed: such a lookup now notifies, as an in-process revoke does. The As built says what a revoke in another process reaches: the next lookup or launch in this process.
3. The bounded file read and lock were copied between the two stores. Fixed with one shared helper. The detached write wrapper is shared too.
4. The Controllers & Permissions heading left out driver approvals. Fixed.
5. The launch review said every use asks, and listed held powers twice. Fixed: the header allows the remembered exception, and each held power shows once.
6. Test gaps: Trust This Identity with an unbound interpreter, and an approval and a binding listed together and revoked apart. Both added.
7. adr-impact: ADR-14 P15. Remembered driver approvals are standing grants, and the proposal listed no P15 position. The trace found UTERM-019 and UTERM-039 record "P15, no carve-out" for the same gap, and UTERM-075 closes it in this run. UTERM-066's ADR Deviations now carries the same entry, as a run best guess.
8. adr-impact: what a revoke reaches across uniterm processes. Controllers behave the same way today, so this row decided nothing new. It is not recorded as an ADR candidate. It is named here for the user.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint` | clean |
| `make test-package-select` on the touched classes | pass |
| full `make test-package`, round 1 | 5317 tests, 3 failures, all `BrowserNetworkTests.testFourTabsStayInsideTheRunBudget` (see below) |
| full `make test-package`, round 2 | exit 0 |
| `make test-app-select` ExecPaneUITests, PendingRequestsUITests, ControllerConsentUITests | pass, run later on the rebased tree with UTERM-075 M1's classes: 28 tests, 0 failures |

The implementer's UI run timed out enabling automation mode, so the coordinator ran it. Both coordinator runs timed out the same way, after a 60-second wait. That step needs the user's approval at the screen. Another session's UI run, in the worktree `petunia-next-uterm-065-066`, also held the screen lock for the second attempt. The fixes committed on the package checks. Once the user approved automation mode, the coordinator ran the owed classes, after UTERM-075 M2 and the second rebase. All 28 tests of the six classes passed. The row then finished in "Mark UTERM-066 implemented and move its row to history".

### Unowned failures

- `BrowserNetworkTests.testFourTabsStayInsideTheRunBudget` failed once in round 1's full suite, in 38.7 s. It timed out waiting for handles h1 and h3 to finish, and a `.busy` was missing. It passed alone and in round 2's full suite. It has no entry in `spec/flaky-tests.md`. See "Flake follow-up 2".

## Flake follow-up 2

The coordinator took `BrowserNetworkTests.testFourTabsStayInsideTheRunBudget` after UTERM-075 M1 committed, serially, since the test is timing-sensitive.

- Commit: "Name where a stalled body transfer stopped in the four-tabs budget test".
- The test's "run budget" is the result store's byte budget, not the new keyboard budget.
- It did not reproduce: 8 class runs and the full `BrowserAppletTests` filter all passed. The cause is unknown, so tracing went in. Each tab records when its running body transfer began, and its last 16 transfer outcomes. A handle that does not finish prints both, so the next sighting names where the transfer stalled.
- `spec/flaky-tests.md` has the entry, status unresolved.
- Stage tracing inside the inspector was tried and reverted, since any edit there moves the adapter digest. With that edit in place, `make test-webkit-smoke` recorded `browser/debugger` as failing. The coordinator reran the smoke test on the clean tree: every result matched the committed record, and `browser/debugger` passed. Only measured numbers moved, so the record was left unchanged.
- During that reverted edit, `NetworkControlTests.testARegexRuleAndARemovedRule` failed once and then passed in the final full run. The edit sat in the body path, so it may have caused that failure. It is not logged as a flake.

## Run end

The user extended the run with UTERM-043 M2 and UTERM-061 M1-M2, and asked for a snip after UTERM-076's row-review fixes. It sits after "Close the gaps the menu bar row review found".

The final review over the whole run found one stale queue row, now fixed. It found no cross-row defect, and every ADR it touched was consistent.

Final checks:
- `make fuzz` passed.
- The full `make test-package` passed.
- The full `make test-app` ran 331 tests and failed 2, both in `CommandPaletteUITests`, both from UTERM-061. They were fixed in "Keep a closing tab's palette row and bring the app forward before typing". The Browser and palette classes then passed, run in the full suite's order.
- No crash report landed during the full run.

Left for the user:
- UTERM-076 M3, real-screen checks.
- UTERM-061 M2, the user's palette check.
- Pending overrides on UTERM-039, UTERM-076, and UTERM-061.
- The run's best guesses that the final report asks about.
