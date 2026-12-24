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

The table sorts paths by these rough rules. A UI test class is `UITests/<Name>UITests.swift`, and any other file under
`UITests/` is a helper. Package tests are files under `Packages/UnitermKit/Tests/`. CI files are `.github/`,
`scripts/`, and the `Makefile`. The rules are good enough to count with. They are not good enough to select with, as
"Tests reach files by path" shows.

### What the last 60 runs show

Read from GitHub on 2026-12-23, over every attempt of the last 60 runs of `ci`: 35 on pull requests and 25 on `main`.

- 91 macOS jobs were cancelled with "The job was not acquired by Runner of type hosted even after multiple attempts".
  Each sat queued for about 15 minutes first. 87 were on pull requests and 4 on `main`.
- On pull requests, about a fifth of package and UI jobs ended that way, and 11 of 73 for each of `swiftpm` and
  `ghostty-offline`.
- 14 of the 35 pull request runs were rerun, 44 times in all. 43 of those 44 reruns followed a job no runner took. One
  followed a test failure. One run needed 11 attempts.
- A job that a runner did take started at once. The median wait was 0.1 minutes.
- A passing pull request run took a median of 38.6 minutes from its start to its last macOS job. The 90th percentile
  was 167 minutes, and the longest was 335.
- No run on `main` was rerun. Its 4 jobs that no runner took never ran.
- A UI shard runs for 26 to 32 minutes, and a package job for 23 to 27. `swiftpm` and `ghostty-offline` each run for
  a median of 0.2 minutes.
- The 49 UI classes sum to 77.7 minutes of test time in `scripts/ui-test-class-times.txt`.

So the wait is not a queue. It is the chance that a job gets no runner, paid once per macOS job, at 15 minutes and a
rerun each time. Each job a run does not start removes one such chance. `swiftpm` gates the package and UI jobs, so a
run whose `swiftpm` gets no runner loses 15 minutes before any test starts.

### An earlier measurement of package test selection

`spec/reports/20261220-ci-first-try-third-measurement.md` asked whether running only the package test targets a change
can reach is worth a proposal. Over 35 pull requests it found that the median pull request would skip 0% of package
test seconds, down from 28% and then 17% in the two windows before. 19 of the 35 changed a build-wide file and so ran
everything. It concluded "The bar is not met."

That measurement counts every file under `scripts/`, `.github/`, `ThirdParty/`, and the `Makefile` as build-wide. So
what package selection saves depends on "What always runs everything". The script behind it,
`scripts/ci-first-try-report.py`, already parses `Package.swift` and computes each target's reach.

### Tests reach files by path

A test can depend on a file it does not link. Some package tests build a path from `#filePath` and read files
elsewhere in the repo. How many do was not counted. About 100 test files mention `#filePath`, and many of those only
pass it along to name a failure's line. Examples of real reads:

- `WindowKitTests/TextViewerScriptTests.swift` reads `UITests/TextViewerUITests.swift`
- `ExecLaunchIsolationTests.swift` reads the sources of `ScriptRuntime`, `ScriptHelper`, and `CJanet`
- `AppletTabBarTests.swift` reads the Xcode project
- `InfoPlistDriftTests.swift` reads `App/Info.plist`
- Others read `docs/scripting.md`, `examples/`, and `starter-list.pin`

The reach runs the other way too. Three UI test classes run
`Packages/UnitermKit/Tests/ExecTestSupport/Fixtures/driver.pl`. `BrowserRemoteUITests` reads
`Sources/BrowserInspector/Resources/webkit-compatibility.json`. The app links `AppletFixtures`, a test support target
that the manifest declares as a plain `.target`, so a selection keyed on `.testTarget` would not see it. UI
test class files also hold helpers that other classes call. `BrowserUITests.swift`, `CanvasUITests.swift`, and
`ScreenshotReviewUITests.swift` each serve other classes.

So neither the package's target graph nor a path pattern is a sound selection alone. Every option below that selects
by graph or by path must also account for these reads.

## Design Decisions (Settled)

### CI runs narrower test sets, and trades some confidence for time

The project is larger than when CI was set up. A pull request runs fewer tests than the full suite, so that work lands
faster. This is a tradeoff between time and confidence, accepted for now.

**Decided by:** user, 2026-12-23

### The goal is fewer tests on every pull request

The point of this proposal is to reduce the tests a pull request has to run. Fewer tests mean fewer macOS jobs, and
fewer jobs mean less waiting for runners. An option that does not reduce the tests does not reduce the wait.

**Decided by:** user, 2026-12-23

## Design Decisions (Open)

### What the options below must meet

