# UTERM-088: CI Runs the Tests a Change Can Reach

**Status:** accepted
**Created:** 2026-12-23
**Updated:** 2026-12-30

## Impacts

- UTERM-044 — its M1 check "Every UI test class runs in exactly one shard, and CI fails when one does not". Under this
  proposal that holds for a full run only. UTERM-044 is implemented, so its text stays as the record of what shipped.

## Summary

A pull request runs only the package tests and the UI tests that its changed files can affect, and a local run can use
the same selection. A nightly run on `main` still runs everything.

Today CI has two modes. A change that touches only Markdown under `spec/` or at the repo root skips every macOS job. Any
other change runs all of them.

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

Read again on 2026-12-26, over the last 60 runs: 30 of 106 package jobs and 54 of 159 UI shards on pull requests got no
runner. So the chance per job has risen since. That day the mainline also gained a `rerun-unstarted` workflow. It
reruns the jobs of a finished run when every failure is a job no runner took. On `main` it does so only while that
commit is still the newest. The change "Use GetMac on attempt 5 when GitHub has no free Mac" has since landed. It adds
a paid fallback for pull requests only, and the label triggers. On 2026-12-30 the package held 153 targets, 56 of them
test targets, and the UI tests 52 classes. Amended 2026-12-30; see Decision Log.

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

### A replay of the last 70 merged pull requests

Replayed on 2026-12-26 through the target graph plus each known read by path. Test times came from one passing run.
57 of the 70 needed a build. The package tests take 34.9 minutes in all.

| What forces every package test | Median share of package test time run | Runs everything | Runs none |
|---|---|---|---|
| Every script, the `Makefile`, `.github/`, the manifest, and `ThirdParty/` | 100% | 33 | 6 |
| The manifest, the Ghostty inputs, the test runner, the `Makefile`, and `.github/` | 78% | 25 | 10 |
| The manifest, the Ghostty inputs, and the test runner | 27% | 12 | 16 |

The `Makefile` changed in 13 of the 57 and `.github/` in 11. `WindowKit` is the module changed most often. Its
change reaches 23% of package test time. `AppletKit` reaches 78%.

For UI tests the graph alone helps little, since `AppletKit`, `SourceAccess`, and `DirectoryResolution` each reach all
ten applets. Running every reached applet's classes gives a median of 55 of 82 minutes.

### Tests reach files by path

A test can depend on a file it does not link. Some package tests build a path from `#filePath` and read files
elsewhere in the repo. A scan on 2026-12-26 found 12 of the 55 test targets that do. Three of them list a whole folder,
so a new file there changes what the test reads. No shared helper finds the repo root. Examples of real reads:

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

### The selection applies to local runs and to CI

Running only the tests a change touches applies to both local test runs and CI test runs. This settles where a selection
applies. Which selection is used stays open below.

**Decided by:** user, 2026-12-26

### How package tests are chosen

`Packages/UnitermKit/Package.swift` declares 148 targets, 55 of them test targets, mostly one per module. Swift has no
built-in test impact analysis. The target graph gives one at the grain of a target, for the dependencies it knows.

**Decision:** The target graph, plus declared file reads. One selection script maps each changed file to its target and
runs the test targets that reach it. It serves CI and local runs alike. A test reads a repo file only through one
shared test helper, which takes a literal repo path, or a literal folder when the test lists one. The script reads
those declarations.

- A declaration in a support target counts for every test target that depends on it.
- A declared read always wins over any list of files known to reach no test.
- A read of generated files, such as the Ghostty resources, is declared by the inputs that generate them.
- A path in no target, not declared, and not known to reach no test, runs everything.
- A check in `make check` fails when a test builds a repo path any other way.

Facts that bear on building it:

- `Package.swift` calls `fatalError` when `GhosttyKit.xcframework` is absent. `swift package describe` therefore fails
  on the Linux `changes` runner, with or without a Swift toolchain there.
- `scripts/ci-first-try-report.py` parses the manifest in Python with no toolchain, in `package_targets` and
  `reach_of`. A selection could reuse it.
- The `LogStoreTests` run in a process of their own, in package job 1 only. A selection must keep that.
- The two package jobs split by a fixed list of targets. A small selection may leave one job with nothing to run.

**Rationale:** It is the only narrowing option that covers both dependents and reads by path. Recorded coverage per test
class is narrower, but misses changed resources, changed declarations, and code run in a helper process. The pinned
Swift compiler also crashes on a coverage build of the app, at each `isolated deinit`. Running only the changed
target's own tests skips the dependents that a shared module breaks. Running all of them does not meet the goal.

**Decided by:** user, 2026-12-26

**Pending override:** read "that" in "A selection must keep that" as the process of their own, so a planned job runs the
log store classes of its own targets. A one-job subset has no job 1, and putting those targets in job 1 unbalances a
split. Recommended by work-queue run.

### Where the checks that are not tests run

`fmt-check`, `lint`, `check`, `test-ci`, `test-helper-sandbox`, and `swiftpm-offline-check` run inside package job 0
today. A pull request that skips the package jobs would skip them too. `make check` enforces ADR-07 P2 for Janet, and
`make test-helper-sandbox` checks ADR-10 P2.

