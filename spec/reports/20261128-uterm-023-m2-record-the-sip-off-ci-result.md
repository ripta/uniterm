# UTERM-023 M2: the shipped command's SIP-off CI result is recorded
<!-- session-report owner: 3cf61dac-6c69-4f7b-bb33-0d3b5be308f9 -->

Started 2026-11-28, as the only row of a `/work-queue next 1` run. Every commit is in this repo, on `agent/petunia`.
This report carries the run's state. UTERM-023 is "Controller Runs with SIP Off". SIP is macOS System Integrity
Protection. M1's report is [UTERM-023 M1](20261128-uterm-023-m1-the-command-starts-clean.md).

## Run state

The run's base is "8< --- snip ---", the snip after "Let programs name places by identities they were given". The run
makes no separate specs commits, since the specs live in this repo.

`make ci-waiting-evidence` ran once, while planning, with the sandbox off:

```
Clean runs of the launcher scroll test since the wheel change landed:
  WAITING: about 23 of 33, since it landed at 2026-11-28T00:01:18Z.
Failures of the remapped shortcut test on CI since 2026-11-26T04:23:45Z:
  WAITING: none.
App jobs whose test step reached its 38 minute limit since 2026-11-26T04:23:45Z:
  WAITING: none.
The shipped command's loader probe in package job logs since 2026-11-28T00:00:00Z:
  FIRED: ...
  run 46220684608 attempt 1, package: loader-probe: outcome=ran-clean library-loaded=yes
  (eight more runs, each with the same line)
```

| Row | Milestone | Run status |
|-----|-----------|------------|
| UTERM-023 M2 | M2 | DONE; UTERM-023 implemented |
| UTERM-060 M5 | M5 | HELD: WAITING, no CI failure of the remapped shortcut test |
| UTERM-060 M7 | M7 | HELD: WAITING, no app job reached its time limit; also behind M5 |
| UTERM-045 M4 | M4 | HELD: WAITING, about 23 of 33 clean runs |

## Evidence

Package job 141214553361 of CI run 46220684608, on a GitHub macOS runner with SIP off. Read with
`gh api repos/space-armada/uniterm/actions/jobs/141214553361/logs`.

- The probe printed `loader-probe: outcome=ran-clean library-loaded=yes`. Library validation did not kill the hardened
  command over the ad hoc signed test library. The library loaded into the first image, and the re-exec ran clean.
- These start-path tests passed: `ControllerRunTests.testAJanetPackageRunStartsCleanWhenALoaderVariableIsSet`,
  `ControllerRunTests.testALoaderVariableNeverReachesTheNativeEntry`,
  `DeclaredFileRunTests.testADeclaredFileStartsCleanWhenALoaderVariableIsSet`,
  `UndeclaredFileTests.testAnUndeclaredScriptStartsCleanAndStillReadsItsPipe`,
  `ScriptAskRunTests.testAnAskStartsCleanAndKeepsItsFormOnAPipeWhenALoaderVariableIsSet`,
  `ScriptReplTests.testTheReplStillBindsWhenALoaderVariableIsSet`, and
  `ReplProcessTreeTests.testTheRealHelperStillBindsWhenTheAppsEnvironmentHoldsALoaderVariable`.
- `CommandHelperSandboxTests.testTheShippedCommandCarriesTheHardenedRuntimeAndStartsCleanUnderInjection` skipped in the
  `swift test` pass, since `UNITERM_COMMAND_HELPER` was unset. It passed in the `test-helper-sandbox` pass. No test
  skipped on SIP state.

## M2

### Best guesses

- M2's second check said `make ci-waiting-evidence` reports that the package job ran the start-path tests. The script
  reports only the probe line. CLAUDE.md "Queue Rows That Wait on CI" removes a finished row's check from the script.
  So the run read the job's log, and the check text is amended to name the log. If wrong, the script would need a
  test-name check for a row that is already finished.
- The probe keeps accepting `killed-before-main`. Library validation may behave differently on another macOS release.
  Narrowing the test is outside M2's checks.
- M2's fourth check applies only if the command was killed before `main`. It was not. The texts that hedge on the
  outcome still state it.
- The bug file `spec/bugs/20261115-loader-variables-reach-hardened-command-with-sip-off.md` closes with the proposal.

### Commits

- "Wrap the test lines that swift-format rejects": a separate fix before the milestone. Four commits of app tests
  earlier on this branch left swift-format lint errors in six test files. `make fmt-check` and `make lint` failed on
  the base for that reason. The fix is the formatter's own layout, from `make fmt-select`.
- "Record that the command starts clean on a Mac with SIP off": the milestone, with the proposal, the bug file, the
  bugs index, the two doc comments, the retired waiting check, and this report.

### Checks

- `make fmt-check` and `make lint`: exit 0 after the format fix. Before it, both exited 2 on the six test files.
- `make check`: exit 0.
- `make test-ci`: exit 0, rerun by the coordinator after the format fix.
- `proposals.py check`: only the expected findings. UTERM-023 is ready for `implemented`, and its row is ready to
  move. UTERM-064 shows the same two findings. They belong to the earlier run, whose row review the user paused.
- `proposals.py freeze`: every hunk has origin `other`, in UTERM-001, UTERM-002, UTERM-004, UTERM-005, UTERM-007,
  UTERM-009, and UTERM-069. Earlier work made them. They are left for the user.
- Package tests did not rerun. The Swift edits are doc comments only.

### Review findings

- Reviewer: a doubled blank line before "## References" in the proposal. Fixed.
- Reviewer: a stub line in the settled decision's Rationale after the edit. Fixed by re-wrapping the paragraph.
- Reviewer: the eight other run IDs cannot be checked from the one saved job log. Dismissed. They come from the
  `make ci-waiting-evidence` output above, which read each job's log.
- adr-impact: consistent with ADR-14 carve-out C2. No conflict, deviation, or uncovered decision.

### Bugs found

- The swift-format errors in six test files. Fixed in "Wrap the test lines that swift-format rejects".

### Left open

- The three loader probes are read as the shipped-command test and the two `ControllerRunTests` start tests. That
  follows the bug file's list of three. If another set was meant, M2's As built names change.

## Row and final reviews

- Row review, with an ADR review in the same pass, over the run's whole range. One finding: M1's As built block still
  said the SIP-off result was unrecorded. Fixed in "Point UTERM-023 M1's record at M2's SIP-off result". The bug
  file's original "unchecked" line in its Observed section stays, since it is the original report and the Resolution
  answers it.
- adr-impact on the row range: consistent with ADR-14. No conflict, deviation, supersession, or uncovered decision.
- The row finished in "Mark UTERM-023 implemented and move its finished row to history".
- Final review over the run's whole range: no findings. `proposals.py check` and `freeze` report nothing on
  UTERM-023. The range adds or edits no ADR. adr-impact did not run again. Its row-range run covered every code
  change, and the two later commits change only proposal text and bookkeeping.

No ADR candidates. Every freeze hunk the run saw has origin `other`, in UTERM-001, UTERM-002, UTERM-004, UTERM-005,
UTERM-007, UTERM-009, and UTERM-069. Earlier work made them, and they are left for the user.
