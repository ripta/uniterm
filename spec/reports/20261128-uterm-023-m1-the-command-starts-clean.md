# UTERM-023 M1: the command starts clean

Started 2026-11-28, as the first row of a `/work-queue next 8` run. Every commit is in this repo, on `agent/petunia`.
This report carries the run's state. Later row reports link here.

## Run state

The run's base is "8< --- snip ---", the snip after "Schedule UTERM-023, UTERM-047, UTERM-070, and UTERM-010".
`upstream/main` was already an ancestor, so no rebase ran.

`make ci-waiting-evidence` reported every waiting row WAITING. The launcher scroll test was at about 9 of 33 clean
runs. The remapped shortcut test had no CI failure. No app job reached its 38-minute limit. So UTERM-060 M5, UTERM-060
M7, and UTERM-045 M4 are held for this run.

| Row | Milestone | Run status |
|-----|-----------|------------|
| UTERM-023 M1 | M1 | DONE |
| UTERM-042 M1-M3 | M1, M2, M3 | DONE; UTERM-042 implemented |
| UTERM-054 M6 | M6 | DONE |
| UTERM-054 M1-M4 | M1, M2, M3, M4 | DONE |
| UTERM-018 M1-M2 | M1, M2 | DONE |
| UTERM-069 M1-M2 | M1, M2 | DONE; UTERM-069 implemented |
| UTERM-064 M1 | M1 | DONE; row review not run, paused by the user |
| UTERM-047 M1-M2 | M1, M2 | QUEUED; paused by the user |

Row reports: [UTERM-042 M1-M3](20261128-uterm-042-m1-m3-actions-for-tabs-and-markers.md),
[UTERM-054 M6](20261128-uterm-054-m6-amend-uterm-019.md),
[UTERM-054 M1-M4](20261128-uterm-054-m1-m4-screenshot-a-pane-or-tab.md),
[UTERM-018 M1-M2](20261128-uterm-018-m1-m2-open-in-nearest-capable-pane.md),
[UTERM-069 M1-M2](20261128-uterm-069-m1-m2-external-programs-run-as-controllers.md),
[UTERM-064 M1](20261128-uterm-064-m1-programs-name-their-targets.md).

Base of each row: UTERM-023 M1 starts at the run's base. UTERM-042 M1-M3 starts at "Move UTERM-023 M1's finished row
to history". UTERM-054 M6 starts at "Mark UTERM-042 implemented and move its row to history". UTERM-054 M1-M4 starts at "Move UTERM-054
M6's finished row to history". UTERM-018 M1-M2 starts at "Move UTERM-054 M1-M4's finished row to history". UTERM-069 M1-M2 starts at "Move UTERM-018
M1-M2's finished row to history". UTERM-064 M1 starts at "Mark UTERM-069 implemented and move its finished row to
history".

## Run incidents

- The UTERM-054 M1 commit stalled for about seven hours. One command chained a long `git add` with `git commit`, and it
  went to a permission prompt that waited for the user, who was away. Staging in small batches with a separate commit
  went through at once. Every later commit was made that way.
- Two other sessions share this checkout and commit to `agent/petunia` during the run. Their commits fall between this
  run's, so a row's range is not contiguous. Row reviews cover this run's commits by name. Their uncommitted files are
  left out of every commit here. Two UI runs overlapped one of theirs by a few seconds, and those results were not used.

## Best guesses from the plan