**Decision:** They split by what they need, and no macOS part is dropped.

- The source scans, the script parse check, and the Linux part of `test-ci` always run in a Linux job.
- The macOS part of `test-ci`, and the scans that must run under macOS's own bash, run on macOS when their inputs
  change.
- `test-helper-sandbox` and `swiftpm-offline-check` run on macOS when their inputs change. The inputs include
  `Helpers/`, the entitlements, the Xcode project, `Support/ghostty-bin`, and each helper's package closure.
- An unknown path makes every macOS check due.
- A due macOS check joins a macOS job that already starts. It gets a job of its own only when none does.
- `fmt-check` moves to Linux only if the formatter there matches the pinned one. Otherwise it is a macOS check whose
  inputs are the Swift files.

**Rationale:** Most of `test-ci` runs only on macOS, and `check-private-webkit.sh` tests a fault of macOS's bash. A
plain move to Linux would lose both without a sign. Always running everything on macOS would start a macOS job for every
build. Input lists for the source scans could be wrong, and on Linux they save no macOS job.

**Decided by:** user, 2026-12-26

### Where the full suite still runs

A subset can miss a failure. Something must still run everything, or a miss stays hidden until a later full run.

**Decision:** Nightly on `main`, and on demand.

- A scheduled run tests `main`'s newest commit, and does nothing when that commit already passed in full.
- Anyone can start the same run by hand, such as after a risky merge.
- The run has a concurrency group of its own, so a push never cancels it.
- Jobs that no runner took are rerun, even after `main` has moved on.
- A full pass is recorded by a check that only a full run writes. The `ci` check goes green on a subset too.
- A push to `main` runs no tests. It still does the work that seeds the caches pull requests read.

**Rationale:** A miss is found within about a day, among that day's merges. The user had ruled out `main` on 2026-12-23,
since a job there that got no runner was never rerun. The `rerun-unstarted` workflow ended that on 2026-12-26. A full
run after each merge is often cancelled: 45 of the last 99 gaps between pushes were under 90 minutes. Back-to-back runs
would compete with pull requests for the 5 runners all day.

**Decided by:** user, 2026-12-26

**Correctness fix:** a full pass also needs a trusted, successful nightly run of the commit. A pull request from a fork
can write a check run named `full-pass` on its head commit, which would count if that commit became `main`'s head.
Traced in `full_pass` in `scripts/ci-nightly.py`, and not run on GitHub. Applied by work-queue run, 2026-12-30.

### What always runs everything

Some changes reach every test, or cannot be placed.

**Decision:** These run everything:

- `Packages/UnitermKit/Package.swift` and `Package.resolved`
- The Ghostty pin, `ThirdParty/ghostty-patches/`, and `scripts/build-ghostty.sh`
- The scripts that run the tests, and the selection script with its data
- The Xcode project and scheme, for the UI tests
- Any path the selection does not recognize

A change to the `Makefile` or `.github/` is compared per kind of test job. The selection expands what the package job
and the UI job really run, at the base and at the head. A difference in one job's part runs every test of that kind. A
shared difference, such as one in a setup action, runs both kinds. No difference adds no tests.

- The expansion uses the `-here` targets. `make -n test-app-shard` shows only the call to the runner script.
- A changed line that the expansion cannot show, such as `SHELL` or an `export`, counts as a difference.

Shared test support targets need no entry. The target graph already reaches their dependents.

**Rationale:** In a replay of 20 merged pull requests that touched these files, 7 changed neither job and 8 changed only
the UI job. Running everything for any such edit keeps the median pull request at 78% of package test time. Forcing no
tests would merge a broken recipe untested.

**Decided by:** user, 2026-12-26

### What a change under `UITests/` runs

**Decision:** The changed classes, and every class that uses a name the changed file declares. The script follows names
through other helpers and through the base class. `UITestWaiting.swift` declares `appears`, which
`UnitermUITestCase.waitForTerminal` calls, so a change to `appears` reaches every class. A file the script cannot
resolve runs every class. The package tests that read a changed file by path run too.

Not every test class is named `<Name>UITests.swift`. `InputRecordingProofTest.swift` is one. The built bundle lists
class names and counts, not the file each class sits in, and the Linux `changes` job has no bundle. So the selection
maps a changed file to its classes from the source, and the UI job then checks those names against the bundle.

**Rationale:** It follows the Test Scope rule in `CLAUDE.md`, which runs the classes that call a helper with known
callers. Running only the changed classes misses the callers of helpers that three class files define.

**Decided by:** user, 2026-12-26

### How a selection maps onto CI jobs

Fewer tests cut the wait only when they also cut the macOS jobs that start. A job that starts with nothing to run
still waits for a runner.

**Decision:** Only the jobs the selection needs start.

- The `changes` job plans how many package and UI jobs to start, from none up to today's 2 and 3, by recorded times.
- `scripts/ci-result.sh` checks each job against that plan.
- The SwiftPM cache lookup moves to a Linux job. A macOS job starts only on a miss.
- `ghostty-offline` starts only when a file its proof key names has changed, or when `main`'s Ghostty cache is gone. The
  nightly run covers a new runner image.
