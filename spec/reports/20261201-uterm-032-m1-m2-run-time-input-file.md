# UTERM-032 M1-M2: input file granted at run time

Started 2026-12-01 as the first row of a `/work-queue next 6` run. Every commit is in this repo, on `agent/petunia`.
The specs live in this repo, so each milestone's proposal edits ride its commit.

## Run state

- Run base and this row's base: the snip commit right after "Mark UTERM-020 implemented and move its row to history".
- `make ci-waiting-evidence` at plan time reported UTERM-045 M4 and UTERM-060 M5 FIRED and UTERM-060 M7 WAITING.
  None of them is in this run. `next` ran with `--hold UTERM-060`.
- No pins. No parallel rows: the two chains after UTERM-032 share wire, descriptor, and Janet files.
- No held or blocked rows.

| Milestone | Status |
|---|---|
| UTERM-032 M1 | IN PROGRESS |
| UTERM-032 M2 | QUEUED |
| UTERM-034 M1 | QUEUED |
| UTERM-057 M1 | QUEUED |
| UTERM-024 M1 | QUEUED |
| UTERM-024 M2 | QUEUED |
| UTERM-030 M1 | QUEUED |
| UTERM-030 M2 | QUEUED |
| UTERM-025 M1 | QUEUED |

## Best guesses from the plan

1. UTERM-024 M1's `:menu-bar` clauses rest on UTERM-076, which is queued after this run. M1 builds a read gate, a
   declared-command set, and an event shape that accept a second kind, and proves them with a stand-in kind. The
   end-to-end check lands with UTERM-076.
2. UTERM-030 M1's check "the Markdown body delivers controller keys" is built by UTERM-024 M2. M1 verifies it and
   repoints the check by amendment.
3. UTERM-034 M1 builds chunk messages general enough for packages. UTERM-057 reuses them.
4. Both wire changes land in place at ScriptWire 0, and an older peer is refused by name.
5. "As APFS compares names" for input-folder coverage means Unicode-normalized, case-folded comparison. It is a
   function for the folder kind only. The shared `ReadScope.isCovered` stays exact, so UTERM-015's read power does
   not widen.
6. The presenter example lives at `examples/presenter/presenter.janet`.
7. The run does not rebase first.
8. Check scope: each milestone runs `make fmt-check lint check`, the full `make test-package`, and the full
   `make test-app`, per "Test Scope" in `CLAUDE.md`. Review fixes run the package tests and the UI classes they reach,
   per the user's 2026-11-29 request to cut review runs. A review fix that touches shared UI test helpers or app-wide
   code runs the full suite.

## UTERM-032 M1: an input file granted for one run

Commit: "Grant a declared script's input file folder for one run".

The command reads the input file with the invoker's own access, in the new `ScriptInputFile.swift`. The text stays in
the command and reaches the script through `uniterm/input-text` and `uniterm/input-folder`. Only the canonical folder
goes to the app, on the declaration message. The app pairs the folder with the declared `input-file` mark and swaps the
mark for the run-only folder kind. Allow Once and Allow for This Run grant the folder for that run only. The startup
denial is keyed by version plus the folded folder.

### Checks

- `make fmt-check`, `make lint`, `make check`, and `proposals.py check` pass.
- The first full `caffeinate -dimsu make test-package` took 752 s and had one failure, described under "Unowned
  failures" below.
- The review fixes changed `ScriptInputFile.swift`. On the fixed tree, the full `make test-package` passed with no
  failures in 732 s. The `DebuggerTests` case above passed in that run.
- The full `caffeinate -dimsu make test-app` passed: 289 tests in 1879 s. It ran on the tree before the review fixes.
  Those fixes were test-only, apart from the descriptor comparison seam and a deprecation fix in
  `ScriptInputFile.swift`. On the fixed tree, `ScriptRunUITests` passed: 2 tests, which drive the command path.
- The UI test bundle builds.

### Scope

The plan's scope ran as listed. Nothing widened, since the plan already took the full package and UI suites.

### Best guesses from the implementer

All of these are in the proposal's Decision Log as run best guesses.

1. The input file cap is 8 MiB.
2. A folder holding a control character, or longer than 1024 bytes, is refused rather than escaped. This was amended
   into "How the text reaches the script".
3. A hard link grants the folder of the name used. A symlink grants its target's folder. Both come from `F_GETPATH`,
   checked against the resolved path by device, inode, and the folded name.
4. The declaration message takes a new wire tag, 18, and the old tag 12 is retired by name. A folder too long for the
   frame is sent empty, so the app refuses it and never grants a cut folder.
5. The denial key is the verified version plus the folder folded with `PathComparison.alwaysFolding`.
   `ReadScope.isCovered` is unchanged.
6. A direct socket client may not declare `input-file`. The plan did not cover this.
7. `ControllerPolicy.init` drops run-only kinds as a second guard. The review refuses trust choices for a folder run.

### Review findings

The review found no correctness or security defects.

- Fixed: the restored-pane check had no test. The run is not saved state, so the test restarts the host and shows no
  run, no grant, and no script start.
- Fixed: the direct-client refusal had no test.
- Fixed: no test reached the descriptor-mismatch branch. The comparison became a narrow seam with its own test. As
  built says the race itself cannot be forced.
- Fixed: one comment line ran to 101 columns.
- Fixed: two best guesses were missing from the Decision Log entry.
- `adr-impact` reported no conflicts. It named two possible ADR candidates: "a power may be run-only by kind" and "one
  placement table". Neither passes the bar. ADR-14 P9 and P10 and ADR-18 already cover the first, and the second is
  code structure. Neither was recorded.

### Unowned failures

`BrowserInspectorTests.DebuggerTests testAPagesOwnDebuggerStatementNeverPausesItWhileAControllerDebugs` failed once in
the first full package run with `InvalidTransition`. It passed when rerun alone, which proves nothing.

- No browser code changed. `spec/flaky-tests.md` has no entry for it.
- `spec/bugs/20261201-debugger-pause-at-connect-shows-inspector.md` describes a race of the same shape, a page that
  pauses before the bridge hooks it. It does not name this test, so the link is unconfirmed.
- The cause is not diagnosed.

### Freeze

`proposals.py freeze` reports hunks only in UTERM-001, 002, 004, 005, 007, 009, 013, 047, and 069. All have origin
`other`, and this run did not make them. They are left for the user.

### Left to the user

None for this milestone.
