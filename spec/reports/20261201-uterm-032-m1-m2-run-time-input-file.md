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
| UTERM-032 M1 | DONE |
| UTERM-032 M2 | DONE |
| UTERM-034 M1 | DONE |
| UTERM-057 M1 | DONE |
| UTERM-024 M1 | DONE |
| UTERM-024 M2 | DONE |
| UTERM-030 M1 | DONE |
| UTERM-030 M2 | DONE |
| UTERM-025 M1 | DONE |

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

## UTERM-032 M2: remembered input folders

Commit: "Remember a script's input folder under its approval".

Each protected location now has a stable name, which a test pins to its extent. A remembered folder lives in the one
`policy.json`, with the sorted names of the protected locations its sheet left out. A later run on that folder, or on
one inside it, is admitted without a sheet. A name this build does not know makes the folder ask again, and the entry
is kept unchanged. One approval holds at most 32 folders. For a folder run, a covering approval is checked before any
startup denial.

### Checks

- `make fmt-check`, `make lint`, `make check`, and `proposals.py check` pass. The two `proposals.py check` findings are
  the row-level ones the coordinator settles at the row's finish.
- The full `caffeinate -dimsu make test-package` passed in 735 s before the review fixes, and in 731 s after them.
- The full `caffeinate -dimsu make test-app` ran on the tree before the review fixes: 289 tests and 1 failure. The
  failure was `WindowSlotUITests.testBothWindowSlotsAtEachEdgeForReview`, at `WindowSlotUITests.swift:271`: "(410.0,
  752.0, 688.0, 16.0) runs into (461.0, 755.0, 17.5, 10.0), light, bottom". It is a known, unresolved entry in
  `spec/flaky-tests.md`. The milestone does not touch the status bar or its slots. The sighting is logged there.
- After the review fixes, `make test-app-select` ran `ControllerConsentUITests`, `ScriptRunUITests`,
  `PendingRequestsUITests`, and `WindowSlotUITests`: 18 tests passed in 176 s. The flaky slot test passed there.

### Scope

The plan's scope ran in full. The review fixes reach coverage, the review sheet, and the Controllers window. They are
not app-wide code, so they took the UI classes they reach, per the plan's best guess for review fixes.

### Best guesses from the implementer

All of these are in the proposal's Decision Log as run best guesses.

1. One approval holds at most 32 folders, counted after a covering folder replaces held ones. The cap refuses only a
   remember that grows the count past 32.
2. A recorded name is lowercase letters, digits, and `-`, at most 32 bytes. An entry holds at most 64 names, and the
   reader checks their form only.
3. The Photos library is recorded for every folder. The sheet names it only when `~/Pictures` lies inside the folder.
4. A folder outside a tab must lie within a policy folder by names alone, with no name gate. This way a policy the
   build writes always reads back.
5. A covering folder replaces held folders, except one that records an unknown name.
6. Names and coverage are computed off the main actor, with the home folder's links resolved.
7. A covered run's standing grant is the deck's own folder, not the stored one.
8. `isRunOnly` became `isDeclarationOnly`.

### Review findings

- Fixed, ADR-14 P10 (accepted), from `adr-impact`: the plan's best guess folded names everywhere. On a case-sensitive
  volume, a remembered `/x/Talks` would have covered `/x/talks`, a folder the user never approved.
  - Coverage, the startup denial key, and the sheet's labels now use the folder's own volume rule. The rule is asked
    off the main actor, and comparison is exact when the volume cannot be asked.
  - The proposal and the Decision Log say the earlier guess was wrong and what replaced it.
  - This reverses plan best guess 5 for coverage and the denial key.
- Fixed, confirmed: the sheet and the Controllers window named fewer protected locations than coverage subtracts when
  the home folder is reached through a link. Both now use the link-resolved list.
- Fixed, traced and confirmed: a policy already holding more than 32 folders refused every later remember, even one
  that added no folder.