- An early check times whether a small package and UI selection fits one macOS job. When it does, they share one.

**Rationale:** Each job that does not start removes one chance of getting no runner. A Linux job read the macOS SwiftPM
cache by its key on 2026-12-26. A Linux job cannot name the macOS runner image, which the offline proof key holds.

**Decided by:** user, 2026-12-26

**Pending override:** start `ghostty-offline` for a lost Ghostty cache only on a push to `main`. A pull request cannot
save the cache that others read. With its proof already cached, the job starts and ends with nothing to do, which this
decision's own aim argues against. Recommended by work-queue run.

### How a local run uses the selection

**Decision:** `make test-changed` runs the selection, with the same script CI uses. `test-package-changed` and
`test-app-changed` run one kind each.

- By default it covers the uncommitted and untracked files. A named base ref widens it to a range, such as before a
  push. The variable is not `SINCE`, which already names a time.
- The plan prints first. It names the range, says which commits or files are left out, and gives the rule that chose
  each test. `DRY_RUN=1` prints only the plan.
- When the plan holds the full UI suite, it stops until the caller asks for that run by name.
- The Test Scope section of `CLAUDE.md` names these targets in place of choosing tests by hand.

**Rationale:** The `develop` branch is often over 100 commits ahead of the mainline, so comparing with `main` would run
nearly everything. A default that switches to the last commit when the tree is clean would skip a new commit whenever
other edits are left in the tree.

**Decided by:** user, 2026-12-26

### How the push to `main` learns what a pull request ran

**Decision:** Nothing is needed. A push to `main` runs no tests, so it has nothing to skip. The tested-tree check goes
away.

**Decided by:** proposal-reviewer (follows from "Where the full suite still runs"), 2026-12-26

### How UI tests are chosen for a change to app source

A UI test drives the built app through accessibility. It links none of the app's code, so no static analysis ties a
source file to a UI test. This is where the tradeoff lives.

**Decision:** A checked-in map that covers every module, helped by the target graph.

- The map names the UI classes that exercise each app source target, `App/`, and each helper. `WindowKit` lists the
  window features, such as the marker, pane inspector, menu bar, and status bar classes.
- The graph adds the classes of each applet a changed module serves, when it serves only a few.
- A module that nearly every applet uses runs its own classes and a smoke set. The smoke set covers tabs, the pane
  tree, windows, window slots, layout, and the palette, in about 7 minutes.
- An entry names every module its class drives, not only the applet. `BrowserFullscreenUITests` also drives
  `App/BrowserTestHook.swift`, the script host, and the bundled command.
- A check in `make check` fails when a target or a UI class has no entry.
- A pull request that changes the map or the selection script runs everything.
- A miss that the nightly run finds is fixed together with its map entry.

**Rationale:** It gives the same answer in CI and locally, and needs no recorded data. The median source change runs an
estimated 34 of 78 minutes. A map of applet modules alone skips the applet that a support module such as `TableData`
serves, and skips the window features.

Recorded coverage is the narrowest choice in principle. A probe on 2026-12-26 recorded five classes, and showed that it
works. It needed a copy of the source with 15 `isolated deinit` bodies emptied, since the pinned compiler crashes on
them in a coverage build. In a replay, 16 of 26 source pull requests still selected at least four of the five classes.
A recording also misses resources, declarations, and helper processes, and it ages. It is worth another look if it
works on unedited source.

**Decided by:** user, 2026-12-26

### What happens when a full run fails

A subset passed, the work merged, and the full run then failed.

**Decision:** One GitHub issue holds the failure, and pull requests show a warning.

- Once the reruns stop, the run opens or updates one issue. It names the failing tests, the jobs that never ran, and the
  merges since the last full pass.
- Each pull request's CI summary warns while the issue is open, or when the last full pass is older than expected. The
  warning never blocks.
- A later pass clears only the jobs that never ran. A failed test clears with a fix, or with an entry in
  `spec/flaky-tests.md`.
- `CLAUDE.md` says what to do about the warning.

**Rationale:** The record outlives the notice, and no session has to remember to look. A block would not hold, since a
pull request that passed earlier can still merge. It would also stop the fix itself. The project keeps bugs in
`spec/bugs/`, but `main` takes changes only by pull request, so a scheduled run cannot commit a file there.

**Decided by:** user, 2026-12-26

### How an author asks for the full suite

A subset is a guess. An author who doubts it needs a way to run everything on one pull request.

**Decision:** A `ci/full` label. Adding or removing a label starts CI again, and the selection reads the pull request's
current labels. The label holds for later pushes until someone removes it. When the open pull request "Use GetMac on
attempt 5 when GitHub has no free Mac" has not landed the label triggers, this work adds them.

**Rationale:** The required check on that pull request then covers the full suite, on its merge with `main`. A manual
run tests the branch alone, for one commit.

**Decided by:** user, 2026-12-26

### Whether this proposal carries the expedient marker

A `**Tradeoffs:** expedient` line would rank implementation cost above robustness for every option in this proposal.
The settled decision trades test confidence for time. It does not say the mechanism itself may be built cheaply.