Of the last 60 merged pull requests, 51 needed a build. 13 changed only tests. 6 changed app source inside one applet
module. 19 changed a shared module, and 16 of the 25 source changes touched `WindowKit` or `AppletKit`. 11 changed
scripts, the `Makefile`, or CI files. An option that gives a subset only to test-only changes, or only to changes
inside one applet, leaves 32 of 51 running everything. Under the settled goal, each question below needs an option
that also cuts the run for a shared-module change.

### How package tests are chosen

`Packages/UnitermKit/Package.swift` declares 133 targets, 51 of them test targets, mostly one per module. Swift has no
built-in test impact analysis. The target graph gives one at the grain of a target, for the dependencies it knows.

- **The changed targets and their dependents.** A pull request runs the test targets its changed files reach through
  the target graph. A read by path can be missed there. What catches it later depends on "Where the full suite still
  runs". This meets the settled goal.
- **All of them, as today.** The 2 package jobs stay whole whenever a package job runs. Nothing is missed. The package
  side of the wait stays as it is, which does not meet the settled goal.
- **From the target graph alone.** A script maps each changed file to its target, walks to every target that depends on
  it, and runs those test targets through `swift test --filter`. It misses every read by path above, quietly.
- **From the target graph, plus declared extra inputs.** Each test target that reads files by path declares them in a
  checked-in list. A check fails when a test reads a path that its target did not declare. This is sound if the check
  can see every such read, which is itself to be shown.
- **By a kept list.** A file names which test targets each folder runs. It can go stale, and the graph already holds
  most of the same facts.

Constraints on any option that reads the graph:

- `Package.swift` calls `fatalError` when `GhosttyKit.xcframework` is absent. `swift package describe` therefore fails
  on the Linux `changes` runner, with or without a Swift toolchain there.
- `scripts/ci-first-try-report.py` parses the manifest in Python with no toolchain, in `package_targets` and
  `reach_of`. A selection could reuse it.
- The `LogStoreTests` run in a process of their own, in package job 1 only. A selection must keep that.
- The two package jobs split by a fixed list of targets. A small selection may leave one job with nothing to run.

### How UI tests are chosen for a change to app source

A UI test drives the built app through accessibility. It links none of the app's code, so no static analysis ties a
source file to a UI test. This is where the tradeoff lives.

- **The changed area's classes, plus a fixed smoke set.** A pull request runs the UI classes for the applet modules it
  changed. It also runs a small kept list of classes that exercise the shared paths: launch, windows, panes, tabs, and
  the palette. A change to a shared module runs the smoke set, and the classes of each applet it also touched. The
  target is one UI job in place of three. This is the one option here that cuts the run for a shared-module change.
- **The full suite for any app source change.** Only test-only changes run a subset. No confidence is traded on source
  changes. The 27 of 60 pull requests that touch source wait as they do today, which does not meet the settled goal.
- **A kept map from module to UI classes.** A checked-in file names the UI classes each source module runs. A module
  the file does not name runs the full suite. The map can miss a real dependency, and it goes stale as code moves.
- **The target graph, then a map.** The graph finds every applet module a change reaches. The map names each applet
  module's classes. A change to a shared module such as `Theme` then reaches every applet that links it, with no entry
  of its own.
- **A naming rule.** A change under `DataViewerApplet` runs the classes whose names start with `DataViewer`. Shared
  modules, such as `WindowKit` and `AppletKit`, run the full suite. No file to keep, and coarser than a map.
- **A map recorded from coverage.** A full run records which source files each UI class executes, and the map is
  rebuilt from that. It needs coverage builds of the app and a place to keep the result. It is measured, not proven.

`App/` and `Helpers/` belong to no package module. Any map or rule needs an answer for them.

A pull request that edits the map or the selection script is judged by its own edit. Dropping a class from the map
drops it from that run too. Under every option, such a pull request runs everything.

### Where the full suite still runs

A subset can miss a failure. Something must still run everything, or a miss stays hidden until a later full run.

A full run on `main` does not work as that backstop. GitHub cancels a macOS job that no runner picks up. On a pull
request the job is part of a required check, so someone reruns it before the merge. On `main` nothing requires it, and
a cancelled job is never run. Moving the full suite to `main` would move it to where the runner shortage drops it. The
same holds for a scheduled run. So a backstop that can be trusted has to be a required check on a pull request.

- **On a pull request opened for it.** A full run is a pull request of its own, on a schedule or by hand, with the
  usual required check. Its jobs are rerun until they run. A failure covers every merge since the last one that passed.
- **On every Nth pull request, or on a pull request that asks.** Most pull requests run a subset. Some run everything,
  by a count or by the author's request. A miss is found on the next full one.
