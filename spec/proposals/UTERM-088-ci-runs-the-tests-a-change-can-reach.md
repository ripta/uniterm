# UTERM-088: CI Runs the Tests a Change Can Reach

**Status:** draft
**Created:** 2026-12-23
**Updated:** 2026-12-23

## Impacts

- UTERM-044 — its M1 check "Every UI test class runs in exactly one shard, and CI fails when one does not". Under this
  proposal that holds for a full run only. UTERM-044 is implemented, so its text stays as the record of what shipped.

## Summary

A pull request runs only the package tests and the UI tests that its changed files can affect. Today CI has two modes.
A change that touches only Markdown under `spec/` or at the repo root skips every macOS job. Any other change runs all
of them.

## Motivation

Every pull request that needs a build starts 7 macOS jobs: SwiftPM preparation, 2 package jobs, 3 UI shards, and the
offline Ghostty check. GitHub caps the account at 5 macOS jobs at once, and macOS runners are in short supply. So a
pull request waits on runners as well as on tests, and two pull requests at once wait on each other.

The suite has grown with the project. The full UI suite takes about 60 minutes of test time, measured over 485 tests on
2026-12-17. A change to one UI test class waits for all of it.

The last 60 merged pull requests, numbers 243 to 304, changed these kinds of files:

| Kinds of files changed | Pull requests | What CI runs today |
|---|---|---|
| Markdown under `spec/` or at the root only | 9 | Nothing |
| Package tests only, with or without docs | 9 | Everything |
| UI test class files only, with or without docs | 4 | Everything |
| CI files, scripts, or the Makefile only, with or without docs | 8 | Everything |
| Tests and CI files together, no app source | 3 | Everything |
| App source, with anything else | 27 | Everything |

Of the 27 that changed app source, 11 changed package tests and no UI test.

A file counts as a UI test class when its path is `UITests/<Name>UITests.swift`, and as a UI test helper when it is any
other file under `UITests/`. Package tests are files under `Packages/UnitermKit/Tests/`. CI files are `.github/`,
`scripts/`, and the `Makefile`.

## Design Decisions (Settled)

### CI runs narrower test sets, and trades some confidence for time

The project is larger than when CI was set up. A pull request runs fewer tests than the full suite, so that work lands
faster. This is a tradeoff between time and confidence, accepted for now.

**Decided by:** user, 2026-12-23

## Design Decisions (Open)

### How package tests are chosen

`Packages/UnitermKit/Package.swift` declares 133 targets, 51 of them test targets, mostly one per module.
`swift package describe --type json` lists each target's sources and dependencies. Swift has no built-in test impact
analysis, but that graph is enough for a sound one at the grain of a target. A test target cannot be affected by code it
does not link.

- **From the target graph.** A script maps each changed file to its target, walks to every target that depends on it,
  and runs those test targets through `swift test --filter`. A file that belongs to no target, or to a target the
  script cannot place, runs every package test. No confidence is traded away.
- **All of them, as today.** The 2 package jobs stay whole whenever a package job runs. Simple, and it leaves the
  package side of the wait as it is.
- **By a kept list.** A file names which test targets each folder runs. It can go stale, and the graph already holds
  the same facts.

Open under the first option: whether the graph is read on the Linux `changes` runner, which has no Swift toolchain
today, or is written to a checked-in file that `make test-ci` proves current.

### How UI tests are chosen for a change to app source

A UI test drives the built app through accessibility. It links none of the app's code, so no static analysis ties a
source file to a UI test. This is where the tradeoff lives.

- **A kept map from module to UI classes.** A checked-in file names the UI classes each source module runs. A module
  the file does not name runs the full suite. The map can miss a real dependency, and it goes stale as code moves.
- **A naming rule.** A change under `DataViewerApplet` runs the classes whose names start with `DataViewer`. Shared
  modules, such as `WindowKit` and `AppletKit`, run the full suite. No file to keep, and coarser than a map.
- **A map recorded from coverage.** A full run records which source files each UI class executes, and the map is
  rebuilt from that. It needs coverage builds of the app and a place to keep the result. It is measured, not proven.
- **The full suite for any app source change.** Only test-only changes run a subset. No confidence is traded on source
  changes, and the 27 of 60 pull requests that touch source wait as they do today.

### Where the full suite still runs

A subset can miss a failure. Something must still run everything, or a miss stays hidden until a later full run.

- **On the push to `main`.** Each merge runs the full suite when its pull request ran a subset. A miss is found one
  merge later, and names its pull request. It costs the macOS jobs the subset saved, moved to after the merge.
- **On a schedule.** A nightly run tests `main`. A miss is found within a day, among that day's merges. It costs one
  full run a day.
- **On a label or a manual run only.** Nothing runs the full suite unless someone asks. The cheapest, and a miss stays
  hidden until the next unrelated full run.

The push to `main` has a skip that this must account for. `scripts/ci-tested-tree.sh` skips the package and app jobs
when the merged pull request's `ci` check passed on the same tree. It does not know which tests that check ran. After a
subset run it would skip the full run too. Whichever option is chosen, the skip must apply only when the pull request
ran the full set.

### What always runs everything

Some changes reach every test, or cannot be placed. Candidates for the list:

- `Packages/UnitermKit/Package.swift` and `Package.resolved`
- The Ghostty pin, `ThirdParty/ghostty-patches/`, and `scripts/build-ghostty.sh`
- The `Makefile`, `.github/`, and the scripts the test targets run
- Shared test support targets, such as `TerminalTestSupport`
- The Xcode project and scheme
- Any path the selection script does not recognize

The last entry is the safe default: unknown means full. The open part is how fine the rest is. A change to
`scripts/ci-waiting-evidence.sh` reaches no test, and 8 of 60 pull requests changed only CI files.