- **No marker.** Each mechanism is still chosen as the most robust one that meets the decision.
- **The marker, with a reason.** Options above may then be chosen for being quick to build.

**Decision:** No marker. The proposal standard adds one only when the user asks for it, and the user has not. Each
mechanism is still chosen as the most robust one that meets the settled decisions.

**Decided by:** proposal-reviewer (standard: "Add it only when the user asks for it"), 2026-12-26

## Design Decisions (Open)

None.

## Risks

- **A subset misses a failure, and it lands on `main`** — likelihood: high, impact: medium.
  Accepted: this is the tradeoff the settled decision takes. The nightly run finds a miss within about a day.
- **The nightly run does not finish** — likelihood: medium, impact: medium.
  About a third of macOS jobs got no runner lately. Mitigation: its jobs are rerun even after `main` moves on, a push
  cannot cancel it, and pull requests warn when the last full pass is overdue.
- **A test's read of a file outside its target is missed quietly** — likelihood: medium, impact: high.
  Package tests read repo files by path, and UI tests run package fixtures. Mitigation: a read goes through one shared
  helper that declares it, and `make check` fails on any other way.
- **A map entry is wrong or incomplete** — likelihood: high, impact: medium.
  The check proves only that an entry exists. Mitigation: the nightly run finds the miss, and its fix corrects the
  entry.
- **The selection is wrong in a way nobody sees** — likelihood: medium, impact: high.
  A script that picks too few tests passes quietly. Mitigation: `make test-ci` gains fixture cases for each kind of
  change, an unrecognized path runs everything, and each run logs the tests it chose and why.
- **A pull request changes its own selection** — likelihood: low, impact: high.
  An edit to the map or the script can drop the tests that would catch it. Mitigation: such a change runs everything.
- **The required `ci` check passes on less than it did** — likelihood: high, impact: medium.
  Branch protection reads one check. A green check stops meaning "every test passed". Mitigation: the check's summary
  says which set ran, a full pass has a check of its own, and `scripts/ci-result.sh` fails when a job's result does not
  match the plan.
- **Records built from CI runs mix subset and full runs** — likelihood: high, impact: low.
  `scripts/ui-test-class-times.py` takes any run whose app shards passed, so a subset run would rewrite the times file
  with only its classes. `scripts/ci-waiting-evidence.sh` counts any run with an app job toward the first-try
  measurement. Mitigation: both read only full runs. `scripts/flaky-clean-runs.py` already skips an attempt in which
  the test did not start.
- **Local scoped runs lose their backstop** — likelihood: medium, impact: medium.
  `CLAUDE.md` lets a local check be scoped because "CI runs the full UI suite on every pull request that needs a
  build". That sentence becomes false. Mitigation: the Test Scope section changes with this proposal, and names the
  nightly run as the backstop.

- **The GetMac jobs choose their machine apart** — likelihood: low, impact: medium.
  `scripts/test-ci.sh` requires three identical `runs-on` lines, and this proposal changes which jobs run. Mitigation:
  the three jobs that could use GetMac stay three, and that check stays. Amended 2026-12-30; see Decision Log.

No decision here is a one-way door. Reverting the change detection restores full runs on every pull request.

## Milestones

### M1: Test-only changes run only what they touch

**Status:** DONE

One selection script serves CI and local runs. The nightly run ships with it, so no subset ships without a backstop.

- A pull request that changes only package tests runs no UI job, unless a UI test uses a changed file
- A change to one UI test class runs that class and every class that uses a name its file declares
- A change to `appears` in `UITestWaiting.swift` runs every UI class
- A name that a pull request removes from a helper still selects the classes that used it
- A change to a class file whose names no other file can use runs that class alone
- A test that reads a repo file does so through the shared helper, and `make check` fails on any other way
- A change to `InputRecordingProofTest.swift` runs its class
- A change to `Tests/ExecTestSupport/Fixtures/driver.pl` runs the UI classes that run it
- A change to `UITests/TextViewerUITests.swift` runs the package test that reads it
- A change to a test support target the app links runs the UI suite
- A path the selection does not recognize runs everything, and so does a change to the selection itself
- A `Makefile` edit that changes neither test job adds no tests, and one that changes only the UI job adds only UI tests
- A change to `SHELL`, an `export`, or the top-level `env` of `ci.yml` counts as a difference
- A selection that names a test the bundle lacks fails
- No macOS job starts without work, and `scripts/ci-result.sh` fails when a job's result does not match the plan
- The SwiftPM lookup on Linux uses the macOS runner's architecture in its key, and a miss starts the macOS job
- A push still rebuilds `main`'s Ghostty cache when GitHub has evicted it, and runs no tests
- The time of one macOS job that runs one applet's package tests and UI classes together is recorded in the As built
  block, and such selections share a job when it fits the UI job's test step limit