- **Nowhere on a routine.** Each test runs when a change selects it. A miss in an unselected test stays hidden until a
  change to its own area runs it. The cheapest, and it leaves the most hidden.

The three options below were listed first. Each depends on a run on `main`, and fails for the reason above.

- **On the push to `main`.** Each merge runs the full suite when its pull request ran a subset. It costs the macOS jobs
  the subset saved, moved to after the merge. That run competes with the next pull request for the 5 runners.
- **On a schedule.** A nightly run tests `main`. A miss is found within a day, among that day's merges. It costs one
  full run a day.
- **On `main`, covering everything since the last full pass.** A full run that a newer push cannot cancel, or one that
  starts when the last finishes and tests the newest commit. A failure then names the range of merges it covers.
- **On a label or a manual run only.** Nothing runs the full suite unless someone asks. The cheapest, and a miss stays
  hidden until the next unrelated full run.

Constraints from the workflow as it stands:

- `ci.yml` cancels an older run on the same ref when a newer one starts. On `main`, a docs-only push would cancel the
  full run of the merge before it and start none of its own. Pull requests 303 and 304 merged 3 minutes apart on
  2026-12-23, the second docs-only. So a full run on each push does not always finish, and a failure can cover several
  merges.
- A scheduled run on `main` shares that concurrency group with pushes, so each can cancel the other.
- `scripts/ci-tested-tree.sh` skips the package and app jobs on a push when the merged pull request's `ci` check passed
  on the same tree. It reads only that check's conclusion, and does not know which tests ran. After a subset run it
  would skip the full run too.

### How the push to `main` learns what a pull request ran

The tested-tree skip is sound only for a pull request that ran the full set. This question applies only when "Where
the full suite still runs" settles on the push to `main`. The `changes` job holds `checks: read`, and each Actions
job publishes a check run, so it can read every job's name and conclusion today.

- **A separately named check.** A full run reports a second check, and the skip requires it.
- **The run's own record.** The skip reads the pull request run's job names and conclusions, which needs no new
  permission. Reading a file the run uploaded would need a wider one.
- **The skip recomputes the selection.** It runs the selection for the pull request's diff, and skips only when the
  answer is "everything". Nothing new to publish, and it trusts that the selection has not changed since.

### What happens when a full run on `main` fails

A subset passed, the work merged, and the full run then failed. Nothing today says who is told or what stops.

- **Landing stops until it is fixed or reverted.** The next pull request cannot merge. Safe, and one flake holds
  everything.
- **It is reported, and landing goes on.** A notice names the failing tests and the merges the run covers. Later merges
  pile onto a broken `main`.
- **It is filed as a bug by the run.** As above, with a record that outlives the notice.

### What always runs everything

Some changes reach every test, or cannot be placed. Candidates for the list:

- `Packages/UnitermKit/Package.swift` and `Package.resolved`
- The Ghostty pin, `ThirdParty/ghostty-patches/`, and `scripts/build-ghostty.sh`
- The `Makefile`, `.github/`, and the scripts the test targets run
- Shared test support targets, such as `TerminalTestSupport` and `ExecTestSupport`
- The Xcode project and scheme
- Any path the selection script does not recognize

The last entry is the safe default: unknown means full. It does not cover a recognized path that a test reads from
outside its target, such as `App/Info.plist` or `docs/scripting.md`.

The open part is how fine the list is. A change to `scripts/ci-waiting-evidence.sh` reaches no test, and 8 of 60 pull
requests changed only CI files. The earlier measurement found that a coarse list leaves the median pull request
skipping nothing.

### What a change under `UITests/` runs

- **The full UI suite, and the package tests that read `UITests/`.** Any change under `UITests/` runs every UI class.
  Simple. It saves only the package side, and only where no package test reads the changed file.
- **The changed classes and the callers of what they define.** A script finds, by symbol, every class that calls a
  function the changed file defines. A search by file or type name is not enough: `UITestWaiting` extends
  `XCUIElement`, and class files define helpers too. `UnitermUITestCase` runs the full suite.
- **The changed classes only.** The cheapest. It misses a class that calls a helper the changed class file defines.

Not every test class is named `<Name>UITests.swift`. `InputRecordingProofTest.swift` is one. The built bundle lists
class names and counts, not the file each class sits in, and the Linux `changes` job has no bundle. So the selection
maps a changed file to its classes from the source, and the shard then checks those names against the bundle.

### Where the checks that are not tests run