- UTERM-023 M1's first check needs the shipped command run on a SIP-off CI runner. The run never pushes, so CI cannot
  run it. That check's outcome is split into a new UTERM-023 M2 by amendment. M2 gets a queue row whose note names `make
  ci-waiting-evidence`, and a check in `scripts/ci-waiting-evidence.sh`. If wrong, M1 would stay open until a push.
- The REPL path is covered by a package test, since with SIP on the kernel strips the key from the hardened helper.
- The re-exec marker's name is the implementer's choice, such as `UNITERM_LOADER_REEXEC`. It never leaves the process.

## Found along the way

- `make fmt-check` failed on `QuestionsWireWindowTests.swift`. "Tell a script at the status producer limit that the
  limit, not a missing window, refused it" left one line past the formatter's width. It was fixed in its own commit,
  "Wrap the Questions wire test's host setup to the formatter's width".

## UTERM-023 M1

### What was built

- `LoaderScrub` is the first call in `main` of the bundled command and of the package tests' helper. Its planner takes
  the raw `environ` entries. It proceeds, re-execs once with every `DYLD_` entry removed and a marker added, or refuses.
  A `DYLD_` key that survives the re-exec refuses with status 64 and names the key. A failed exec refuses with status 69
  and names the error. The re-exec'd image unsets the marker `UNITERM_LOADER_SCRUBBED` before anything reads the
  environment.
- The old refusal over a `DYLD_` key in the environment parameter is gone. So is the `csrutil` test helper.
- Every run path is tested with a `DYLD_` key set: Janet package, native entry, declared file, undeclared script,
  `uniterm ask` with a form on a pipe and with the shorthand, the REPL helper, and a REPL pane through the real engine.
  The ask and REPL tests read the re-exec'd helper's environment from outside, through `KERN_PROCARGS2`, with a
  test-support reader.
- The shipped-command probe ad hoc signs a test library and runs `uniterm run --allow env`. It prints one
  `loader-probe:` line with the outcome. It keeps the hardened-runtime and no-entitlement assertions.
- The doc comments and `scripts/check-sandbox-off.sh` now say which mechanism drops the variables on which Macs.
- UTERM-004 carries a Correction of fact and a "Superseded in part by UTERM-023" mark, each with a Decision Log entry.
- The SIP-off CI outcome moved to a new UTERM-023 M2. It has a queue row with the CI-waiting rows, and a check in
  `scripts/ci-waiting-evidence.sh` that reads package job logs for the `loader-probe:` line. `scripts/test-ci.sh` tests
  the check.

### Implementer best guesses

- The shipped-command probe mode is `uniterm run --allow env` on a script that prints its environment, not `controller
  run` of the native fixture. If wrong, the probe would move to the native fixture's `loader:` line.
- The probe accepts both "ran clean" and "killed before `main`", since library validation's result on SIP-off CI is not
  known yet. M2 sets the strict expectation from what CI records.
- "A script given on a pipe" is read as a script whose stdin is a pipe. The app refuses script paths under `/dev`.
- A marker set by hand beside a `DYLD_` key refuses the run. It looks the same as a failed re-exec.
- Exit statuses: 64 for a surviving key, the old refusal's status, and 69 for a failed exec.
- The evidence script reads package job logs from 2026-11-28 on. If the milestone lands later, `probe_since` moves.
- UTERM-004's 2026-11-11 Decision Log entries stay as written, since the freeze forbids editing them. The new Correction
  of fact entry quotes them.

### Review

- Reviewer: no blocking findings.
  - Plan gap: ask and REPL showed only that the run proceeds. Fixed: the tests now read the re-exec'd image's
    environment through `KERN_PROCARGS2`.
  - UTERM-004 lines past the wrap width. Fixed.
  - PLAUSIBLE: the re-exec rebuilt `envp` from `ProcessInfo`'s dictionary. Confirmed by a probe: the dictionary merged a
    duplicate key and dropped an entry with no `=`. Fixed: the planner works on raw `environ` entries, with a test for
    those cases. The test was not run against the dictionary version first. The probe is the evidence.
  - PLAUSIBLE: a REPL test called `setenv` on the test runner. Fixed: an injecting engine adds the key to the launch.
    That test is weaker than the helper-level ones, since the terminal stack may strip the key first.
  - The M1/M2 split was checked and found correct.
- adr-impact: consistent with ADR-14 C2, ADR-10, ADR-13, and ADR-07. No conflicts and no ADR candidates.
- Freeze hunks with origin `other`, left for the user: UTERM-001's Decision Log entries from 2026-11-02 to 2026-11-26,
  UTERM-002's UTERM-061 reference line, UTERM-004's 2026-11-27 reflow at the old line 562 and its ADR-14 reference
  line, and UTERM-009's "Superseded in part by UTERM-062" insertion. All predate this run.

### Checks

- `make fmt-check lint check`: pass, after the separate format fix.
- `make test-ci`: pass.
- `make test-helper-sandbox`: pass. The probe printed `loader-probe: outcome=ran-clean library-loaded=no`, as expected
  with SIP on.
- `make test-package-select` on the 8 touched classes: 133 tests, 0 failures.
- `caffeinate -dimsu make test-package`: pass before the review fixes, in 301 s, and after them: 3500 tests, 10 skipped,
  0 failures, in 304 s.
- No UI code changed, so no UI tests ran.

### Test cost

Each new test runs in under 0.25 s: declared file 0.088 s, undeclared 0.092 s, ask 0.219 s, REPL helper 0.069 s, REPL
pane 0.089 s, shipped probe 0.155 s. `LoaderScrubTests` totals about 0 s.

### Row review

- Reviewer, over the row's range: nothing blocking. Fixes:
  - PLAUSIBLE: M1's checks still claimed that the six start paths hold with SIP off, and that the probes run on SIP-off
    runners. No run has produced either. Fixed by the same best guess as the plan's: their SIP-off halves moved to M2,
    with an amendment and a Decision Log entry. M1 now claims only what ran with SIP on, plus the absence of any SIP
    skip.
  - CONFIRMED: UTERM-046, which is implemented, still listed the deleted `skipUnlessSystemIntegrityIsOn` and an old
    `CommandHelperSandboxTests` wait among the waits that stay. Fixed by a Correction of fact.
  - CONFIRMED: two lines in UTERM-023 and UTERM-004 broke the 120-column wrap. Fixed.
  - CONFIRMED, left for the user: `.cg.yaml` still allows `csrutil status`, which nothing runs now. The file holds the
    user's command-approval rules, so the run did not edit it.
- adr-impact, over the range: no conflicts. ADVISORY: with SIP off, an injected library's initializers can run once in
  the discarded first image, before `main` reaches the scrub. UTERM-023's library-validation risk and M2's recorded
  outcome already cover this case.

### Left open

- UTERM-023 M2 waits on a CI package job that runs the probe and the per-path tests with SIP off, after the user
  pushes.
- `20261115-loader-variables-reach-hardened-command-with-sip-off` stays open until M2 records the SIP-off outcome.

## Final review

The run's final review and ADR review ran in the next run, a `/work-queue next 6` started on 2026-11-28. Its state is
in [the UTERM-047 M1-M2 report](20261128-uterm-047-m1-m2-rate-limit-status-per-source.md). This run's recorded base
was gone after an earlier rebase. The user chose the merge of PR #137, the parent of "Start the command clean of
loader variables on every Mac", as the base. The review covered this run's own commits in that range, found by subject.
The fixes are in "Forget a closed tab's identity while its pane stays open" and "Rewrite ADR-02 into principles, and
restore UTERM-061's decisions with pending overrides".

- Reviewer: no CONFIRMED correctness or security defect across rows.
  - Fixed: ADR-02 was amended with a bare paragraph and no handle, and UTERM-064's log said the rewrite waited on the
    user. `design.md` counts a meaning-preserving rewrite as clarifying wording. ADR-02 is now principles P1 to P6. P6
    is the paragraph the user approved on 2026-11-27, word for word. UTERM-064, now frozen, carries a correction of
    fact for its old entry.
  - Fixed: the UTERM-064 row review had reworded two of UTERM-061's decisions that the user made or kept. Their text is
    restored, and each carries a Pending override with the recommended wording. `proposals.py check` reports the two
    overrides until the user answers.
  - PLAUSIBLE, confirmed and fixed: a tab closed in a live pane kept its identity until the pane closed, so a
    controller that opens and closes tabs in one pane grew the table without bound.
    `testClosingATabDropsItsIdentityWhileThePaneStaysOpen` failed on the unfixed code with the closed tab's identity
    still naming a tab, and passes after.
  - Fixed: the external open's doc comment said any other pane was refused. A pane the program can reach opens beside
    it.
  - Dismissed: the implementer suspected `namesOwnPane` was wrong for a program in a window. Only external callers
    reach `openExternalPane`, and they run in no tab, so the message holds.
- adr-impact: no CONFIRMED conflicts. Two PLAUSIBLE ones are left for the user, since only the user decides an ADR
  deviation:
  - ADR-14 P4 says "Opening a window is a power of its own", and P8 keeps powers separate. UTERM-069's autonomous
    decision "Whether opening a new window is its own permission" lets pane control cover the window an external
    program's first pane opens, said in one line on the approval sheet. UTERM-069 has no ADR Deviations entry for it.
  - ADR-14 C2: with SIP off, an injected library's initializers run once in the discarded first image before the scrub.
    UTERM-023 lists this under "Leaves undone", but not as a deviation or carve-out.
  - ADVISORY: ADR-16, still proposed, has Consequences lines that may be stale now that listings name owners.
- ADR candidates: none pass the bar. The host owning every tab and marker menu is already an Undecided candidate in
  UTERM-042's Decision Log.

### Checks

- `make fmt-select` on the changed Swift files, `make check`, and `make build` pass.
- `caffeinate -dimsu make test-package-select` on `PlaceIdentitiesTests` and `WindowScriptingTests`: 36 tests, 0
  failures.