- The source scans run on Linux for every pull request, and each macOS check runs when its inputs change
- A project edit that drops a helper's entitlement runs `make test-helper-sandbox`
- A change to a macOS check's recipe, script, or test files runs that check, such as an edit to a helper sandbox test
- The nightly run tests the newest commit of `main`, skips one that already passed in full, and survives a later push
- Someone can start the nightly run by hand
- A full pass writes a check that a subset run never writes
- The nightly run reruns each job no runner took, also beside a failed job, and leaves the failed job alone
- A failed full run opens or updates one issue after its reruns stop, and pull requests show the warning
- Whoever lands the fix, or the flaky-test entry, closes the issue, and the warning then stops
- No overdue warning shows while `main`'s newest commit has a full pass
- A full run of a pull request never counts as `main`'s last full pass
- The `ci/full` label runs everything, and holds across a later push
- `make test-changed` prints its range, what it leaves out, and the rule behind each test, and then runs them
- `make test-changed` stops before the full UI suite until the caller asks for it by name
- Locally and in CI, the same changed files select the same tests
- `make test-ci` has a fixture case for each kind of change in the Motivation table
- The recorded class times and the first-try measurement read only full runs
- The Test Scope section of `CLAUDE.md` and the README describe what CI and local runs select

**As built:**

- One script chooses the tests, the macOS checks, and the jobs, for CI and for `make test-changed` alike. `make
  test-ci` runs each selection case both ways, on a copy of the tree, and fails when the two answers differ.
- It replaced the two earlier checks of what a change needs. The tested-tree check is gone with its fixtures.
- Of the package's own code, only a change under its test folders narrows package tests. A source change runs every
  package test until the next milestone. Declared reads and `Makefile` or `.github` changes narrow too.
- A test support target whose code runs as the test bundle loads reaches every test target, so a change to it runs
  every package test. A change to the smoke tests alone runs the inspector's tests, which build them.
- The README no longer tells a reader to run the full `make test-app` and `make test-package` before calling the work
  done. That contradicted the Test Scope section of `CLAUDE.md`, which runs what a change reaches, and the targets that
  choose it now exist.
- There are two read helpers, one for the package tests and one for the UI tests, since the UI test bundle links no
  package product.
- The `full-pass` job's condition names a status function, so a job skipped inside the called workflow cannot skip it.
  Nothing here can run it.
- A name in a changed UI test file counts only when another file could use it. A test class's own members and private
  names do not.
- A subset is one package job, or two when it holds more than half of the test targets. No package test times are
  recorded yet, so package jobs are not planned by time.
- Test jobs of a run that is not full carry "subset" in their names. The class times, the first-try measurement, and
  the waiting-evidence count read that.
- One-job time, a stand-in: 291 seconds in the local test VM for one applet's package tests and UI classes
  together, the data viewer's, from empty build folders and a warm Ghostty cache. That includes the VM's start. The UI
  tests took 84 of them. The same selection with warm build folders took 176 seconds. A CI runner is slower, and the
  sharing rule reads a recorded time that its figure replaces.
- `lint` no longer runs the format check, so the script parse check can run on Linux. The private WebKit and path name
  scans run on macOS as checks when they change, since their fixtures use macOS's bash.
- Left to the user, since GitHub runs `schedule` and `workflow_run` only from the default branch and the run does not
  write to GitHub:
  - The nightly schedule fires, and a push does not cancel the run.
  - The token permissions hold for writing the issue and for the `full-pass` check.
  - The `ci/full` label exists, and adding it restarts CI.
  - A job no runner took is rerun beside a failed job, one at a time, and its message is found on the attempt that
    first listed it.
  - No macOS job starts without work, and the Linux lookups hit the caches the macOS jobs save.
  - A push to `main` rebuilds an evicted Ghostty cache.
  - The one-job time on a real runner.
  - `make lint check test-ci` passes on an Ubuntu runner. It was never run on one, since only macOS was available
    here.

### M2: Package tests follow what a change can reach

**Status:** DONE

- The share of package test seconds the median pull request would skip is recorded in the As built block before anything
  else is built
- A change inside one module runs that module's tests and the tests of every target that depends on it
- Package test times are recorded, a command refreshes them, and a target with no time is still planned for
- A change to a file that a test reads by path runs that test, also when a support target holds the read
- A change to a file in no target, with no declared reader, runs every package test
- The `LogStoreTests` classes the selection reaches still run in a process of their own, and that step passes when
  the selection reaches none
- A selection that includes `BrowserInspectorTests` still skips `BrowserInspectorSmokeTests`, as CI does today
- A `make test-ci` case on macOS fails when the selection's view of the graph differs from `Package.swift`

**As built:**

- Measured on 2026-12-30, before the selection changed, over the last 70 pull requests merged into `main`, #268 to #342,
  merged 2026-12-18 to 2026-12-30. The target graph and the declared reads are those at the commit "Select the tests a
  change can reach, in CI and in make test-changed". Test times come from the CI run 52650165592 of #342, which recorded
  44.5 minutes of package tests. The replay's total of 45.3 minutes adds an estimate for one target that run did not
  have. A file the tree no longer knows counts as unrecognized.