`fmt-check`, `lint`, `check`, `test-ci`, `test-helper-sandbox`, and `swiftpm-offline-check` run inside package job 0
today. A pull request that skips the package jobs would skip them too. Eight of the `check` scripts name `UITests/`, so
a UI-test-only change still needs them. ADR-07 names `make check` as what enforces Janet isolation, and ADR-10 names
`make test-helper-sandbox` as the proof of a helper's sandbox. The workflow's own comment puts these checks at about 8
minutes, after about 6 to build.

- **They always run.** They move to a job of their own, or stay in package job 0, which then runs with no tests when
  none are selected.
- **They split.** Source scans always run. Checks that need a build follow their inputs. `test-ci` already runs on
  Linux in the `changes` job. `fmt-check` needs Swift, and `test-helper-sandbox` needs a built app.
- **They follow the selection.** Each check runs only when its inputs changed.

### How a subset maps onto jobs

Fewer tests cut the wait only when they also cut the macOS jobs that start. A job that starts with nothing to run
still waits for a runner. So under the settled goal, the job count must follow the selection.

- **The same jobs, some empty.** 3 UI shards and 2 package jobs always start, and an empty one ends at once. No change
  to the job list, and each empty job still waits for a runner. `make test-app-shard` fails on an empty shard today.
- **The job count follows the selection.** A small selection runs in one job. The matrix is computed by the `changes`
  job. `scripts/ci-result.sh` must then expect a different job list per run.

Also open here: whether `swiftpm` and `ghostty-offline` run for a test-only change. They are 2 of the 7 macOS jobs, and
`ci-result.sh` requires both.

### How an author asks for the full suite

A subset is a guess. An author who doubts it needs a way to run everything on one pull request.

- **A label on the pull request.** Visible in the list, and removable. `ci.yml` uses the default `pull_request` types,
  so adding a label starts no run today.
- **A line in the pull request's description.** No label to create, and easy to miss in review. Editing a description
  starts no run today either.
- **A manual run of the workflow.** `workflow_dispatch` already runs everything. Whether its `ci` check gates the merge
  was not checked.

### Whether this proposal carries the expedient marker

A `**Tradeoffs:** expedient` line would rank implementation cost above robustness for every option in this proposal.
The settled decision trades test confidence for time. It does not say the mechanism itself may be built cheaply.

- **No marker.** Each mechanism is still chosen as the most robust one that meets the decision.
- **The marker, with a reason.** Options above may then be chosen for being quick to build.

## Risks

- **A subset misses a failure, and it lands on `main`** — likelihood: high, impact: medium.
  Accepted: this is the tradeoff the settled decision takes. How soon a miss is found depends on "Where the full suite
  still runs".
- **A full run on `main` is cancelled and never replaced** — likelihood: high, impact: medium.
  A docs-only push cancels the full run before it. Mitigation: none until "Where the full suite still runs" settles.
  The option chosen there must say how a cancelled run is made up.
- **A test's read of a file outside its target is missed quietly** — likelihood: high, impact: high.
  Package tests read repo files by path, and UI tests run package fixtures. Mitigation: none until "How package
  tests are chosen" and "What a change under `UITests/` runs" settle. "Unknown means full" does not help, since these
  paths are known.
- **The selection is wrong in a way nobody sees** — likelihood: medium, impact: high.
  A script that picks too few tests passes quietly. Mitigation: `make test-ci` gains fixture cases for each kind of
  change, an unrecognized path runs everything, and each run logs the tests it chose and why.
- **A pull request changes its own selection** — likelihood: low, impact: high.
  An edit to the map or the script can drop the tests that would catch it. Mitigation: such a change runs everything.
- **The required `ci` check passes on less than it did** — likelihood: high, impact: medium.
  Branch protection reads one check. A green check stops meaning "every test passed". Mitigation: the check's summary
  says which set ran, and `scripts/ci-result.sh` fails when a job's result does not match the set chosen for it.
- **Records built from CI runs mix subset and full runs** — likelihood: high, impact: low.
  `scripts/ui-test-class-times.py` takes any run whose app shards passed, so a subset run would rewrite the times file
  with only its classes. `scripts/ci-waiting-evidence.sh` counts any run with an app job toward the first-try
  measurement. Mitigation: both read only full runs. `scripts/flaky-clean-runs.py` already skips an attempt in which
  the test did not start.
- **Local scoped runs lose their backstop** — likelihood: medium, impact: medium.
  `CLAUDE.md` lets a local check be scoped because "CI runs the full UI suite on every pull request that needs a
  build". That sentence becomes false. Mitigation: the Test Scope section changes with this proposal, and says where
  the full suite still runs.

No decision here is a one-way door. Reverting the change detection restores full runs on every pull request.

## Milestones