### What a change to a UI test helper runs

- **The classes that call it.** A script finds the helper's callers by name. `UnitermUITestCase`, which every class
  inherits, runs the full suite.
- **The full UI suite.** Any file under `UITests/` that is not a test class runs everything. Simple, and it matches the
  project's local rule only for helpers whose callers cannot be listed.

### Where the checks that are not tests run

`fmt-check`, `lint`, `check`, `test-ci`, `test-helper-sandbox`, and `swiftpm-offline-check` run inside package job 0
today. A pull request that skips the package jobs would skip them too. Six of the `check` scripts read `UITests/`, so a
UI-test-only change still needs them. ADR-07 names `make check` as what enforces Janet isolation, and ADR-10 names
`make test-helper-sandbox` as the proof of a helper's sandbox.

- **They always run.** They move to a job of their own, or stay in package job 0, which then runs with no tests when
  none are selected. Which checks need macOS decides where they can go.
- **They follow the selection.** Each check runs only when its inputs changed. More to get right, for checks that are
  cheap beside the tests.

### How an author asks for the full suite

A subset is a guess. An author who doubts it needs a way to run everything on one pull request.

- **A label on the pull request.** Visible in the list, and removable.
- **A line in the pull request's description.** No label to create, and easy to miss in review.
- **A manual run of the workflow.** Runs outside the pull request's checks, so it does not gate the merge.

### Whether this proposal carries the expedient marker

A `**Tradeoffs:** expedient` line would rank implementation cost above robustness for every option in this proposal.
The settled decision trades test confidence for time. It does not say the mechanism itself may be built cheaply.

- **No marker.** Each mechanism is still chosen as the most robust one that meets the decision.
- **The marker, with a reason.** Options above may then be chosen for being quick to build.

## Risks

- **A subset misses a failure, and it lands on `main`** — likelihood: high, impact: medium.
  This is the tradeoff the settled decision accepts. How soon a miss is found depends on "Where the full suite still
  runs", which is open. Until that settles, this risk has no mitigation.
- **The selection is wrong in a way nobody sees** — likelihood: medium, impact: high.
  A script that picks too few tests passes quietly. Mitigation: `make test-ci` gains fixture cases for each kind of
  change, an unrecognized path runs everything, and each run logs the tests it chose and why.
- **A flake's clean-run count means less** — likelihood: medium, impact: low.
  `spec/flaky-tests.md` counts clean CI runs after a fix. A run that did not select the test proves nothing about it.
  Mitigation: the count takes only runs that selected the test. `scripts/flaky-clean-runs.py` must learn which those
  are.
- **The required `ci` check passes on less than it did** — likelihood: high, impact: medium.
  Branch protection reads one check. A green check stops meaning "every test passed". Mitigation: the check's summary
  says which set ran, and `scripts/ci-result.sh` fails when a job's result does not match the set chosen for it.
- **Local scoped runs lose their backstop** — likelihood: medium, impact: medium.
  `CLAUDE.md` lets a local check be scoped because "CI runs the full UI suite on every pull request that needs a
  build". That sentence becomes false. Mitigation: the Test Scope section changes with this proposal, and says where
  the full suite still runs.

No decision here is a one-way door. Reverting the change detection restores full runs on every pull request.

## Milestones

### M1: Test-only changes run only what they touch

**Status:** NOT STARTED

The cases that follow from what each job compiles.

- A pull request that changes only UI test class files runs those classes, and no package tests
- A pull request that changes only package tests runs no UI shard
- A pull request that changes a UI test helper runs what "What a change to a UI test helper runs" settles
- The checks that are not tests run as "Where the checks that are not tests run" settles
- A path the selection does not recognize runs everything
- `make test-ci` has a fixture case for each kind of change in the Motivation table
- `scripts/ci-result.sh` fails when a job's result does not match the set chosen for it
- The push to `main` skips its tests only when the merged pull request ran the full set
- Each run logs the tests it chose, and the rule that chose them
- The Test Scope section of `CLAUDE.md` and the README describe what CI runs

### M2: Package tests follow the target graph

**Status:** NOT STARTED

- A change inside one module runs that module's tests and the tests of every target that depends on it
- A change to a file in no target runs every package test
- A `make test-ci` case fails when the selection's view of the graph differs from `Package.swift`

### M3: A source change runs a subset of UI tests

**Status:** NOT STARTED

- A change to app source runs the UI classes that "How UI tests are chosen for a change to app source" settles
- The full suite runs where "Where the full suite still runs" settles
- An author can ask for the full suite as "How an author asks for the full suite" settles
- A full run that fails after a subset passed names the pull requests it covers

### M4: The trade is measured

**Status:** NOT STARTED

- The time from a pull request's first push to a finished `ci` check, before and after, is recorded in the As built
  block
- Every failure a full run found that a subset had passed is recorded in the As built block, with its pull request
- The user rules on whether the subsets stay, widen, or narrow

## Decision Log

- 2026-12-23: Filed after a pull request that changed only UI tests and bug files would have run the full suite. The
  user chose to try narrower CI runs, trading confidence for time for now.
- 2026-12-23: An ADR check found no ADR on CI, test scope, or test selection. ADR-07 and ADR-10 name `make check` and
  `make test-helper-sandbox`, which ride in package job 0. That became the open question on the checks that are not
  tests.

## References

- UTERM-044: Shard CI's UI Tests Across macOS Runners
- ADR-07: Failure isolation
- ADR-10: App unsandboxed, helpers sandboxed
- `scripts/ci-changes.sh`, `scripts/ci-tested-tree.sh`, `scripts/ci-result.sh`
- `spec/reports/20261205-ci-package-job-speed.md`
- [GitHub Actions limits](https://docs.github.com/en/actions/reference/limits)