- 59 of the 70 needed a build. A list of files cannot say which jobs a `Makefile` or workflow edit reaches, so there are
  two bounds:

  | A `Makefile` or workflow change | Median share of package test seconds skipped, over the 59 | Over all 70 | Run every package test | Run none |
  |---|---|---|---|---|
  | forces every package test | 0% | 0% | 38 | 6 |
  | forces none | 0% | 15% | 34 | 8 |

- Source outside the package, such as `App/`, forces every package test in 16 of the 59, and is the only cause in 3 of
  them under the first bound and 4 under the second.
- The figure does not compare with the first-try reports' 0%, which counts every script, the `Makefile`, and `.github/`
  as build-wide and reads no declared file. The 2026-12-26 replay above found 78% and 27% of package test time run.
- A source change now runs its module's test targets and those of every target that depends on it. It still runs every
  UI class. A source file in no target runs only the package tests that declare it, and every package test when none
  does. So does a module that no test target depends on.
- A change that reaches every test target counts as a full package run, on the two jobs a full run has.
- Target times come from the same CI run, and a command refreshes them. A target with none counts as the mean. A subset
  takes a second package job past 1200 seconds of recorded time. A shared package and UI job now counts its targets'
  recorded time against the step limit.
- Each selected run takes the log store classes of its own targets in a process of their own, and runs no second
  process when it reaches none. A subset of two package jobs puts every reached target that holds such a class in job 1,
  so only job 1 runs them. The longer job can then take about two minutes more of recorded time than an even split. A
  subset of one job runs them in that job, which is job 0.
- CI lists a pull request's changes as what its merge commit adds to its first parent, which is the tree the jobs test.
  It also reads the old `Makefile` and workflows from that parent. A list taken from the branch point missed a file that
  `main` had since moved, and counted `main`'s own `Makefile` edits. A local run reads both its changes and its tree
  from the branch, so it needs no such care, though it does not test a merge with `main`.
- A change to the manifest makes `make test-ci` due, so the comparison with SwiftPM's view of the graph runs on the
  pull request that could break it. The comparison found one difference: the selection read the binary target's folder
  wrongly. That is fixed.
- The selection sees a program that a test launches only through the test target's declared dependencies. `make check`
  fails when a target names such a program, or uses a support target's launcher for one, without depending on it. It
  does not see a name built at run time.
- A pull request with a source change now carries "subset" in its job names, though every UI shard runs. So the class
  times, the first-try report, and the waiting-evidence count no longer read such runs. The next first-try measurement
  should expect that.

### M3: A source change runs a subset of UI tests

**Status:** DONE

- `make check` fails when an app source target, a helper, or a UI class has no entry in the map
- A change to `TableData` runs `DataViewerUITests`
- A change to `WindowKit` runs the window feature classes and the smoke set
- A change to `App/BrowserTestHook.swift` runs `BrowserFullscreenUITests`
- A change to a repo file that a UI test reads by path runs that class, such as `webkit-compatibility.json` or
  `examples/presenter/presenter.janet`
- A full run that fails after a subset passed names the merges it covers

**As built:**

- The map has an entry for each source target the app links, each file or folder under `App/`, and each helper.
  `make check` fails when one of these, or a UI class, has no entry, or when an entry names what is not there. It cannot
  tell that an entry is wrong.
- Measured on 2026-12-30 with `ci-select.py replay --count 70`, over the last 70 pull requests merged into `main`, #268
  to #342, merged 2026-12-18 to 2026-12-30. The target graph, declared reads, and UI test sources are those at the
  commit "Run the package tests a source change can reach, and split jobs by time", read with this milestone's map and
  rule. The class times are those of CI run 52141381105 on 2026-12-27: 52 classes, 91.2 minutes. 59 of the 70 needed a
  build. A list of files cannot say which jobs a `Makefile` or workflow edit reaches, so there are two bounds.

  | Over the 59 that needed a build | A `Makefile` or workflow change forces every UI class | Forces none |
  |---|---|---|
  | Median UI minutes, without the map and with it | 91.2 and 91.2 | 91.2 and 91.2 |
  | Mean UI minutes, without the map and with it | 74.8 and 69.3 | 71.7 and 65.8 |
  | Run the full UI suite, without the map and with it | 48 and 38 | 46 and 34 |
  | Run no UI test, either way | 7 | 9 |
  | Of 33 that change app source, still run the full suite | 23 | 21 |
  | UI minutes of the others: median, and range | 60.4, 18.4 to 91.1 | 61.9, 18.4 to 91.1 |

- The median source change still runs the full UI suite. The estimate under "How UI tests are chosen for a change to app
  source" was 34 of 78 minutes. Where no `Makefile` or workflow edit forces anything, 21 source pull requests run the
  full suite. 18 of them change a file that "What always runs everything" names, such as the manifest, a Ghostty patch,
  the Xcode project, or a test runner script. #273 changes a file the selection does not recognize, #292 changes
  `AppletFixtures`, and in #302 the selected classes add up to every class. Where such an edit does force, it adds #298
  and #324.