### M1: Test-only changes run only what they touch

**Status:** NOT STARTED

- A pull request that changes only files under `UITests/` runs what "What a change under `UITests/` runs" settles
- A pull request that changes only package tests runs no UI shard, unless a UI test uses a changed file
- A change to `Tests/ExecTestSupport/Fixtures/driver.pl` runs the UI classes that run it
- A change to a test target the app links runs the UI suite
- A change to `UITests/TextViewerUITests.swift` runs the package test that reads it
- The checks that are not tests run as "Where the checks that are not tests run" settles
- A path the selection does not recognize runs everything
- A selection of one class passes, and a selection that names a test the bundle lacks fails
- A job that the selection gives nothing to run passes, and says so
- A change to `InputRecordingProofTest.swift` runs its class
- A pull request that changes the selection itself runs everything
- The full suite runs where "Where the full suite still runs" settles
- A full run that a newer push cancelled is made up, where "Where the full suite still runs" has one on `main`
- A full run that fails after a subset passed is handled as "What happens when a full run on `main` fails" settles
- `make test-ci` has a fixture case for each kind of change in the Motivation table
- `scripts/ci-result.sh` fails when a job's result does not match the set chosen for it
- Where the push to `main` runs the full suite, it skips its tests only when the merged pull request ran the full set
- Each run logs the tests it chose, and the rule that chose them
- The recorded class times and the first-try measurement read only full runs
- The Test Scope section of `CLAUDE.md` and the README describe what CI runs

### M2: Package tests follow what a change can reach

**Status:** NOT STARTED

Built only if "How package tests are chosen" settles on a selection.

- The share of package test seconds the median pull request would skip, under the settled build-wide list, is recorded
  in the As built block before anything else is built
- A change inside one module runs that module's tests and the tests of every target that depends on it
- A change to a file that a test reads by path runs that test
- A change to a file in no target runs every package test
- The `LogStoreTests` classes the selection reaches still run in a process of their own, and that step passes when
  the selection reaches none
- A selection that includes `BrowserInspectorTests` still skips `BrowserInspectorSmokeTests`, as CI does today
- A `make test-ci` case fails when the selection's view of the graph differs from `Package.swift`

### M3: A source change runs a subset of UI tests

**Status:** NOT STARTED

- A change to app source runs the UI classes that "How UI tests are chosen for a change to app source" settles
- A change under `App/` or `Helpers/` runs what that decision says for them
- A change to a package file that a UI test reads by path, such as `webkit-compatibility.json`, runs that class
- A full run that fails after a subset passed names the merges it covers
- An author can ask for the full suite as "How an author asks for the full suite" settles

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
- 2026-12-23: A critic pass on the draft showed that tests read files outside their targets by path, that a full run
  on `main` can be cancelled by a docs-only push, and that an earlier report had measured package selection. The draft
  had said the target graph trades away no confidence. That claim was removed. The pass added the Motivation sections
  on the earlier measurement and on reads by path, three open questions, three risks, and options and constraints on
  the others. It settled nothing.
- 2026-12-23: The user restated the goal: the point is to reduce the tests that have to run. Counting the last 60
  merged pull requests by module showed that subsets for test-only and single-applet changes leave 32 of 51 running
  everything. The goal became a settled decision. The package and UI questions each gained an option that runs a
  subset on the pull request and the rest on `main`. No critic pass has seen these two options.
- 2026-12-23: The user ruled out moving the full suite to `main`. A macOS job that gets no runner is cancelled. On a
  pull request it is rerun, since the check is required. On `main` it is never run. An earlier edit today had written
  a full run after the merge into the text of the user's goal decision. That sentence was the agent's, not the
  user's, and it was removed. The backstop question gained three options that do not depend on `main`.
- 2026-12-23: A re-check pass converged with no design-level finding. It corrected two facts: `AppletFixtures` is a
  plain target, and the `changes` job can already read each job's check run. Its other findings became milestone
  checks. The safeguards for a cancelled or failed full run, and for a pull request that edits the selection, moved
  from M3 to M1, so no subset ships without them.

## References

- UTERM-044: Shard CI's UI Tests Across macOS Runners
- ADR-07: Failure isolation
- ADR-10: App unsandboxed, helpers sandboxed
- `scripts/ci-changes.sh`, `scripts/ci-tested-tree.sh`, `scripts/ci-result.sh`, `scripts/ci-first-try-report.py`
- `spec/reports/20261220-ci-first-try-third-measurement.md`
- `spec/reports/20261205-ci-package-job-speed.md`
- [GitHub Actions limits](https://docs.github.com/en/actions/reference/limits)