- Fixed: a cap refusal while replacing an older version left the trust-removal counters raised.
- Fixed while fixing the link-resolved list: the "Leaves out" line listed "other apps' containers" twice.
- Fixed: one missing "Amended" marker, one comment, one 103-column line, and a forwarding wrapper.
- `adr-impact`, ADVISORY: ADR-18 (proposed) P4 says a build keeps unread only whole entries. A folder that records an
  unknown name keeps that name as an opaque part inside an entry the build reads. The entry never covers a run, so it
  grants nothing. ADR-18 does not describe this case. It is left for the user's next ADR review.
- `adr-impact` named three possible ADR candidates: protected-location names as a stored contract, unknown parts kept
  inside a readable entry, and admission order against denials. None was recorded. The first two fall under ADR-18's
  compatibility story and the advisory above. The third is the proposal's own settled decision.

### Bugs found

None open. The link-resolved list and the duplicate label were fixed in this milestone.

### Test cost

`DeclaredFileRunTests` ran in about 97 s. Two revoke tests dominate it, because they wait for a helper's 30-second
sleep to end. M2's new revoke test waits for the run list to empty instead.

## Row review: UTERM-032 M1-M2

The holistic review found no correctness or security defects. `adr-impact` confirmed the ADR-14 P10 fix holds across
the range. It kept the ADR-18 P4 note ADVISORY.

Fixed, in "Bring UTERM-032's docs and comments in line with the volume rule":

- `docs/scripting.md` said a different case spelling of a remembered folder is always covered. It now names the volume
  rule.
- The `startupKey` doc comment still said names compare "as APFS compares names".
- M1's As built bullet on the folded denial key now points to its replacement.
- The proposal cited the superseded ADR-09 in three places. They now cite ADR-14, with a Decision Log entry.
- Several added comments ran past 100 columns.

Not acted on: the review's note on the flaky-test entry needed no change. `ScriptInputFile.swift` compares the
descriptor name with a folded rule. The device and inode check also applies there, so it is not a coverage decision.

Checks: `make fmt-check`, `make lint`, `make check`, and `proposals.py check` pass. The edits are comments, docs, and
spec only, so no tests ran.

## Final review and ADR review of the run

The final review covered all 28 commits from the run base through "Mark UTERM-025 implemented and move its row to
history". It found no blocking issues.

- No ADR file was added or edited.
- `proposals.py check` is clean.
- `proposals.py freeze` shows no hunk this run made.
- The ScriptWire tag churn is clean. Every retired tag is named in `ScriptRetired.swift`, and none is reused.

Three commits in that range came from another session sharing this checkout, not from this run: "Log five CI flake
sightings from landing the first petunia batches", "Log a typed-text browser input flake from landing the browser
download batch", and "File a bug: a site's login can be lost on a quick quit". The final review found that the
`BrowserPageUITests.testASiteLoginSurvivesAQuitAndARelaunch` flake entry from that session lacks the shard's logged
selection, which the Rule asks for. This run did not make that entry and did not change it.

Fixed, in "Correct stale package-run text and tidy the run's docs and bug files":

- The command's help text and a `ScriptVM` comment still said a Janet package runs from uniterm's verified copy.
- `docs/scripting.md`'s input-file example used the presenter's name with a flag the presenter does not read.
- The calls table's new rows already followed the table's layout, so they were not changed.
- The three bug files this run closed now use the fixed-bug header form.

The whole-run `adr-impact` pass raised one concern that crosses rows, against ADR-14 P8 ("one granted power never
silently grants another"). A controller holding both `pane-capture` and an input-folder grant can read the contents of
images inside the granted folder by showing them in a slide and capturing the pane. No sheet line names that read.
UTERM-030's Decision Log already marks it as awaiting the user's ruling. The user can confine capture of granted-folder
images, add a line to the approval sheet, or accept the combination.

Its other notes are ADVISORY and need no change now:

- ADR-18 P4: unknown names kept inside a readable folder entry.
- ADR-14 C2: Janet packages run from verified bytes with no snapshot.
- ADR-14 P15: a controller can bind Tab.
- ADR-04: its Context still says "keys have two owners".

ADR candidates recorded in Decision Logs:

- UTERM-030: an applet receives run-held authority only as a scoped grant, never as a path. It is Undecided.
- UTERM-057: a file a program names reaches uniterm only through the program's own access. It waits on the manual
  attribution check. UTERM-034 lists the same candidate as Declined, and the two entries disagree.