- The smoke set's six classes took 8.1 minutes in the same run, where that decision said about 7.
- The smoke set stands in for applet classes only when a module is used by every applet, or all but one, of the ten the
  target graph shows today. That is how "A module that nearly every applet uses" is read. A module that fewer use adds
  each of their entries. A changed module also adds the classes of every helper built from it, with no cutoff, however
  many modules or applets use it. So `KeptFile`, with 4 applets, selects 34 classes and 67 minutes, `HelperHost`, with 5, 30
  classes and 68 minutes, and `AtomicFile`, with 6, 35 classes and 71 minutes.
- By the same class times, a change to `TableData` alone selects 7 classes and 18 minutes. A change to `WindowKit`
  selects 49 of the 52 classes, 91 minutes, which is in effect the whole suite. `App/AppDelegate.swift` selects 45
  classes and 88 minutes.
- The entries were audited once against what each class's code reads: environment keys, accessibility identifiers,
  applet names, scripts, and test hooks. A class that depends on a part only through its behavior, a menu title several
  parts share, or a common word can still be missing from that part's entry.
- A source file the map cannot place runs the full UI suite, and so does an unreadable map, a class the sources lack,
  or a helper import the plan cannot read.
- The nightly issue already listed every commit since the last full pass. It now lists the merged pull requests, says
  when GitHub did not hand over the whole range, and with no full pass yet lists the newest merges of `main`.
- Left to the user: a real failed full run on GitHub names its merges.

### M4: The trade is measured

**Status:** NOT STARTED

The window is the first 14 finished nightly runs and the first 30 merged pull requests that needed a build, after M3.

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
- 2026-12-26: Review start: 4 milestones, 2 settled decisions, 8 risks, no `**Live after:**` lines or row gates, and no
  out-of-scope statements, at the commit "Record what the last 60 CI runs show in the CI selection draft". The user
  asked for a review of every open question.
- 2026-12-26: The user decided that running only the tests a change touches applies to both local runs and CI runs. The
  user also asked that this minimal selection be among the options. Which selection is used stays open. How a local run
  uses it became an open question (addition).
- 2026-12-26: Facts corrected before the review's first round: the runner losses, the target counts, how many tests read
  files by path, and two ADR references. A replay of 70 merged pull requests was added. The reason that ruled out a
  full run on `main` no longer holds in full, since `rerun-unstarted` reruns jobs there. The question stays open.
- 2026-12-26: No expedient marker, by the proposal standard's rule that only the user asks for one.
- 2026-12-26: Package tests are chosen by the target graph plus declared file reads.
- 2026-12-26: The checks that are not tests split by what they need, with every macOS part kept.
- 2026-12-26: The full suite runs nightly on `main` and on demand. This replaces the user's 2026-12-23 ruling against
  `main`, whose reason ended when `rerun-unstarted` began rerunning jobs there. A push to `main` runs no tests.
- 2026-12-26: A `Makefile` or `.github/` change is compared per kind of test job. A `UITests/` change runs the changed
  classes and every class that uses what they declare. CI starts only the jobs a selection needs, and moves the SwiftPM
  lookup to Linux. `make test-changed` runs the selection locally, with its plan shown first.
- 2026-12-26: A push to `main` needs no record of what a pull request ran, since it runs no tests.
- 2026-12-26: UI tests for a source change are chosen by a checked-in map that covers every module, with the target
  graph adding the applets a module serves. A failed full run opens one GitHub issue, and pull requests show a warning
  that does not block (addition). The `ci/full` label asks for the full suite on one pull request (addition).
- 2026-12-26: The risks and milestones were rewritten to match the settled decisions. No milestone was added or dropped.
- 2026-12-26: A whole-proposal critique found no design-level defect. Its findings became milestone checks, and M4
  gained a measurement window. One risk was added, on the open GetMac pull request.
- 2026-12-26: No ADR candidate. Every decision here is about CI and how tests run, not the app's architecture.
- 2026-12-26: The user accepted the proposal.
- 2026-12-26: Scheduled as UTERM-088 M1-M3 and UTERM-088 M4 in queue.md.
- 2026-12-30 (run best guess): Stale facts outside the user's decisions were corrected. The Motivation said: "An open
  pull request, "Use GetMac on attempt 5 when GitHub has no free Mac", would add a paid fallback for pull requests
  only." That change had landed with its label triggers, so this work added none. The risk "An open pull request edits
  the same CI files" (likelihood high, impact low) said the GetMac change "makes `scripts/test-ci.sh` require three
  identical `runs-on` lines, and this proposal changes which jobs exist. Mitigation: whichever lands second updates
  that check." The counts in "How package tests are chosen", 148 targets and 55 test targets, are the user's
  decision's text and were left as written.
- 2026-12-30 (run best guess): M1 narrows package tests only for changes under the package's test folders. Every
  source change runs every package test until M2 records what selection saves.
- 2026-12-30 (run best guess): The nightly run is a workflow of its own that calls the `ci` workflow, so one definition
  holds the jobs. Its jobs no runner took are rerun all at once, or one at a time with `gh run rerun --job` beside a
  failed job, up to 30 attempts. Its `full-pass` job is the record of a full pass. A full pass older than 36 hours is
  overdue. The nightly run's one issue closes by itself only when it holds nothing but jobs that never ran.
- 2026-12-30 (run best guess, override pending): `ghostty-offline` starts on any event when `main`'s Ghostty cache is
  gone, as "How a selection maps onto CI jobs" says. The run recommends starting it for that cause only on a push, and
  records that as a pending override for the user.
- 2026-12-30 (run best guess): `fmt-check` stays on macOS with the Swift files as its inputs, since no matching Linux
  formatter is shown. A due macOS check joins a package job, a UI job, the offline Ghostty job, or the SwiftPM
  preparation job, in that order. It gets a package job of its own only when none of them starts.
- 2026-12-30 (run best guess): The files known to reach no test are `docs/` except `scripting.md`, Markdown under
  `spec/` and at the root, `Support/Branding`, `tart.pin`, `.rumdl.toml`, `.gitignore`, and `.swift-format`. The
  scripts that run no test are listed by name. A declared read wins over both.
- 2026-12-30 (run best guess): A UI selection starts one job for each 1800 seconds of recorded class time, up to three.
- 2026-12-30 (run best guess): After the milestone's review, the plan errs further toward running more. A C or
  Objective-C test support target with a constructor or a `+load` runs every package test. A change to the smoke tests
  runs the inspector's tests. A UI test file that cannot be read, or a changed one that declares what no name stands
  for, runs every UI class. A recipe line that gains or loses a prefix, or a special target that changes whether a
  failure fails, counts as a difference. The nightly run is trusted only when this repository's schedule or a hand
  start ran it from the nightly workflow file.
- 2026-12-30 (run best guess): "Before anything else is built" means only the measuring tools come first. "In package
  job 1 only", a fact under "How package tests are chosen", was first read as the process of their own, so each package
  job ran the log store classes of its own targets. The row's review replaced that build, as the entry on the log store
  classes below records. The measurement places each pull request's file list by the selection's own rule, not the
  first-try report's.
- 2026-12-30 (run best guess): A module that no test target depends on runs every package test, and so does a module
  whose C or Objective-C code runs as the test bundle loads. A UI test's declared read of a file in no target does not
  keep the package tests from running.
- 2026-12-30 (run best guess): A subset takes two package jobs past 1200 seconds of recorded target time, about what
  one half of a full run holds.
- 2026-12-30 (run best guess): The UI test map is keyed by module, in a text file beside the recorded times, and a
  change to it runs everything. An entry lists each class whose tests open the module and read from it. A module that
  every applet uses, or all but one, adds the smoke set in place of their entries. A module that fewer use adds the
  entry of each. Each adds the entries of the helpers built from it. An applet that another applet builds on adds that
  one's entry. `App/` takes one entry per file or folder directly under it.
- 2026-12-30 (run best guess): A source target the app does not link runs the full UI suite, unless a helper built from
  it has an entry. So do `AppletFixtures`, `Support/ghostty-bin`, `Licenses/`, `UITestFixtures/`, and any source file
  the map cannot place. "A target" in "a check in `make check` fails when a target or a UI class has no entry" was read
  as an app source target, as M3's check says.
- 2026-12-30 (run best guess): "The merges since the last full pass" is the list of merged pull requests, not which
  subset each one ran. It holds two-parent commits and squashed pull request subjects, from up to 2000 commits. With no
  full pass yet it holds the newest 30 merges among the newest 300 commits.
- 2026-12-30 (run best guess, override pending): A two-job package subset puts every reached target that holds a log
  store class in job 1, so those classes run in job 1 only, as "How package tests are chosen" says. A one-job subset has
  no job 1, and a second macOS job for them alone would go against "How a selection maps onto CI jobs", so its one job
  runs them in a process of their own. The run recommends reading the decision as the process of their own, and records
  that as a pending override for the user.
- 2026-12-30 (run best guess): CI lists a pull request's changed files from the merge commit's first parent, not from
  the merge base. A checkout that is neither that merge nor the branch runs everything.
- 2026-12-30 (run best guess): The References listed two scripts that M1 removed. The line was: "`scripts/ci-changes.sh`,
  `scripts/ci-tested-tree.sh`, `scripts/ci-result.sh`, `scripts/ci-first-try-report.py`". `scripts/ci-select.py` took
  the place of the first two.
- 2026-12-30 (correctness fix): on "Where the full suite still runs", a full pass also needs a trusted, successful
  nightly run of the commit. A pull request from a fork can write a check run named `full-pass` on its head commit. It
  would count if that commit became `main`'s head by a fast-forward, which GitHub's merge buttons do not do, and the
  nightly run would then skip the commit. This was traced in `full_pass`, and not run on GitHub. The nightly `decide`
  job now reads the workflow's runs, so it holds `actions: read`.

## References

- UTERM-044: Shard CI's UI Tests Across macOS Runners
- ADR-07: Failure isolation
- ADR-10: Sandboxing
- `scripts/ci-select.py`, `scripts/ci-result.sh`, `scripts/ci-first-try-report.py`. Amended 2026-12-30; see Decision
  Log.
- `spec/reports/20261220-ci-first-try-third-measurement.md`
- `spec/reports/20261205-ci-package-job-speed.md`
- [GitHub Actions limits](https://docs.github.com/en/actions/reference/limits)
