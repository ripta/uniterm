# UTERM-088 M1 to M3: CI Runs the Tests a Change Can Reach

<!-- session-report owner: 2bd2b1de-5607-4e2b-8587-27f137ccbeeb -->

Second row of a work-queue run that started on 2026-12-30. UTERM-088 makes a pull request run only the package tests
and UI tests that its changed files can reach, with a nightly full run on `main` as the backstop. The run state is in
[the first row's report](20261230-uterm-092-m1-m3-split-paths-by-bytes.md). M1 is built. None of its workflows has run
on GitHub, since the run never pushes.

## Status

| Milestone | Run status |
|---|---|
| UTERM-088 M1 | DONE |
| UTERM-088 M2 | DONE |
| UTERM-088 M3 | DONE |

The row is serial, in the main checkout on `develop`. It starts from the commit "File the first-try report's misreading
of runs that got no runner". The specs live in this repo, so the code commits are the specs commits. UTERM-088 M4 is a
row of its own and is not in this run, so the proposal stays `accepted` when this row finishes.

## Between the two rows

Three commits landed between the rows. None belongs to a queue row.

- "Move six flaky-test entries to Fixed after their clean CI runs". `make ci-waiting-evidence` on 2026-12-30 showed six
  entries past their target of clean runs, with no run that broke a streak. Each log GitHub would not serve under them
  was a job cancelled with no runner and no steps, read from the cached job records.
- "Record the fourth first-try measurement, and move the check's start". The check had fired at 61 of 50 pull request
  runs. The result is in [the fourth measurement](20261230-ci-first-try-fourth-measurement.md): 41 of 47 first tries
  failed, and 30 of the 41 lost a job that no runner took, with no job that ran and failed.
- "File the first-try report's misreading of runs that got no runner". Four defects in
  `scripts/ci-first-try-report.py`, found while sorting the runs. They are filed and not fixed. This row changes that
  script too.

## How checks run

The machine has no Xcode, only the command line tools. Package tests, UI tests, `make fmt-check`, and
`make test-helper-sandbox` run in the Tart VM, through `scripts/run-ui-tests-in-vm.sh` or the UI `make` targets. Host
`make` runs with Homebrew's bash first on `PATH`: `env PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin make
<target>`. The project's Test Scope rule in `CLAUDE.md` sets each milestone's scope.

## Checks left to the user

The run never pushes, and GitHub runs `schedule` and `workflow_run` only from the default branch. So these cannot be
proven here. Each is named in its milestone's As built block.

1. The schedule fires, and a push does not cancel the nightly run.
2. The token permissions hold: writing the issue and the full-pass check.
3. The `ci/full` label exists on GitHub and restarts CI. Creating the label writes to GitHub, so the run does not.
4. Jobs no runner took are rerun beside a failed job.
5. No macOS job starts without work, and the Linux SwiftPM lookup hits the macOS cache.
6. A push to `main` rebuilds an evicted Ghostty cache.
7. The one-job time on a real runner. The run records the VM's time as a stand-in.
8. For M3: a real failed full run names its merges.
9. `make lint check test-ci` on Ubuntu. CI's new `checks` job runs it there, and it has only run on macOS.
10. The `full-pass` job runs after a full run whose inner jobs were partly skipped.

## Best guesses made in the plan

Each one is the plan's, approved with it.

1. M1 selects package tests by target only for changes under `Tests/`. A source change runs every package test until
   M2. It rests on M1's title and on M2's "before anything else is built". If wrong, M1 also narrows source changes.
2. The nightly run is a workflow file of its own. It rests on "Where the full suite still runs": a concurrency group of
   its own, and a check only a full run writes. If wrong, it is a schedule inside `ci.yml` with its own group.
3. Reruns beside a failed job go one job at a time, with `gh run rerun --job`, since `--failed` would rerun the failed
   job too.
4. `fmt-check` stays on macOS, with the Swift files as its inputs. The formatter comes with the pinned Xcode, and no
   matching Linux toolchain is shown. It rests on "Where the checks that are not tests run".
5. The files known to reach no test start as a short list: `docs/` except `scripting.md`, `Support/Branding`,
   `tart.pin`, `.rumdl.toml`, and `.gitignore`. A declared read always wins over it.
6. Job names keep their `package` and `app` prefixes, a shared job included, since four scripts match on them.
7. The proposal's stale facts are corrected by amendment: the GetMac change has landed with its label triggers, and the
   counts are 150 targets and 52 UI classes.

## The two pending overrides, both ruled on

The run recorded two pending overrides against decisions of 2026-12-26. Both were ruled on when the run ended, on
2026-12-30, and each ruling took the recommendation. "The rulings" near the end says what was then built. The
sections below describe the code as each milestone and review left it, before the rulings.

- "How a selection maps onto CI jobs" started `ghostty-offline` "when `main`'s Ghostty cache is gone", on any event.
  It now starts for that cause only on a push to `main`, since a pull request cannot save the cache that others read.
- "How package tests are chosen" ran the log store tests "in package job 1 only". They now run in a process of their
  own, in whichever planned job holds their target.

## Milestones

### UTERM-088 M1: test-only changes run only what they touch

Commit, by subject: "Select the tests a change can reach, in CI and in make test-changed".

**What it built.**

- `scripts/ci-select.py` chooses the package tests, the UI classes, the macOS checks, and the jobs, for CI and for
  `make test-changed` alike. `scripts/swiftsrc.py` holds its reading of Swift.
- Tests read repo files through `RepoFile`. There are two copies, a package test support target and
  `UITests/RepoFiles.swift`, since the UI test bundle links no package product. `scripts/check-repo-reads.py` runs in
  `make check` and fails on any other way to a repo path.
- `.github/workflows/ci.yml` has a planning `changes` job, a Linux `checks` job, and planned `package` and `app`
  matrices. A new `nightly.yml` calls it for a full run of `main`. `scripts/ci-nightly.py` decides whether to run,
  keeps the one issue, and writes the warning on pull requests.
- `make test-changed`, `test-package-changed`, and `test-app-changed`. The host selects and the VM runs.
- The class times, the first-try report, the waiting evidence, and the flaky counter read only full runs.
- `scripts/ci-changes.sh` and `scripts/ci-tested-tree.sh` are gone. `lint` no longer runs `fmt-check`, and
  `ci-package-job` replaces `ci-package-shard`.
- `CLAUDE.md` "Test Scope" and the README describe the selection.

**Scope and checks.** The scope was the plan's, and the changed files stayed inside the paths it assumed. Every check
passed.

| Check | Where | Result |
|---|---|---|
| `make lint check test-ci` | host | exit 0, 453 passing cases on the final tree |
| `make test-changed DRY_RUN=1` | host | plans everything, since the manifest changed |
| `test-ci`, `fmt-check`, and `lint` | VM | exit 0, 453 passing cases on the final tree |
| `test-package` | VM | 9416 tests, 50 skipped, 0 failures, and the log store tests passed |
| `ci-package-job` with its due checks, and `test-helper-sandbox` | VM | pass |
| `make test-app-select` for `CanvasUITests`, `ExecPaneUITests`, `MapViewerUITests`, `BrowserRemoteUITests`, `PresentationUITests`, `CommandPaletteUITests` | VM | 93 tests, 0 failures |
| A real `make test-changed`, on a scratch copy with a data viewer test and a UI class edited | host and VM | pass, with 20 UI tests |
| `proposals.py check` | host | on UTERM-088, only the pending override above |

Three runs are older than the final tree. The full package run came before `Package.swift` lost two repeated
dependency names, after which two `WindowKitTests` classes ran. The package and UI runs came before the review fixes,
which changed no Swift file and not the manifest.

**Crash reports.** The package run left helper crashes in the VM from `ImageDecoderHelper`, `DocumentDecoderHelper`,
and `ListConverterHelper`. One stack that was read shows the deliberate fault injection. Each `test-ci` run, on the
host and in the VM, leaves `xctest-*.ips` reports from the watchdog fixtures, which abort stand-in processes named
`xctest`. None names uniterm or `testmanagerd`, and no `ExcUserFault_xctest` report appeared. The UI runs printed "The
UI run opened no session outside the build, in 108 endpoint request(s)."

**How each M1 check is proven.** A `test-ci` fixture case proves each selection check, the Makefile and `env`
comparisons, the job plan and the result gate, the SwiftPM key and miss, the nightly's decide step, its reruns, the
issue and the warning, the `ci/full` label, the `make test-changed` output and its stop, and the full-runs-only
reports. The `check-repo-reads` self-test and the VM runs of the migrated tests prove the read helper. The checks left
to the user are listed above, and M1's As built block names each.

**Best guesses.** The plan's seven were followed. The work added these:

1. A C or Objective-C target under `Tests/` with a constructor or a `+load` runs every package test. Today that is
   `TestProcessGuard` and `TestWindowAnimations`. The graph shows only the one test target that names them.
2. A change only to the smoke tests runs `BrowserInspectorTests`, which builds the test bundle.
3. When the UI test sources cannot be read, or a changed file holds a declaration the reader cannot name, every UI
   class runs.
4. Reruns use `gh run rerun --failed` when nothing failed beside them, and `--job` otherwise, up to 30 attempts. When
   the limit runs out, the issue says to start `nightly` by hand.
5. A run that is not full adds `subset` to its job names, and a shared job is named like `app (0, package, subset)`.
   The reports take a run with no `subset` for a full run. Runs from before this change carry none, and were full.
6. A subset takes two package jobs only when it holds more than half of the test targets. M1 has no package times, so
   the user's "by recorded times" is not met for package jobs until M2.
7. One UI job per 1800 seconds of class time, up to three. A package and UI selection share a job with at most 3
   package targets.
8. The one-job stand-in is 291 seconds in the VM, and 176 seconds warm. A CI runner will be slower.
9. A full pass is overdue after 36 hours. The issue closes itself only when it holds nothing but jobs that never ran.
10. A nightly run is trusted only when its event is `schedule` or `workflow_dispatch`, its head repository is this one,
    and its path is `nightly.yml`.
11. The files known to reach no test also hold `.swift-format`, which only makes `fmt-check` due.
12. `FULL_UI=1` asks for the full UI suite by name. `make test-changed` lists the macOS checks and does not run them.
13. Labels are read from the API, and when that fails everything runs.

**Deviations.**

- The proposal's Motivation and its risk about the GetMac pull request were amended, each with its marker and a
  Decision Log entry that quotes the old text. That change has landed with its label triggers.
- The counts "148 targets, 55 test targets" sit inside a user's decision, so they stand, with a note in the log. The
  tree has 153 targets, 56 test targets, and 52 UI classes.
- The review used two reviewers, one for the workflows and one for the selection and the tests, where the run's
  procedure names one. None of the workflows can run before it is pushed, so reading them was the main check.

**Review.** Neither half was clean. Every finding is fixed, each with a case that fails without its fix unless noted.

- Security: a pull request from a fork could reach `issues: write`. `workflow_run` matches a workflow by name, and the
  report trusted any run named `nightly` on a branch named `main`. Such a run could rewrite the issue or supply a full
  pass. Best guess 10 is the fix, and `issues: write` moved to a job of its own behind the same test. Job names are no
  longer built into a `--jq` filter. The reviewer confirmed this on the code path, not on GitHub. The first untrusted
  case fails with the guard disabled. The later cases in that block were not run under that mutation.
- Selection, confirmed by the reviewer's runs: the two bundle-wide support targets ran only `WindowKitTests`; a
  smoke-test change built nothing; an unreadable UI test file dropped the UI classes of a declared read; six Swift
  forms resolved to no name; a recipe line that ignores errors, or `.IGNORE`, selected no test; and a range git could
  not list read as nothing to run.
- The repo-read check allowed six other ways to a repo path, a real read behind the default-argument form among them.
  All six are refused now, and the tree passes unchanged.
- Reports: the waiting evidence counted a run with no UI job as a full UI run; `make ui-test-times` refused every
  nightly run; and the stall watch saw no full run of `main`.
- The nightly: a passing run rewrote the issue as a failure and erased its merges; a failed decide step printed that a
  commit was skipped; and a refused rerun went unreported. The `full-pass` job's condition gained `!cancelled()`, since
  a skipped job inside the called workflow might have skipped it. Whether it would have is not established.
- Two user decisions were not honored as written, and both are now. A due macOS check with no test job runs in the
  `swiftpm` job when that job starts. `ghostty-offline` starts on any event when `main`'s cache is gone, with the
  pending override above.
- Docs: `CLAUDE.md` told a reader to run `make test-changed` for a source fix, which plans the full UI suite and stops.
  It now says to pick the UI classes by what the diff touches until the UI map lands. Sentences that were true only
  once the work is on `main` are worded to hold before and after.
- `adr-impact` reported no conflict. The Janet isolation check and the static sandbox check run in the `checks` job on
  every change. Its three hardening notes are applied: every import form counts toward a helper's closure, a deleted
  sandbox test makes the sandbox check due, and `test-ci` asserts that CI runs `make check`.
- Not acted on: CI reads files from a pull request's merge commit and lists its changes from the merge base to the
  head. The reviewer called it a minor edge, and it stays for the row review.

**Bugs found.**

- Fixed, in the milestone's commit: `WindowKitTests` named `HelperHost` and `ImageViewerModel` twice in
  `Package.swift`, so SwiftPM warned on every build. It shares a hunk with the new `RepoFiles` dependency.
- Not filed: `scripts/check-log-store-tests.sh` pipes into `grep -q` under `pipefail`. Its input is a few lines, and
  no way to reach the race was found.

### UTERM-088 M2: package tests follow what a change can reach

Commit, by subject: "Run the package tests a source change can reach, and split jobs by time".

**The measurement, taken first.** `python3 scripts/ci-select.py replay --count 70`, run on 2026-12-30 with the
sandbox off, since it reads GitHub. It covers the last 70 pull requests merged into `main`, #268 to #342, merged
2026-12-18 to 2026-12-30. The graph and the declared reads are those of the commit "Select the tests a change can
reach, in CI and in make test-changed". The times come from CI run 52650165592, which recorded 44.5 minutes of package
tests. The replay's total of 45.3 minutes adds an estimate for `PathNamesTests`, which that run did not have. 59 of
the 70 needed a build. A file list cannot say what a `Makefile` or workflow edit reaches, so there are two bounds.

| A `Makefile` or workflow change | Median skipped, over the 59 | Over all 70 | Run every package test | Run none |
|---|---|---|---|---|
| forces every package test | 0% | 0% | 38 | 6 |
| forces none | 0% | 15% | 34 | 8 |

- The median pull request skips no package test time. The reviewer ran the replay again and got the same figures.
- Source outside the package forces every package test in 16 of the 59, and is the only cause in 3 or 4. The
  test-running scripts force it in 15, alone in 7. The manifest or the pins force it in 11, alone in 1.
- The figure does not compare with the first-try reports' 0%, which use an older and wider rule over another set of
  pull requests.

**What it built.**

- A package source change runs its module's test targets and those of every dependent, plus each declared reader. It
  still runs every UI class.
- Subset package jobs split by recorded time, with a second job past 1200 seconds. A shared package and UI job counts
  the targets' recorded seconds.
- `scripts/package-test-times.py` and `scripts/package-test-times.txt`, refreshed with
  `make package-test-times RUN=<id>`.
- `test-package-planned` finds the log store targets itself and runs only their classes in a process of their own.
  `PACKAGE_LOG_STORE` and the matrix's `log_store` field are gone.
- `ci-select.py replay`, and `ci-select.py graph --check`, which fails when the script's view of the package graph
  differs from `swift package dump-package`. A `Package.swift` change makes `test-ci` due, so the comparison runs on
  the pull request that breaks it.
- `scripts/check-helper-launches.py` in `make check`. A test target that starts a built helper must depend on it.

**Scope and checks.** The scope was the plan's. Two files fell outside the paths it assumed:
`scripts/ci-first-try-report.py`, for a fix to the graph parser, and the new `scripts/check-helper-launches.py`. Both
are covered by `make check` and `make test-ci`, so nothing widened. Every check passed.

| Check | Where | Result |
|---|---|---|
| `make lint check test-ci` | host | exit 0, 479 passing cases on the final tree |
| `test-ci`, `fmt-check`, and `lint` | VM | exit 0, 479 passing cases on the final tree |
| `make test-package-changed`, one file changed in `Tests/BrowserModelTests` | VM | 227 tests, then `HSTSFileLogStoreTests` alone with 2 tests, 0 failures |
| `make test-package-changed`, one file changed in `Tests/ThemeTests` | VM | 11 tests, and "No log store tests in the selected targets." |
| `make test-package-changed`, one file changed in `Tests/BrowserInspectorTests` | VM | 226 tests, 0 failures, the smoke tests skipped |
| `proposals.py check` | host | on UTERM-088, only the pending override |

Each package run was on a committed scratch copy with one file differing, and printed a plan that named only that
target. The inspector run changed a test file, not a file under `Sources/BrowserInspector`, since any Swift edit there
moves the adapter's source digest and fails its digest test. The three package runs came before the review fixes,
which changed no test recipe and no Swift file.

**Crash reports.** Each `test-ci` run leaves `xctest-*.ips` reports from the watchdog fixtures. The package runs left
none, and no `ExcUserFault_xctest` report appeared. The host also holds
`unitermkit-manifest-2026-12-30-085853.ips`: a process named `unitermkit-manifest`, ended by `EXC_BREAKPOINT` with
`SIGTRAP`, with no `XCTAutomationSupport` among its images. That is a compiled `Package.swift` that reached its
`fatalError`, which it calls when `GhosttyKit.xcframework` is absent, as it is on this host. Which command ran it at
08:58 was not established. It does not count against a UI run.

**Red before green.** Seen failing first: the times parser, the one-module selection, the split by time, the manifest
making `test-ci` due, and the graph comparison under the old parser. The replay fixture and three recipe cases were
not. After the review, each was broken on purpose once and failed: three changes to the replay's arithmetic, a second
run that filtered every log store class, a recipe that always ran the second run, and a planned run without the smoke
skip.

**Best guesses.**

1. Only the measuring tools came before the figure.
2. A file in no target, with no declared reader, runs every package test, as the user's decision says. So source under
   `App/` does.
3. A module that no test reaches runs every package test. Today that is `EasyListTool`.
4. A module whose C or Objective-C code runs when the bundle loads runs every package test. No source module has such
   code today.
5. A UI test's declared read of a file in no target does not stop the package tests from running.
6. The decision's fact "in package job 1 only" is read as the process of their own. A split subset runs each job's own
   log store classes. This sits inside a user's decision, so it is listed for the user's ruling at the end of the run.
7. The second package job starts past 1200 seconds, about what the larger full half holds.
8. A selection that reaches every target counts as a full package run, in the two fixed halves.
9. Package times come from a CI run's logs, since the plan sizes CI jobs.

**Deviations.** No decision's text changed, and no pending override was added. M1's cases that asserted a source
change runs every package test, the split by a count of targets, and the log store flag were replaced by M2's.

**Review.** No changed path selects too few package tests in the tree as it is. Three findings, all fixed:

- Three places said a file in no target with no reader runs every package test. The README and the `Makefile` fit
  that and do not. They now say "a source file in no target".
- The replay case counted its expected share over the real manifest, so any new test target would have failed it. It
  now runs on a fixture manifest.
- As built gave the timing run as 45.3 minutes. It recorded 44.5.

Two notes were applied. The helper check above answers the note, raised by the reviewer and by `adr-impact`, that a
test target which starts a helper it does not declare would be skipped when the helper changes. It cannot see a name
built at run time. As built also says that a pull request with a source change now carries `subset` in its job names
although every UI shard runs, so the class times, the first-try report, and the waiting-evidence count skip such runs.
`adr-impact` reported no conflict, and found no way for a pull request to merge a break of an ADR principle that only
the nightly run would catch.

**Bugs found.**

- Fixed, in the milestone's commit: the graph parser read `GhosttyKit`'s folder as `Sources/GhosttyKit`, since its
  `path:` is a constant. No selection was wrong, since nothing under that folder is tracked. The graph comparison is
  its regression test, and fails without the fix.
- Noted, not a bug: `.cg.yaml` is unrecognized, so a change to it runs everything.

### UTERM-088 M3: a source change runs a subset of UI tests

Commit, by subject: "Choose a source change's UI classes from a checked-in map".

**The measurement.** `python3 -B scripts/ci-select.py replay --count 70`, run on 2026-12-30 with the sandbox off. It
covers the same pull requests as M2's: #268 to #342, 59 of which needed a build. The graph, the declared reads, and
the UI test sources are those of the commit "Run the package tests a source change can reach, and split jobs by time",
with this milestone's map and rule. Class times come from CI run 52141381105 of 2026-12-27: 52 classes, 91.2 minutes.

| Over the 59 that needed a build | A `Makefile` or workflow change forces every UI class | Forces none |
|---|---|---|
| Median UI minutes, without the map and with it | 91.2 and 91.2 | 91.2 and 91.2 |
| Mean UI minutes, without and with | 74.8 and 69.3 | 71.7 and 65.8 |
| Run the full suite, without and with | 48 and 38 | 46 and 34 |
| Run no UI test, either way | 7 | 9 |
| Source pull requests, of 33, still on the full suite | 23 | 21 |
| The other source pull requests: median minutes, and range | 60.4, 18.4 to 91.1 | 61.9, 18.4 to 91.1 |

- The median source change still runs the full UI suite. The proposal estimated 34 of 78 minutes.
- The mean falls about 6 minutes per build, which is 8%.
- Of the 21 source pull requests still on the full suite in the second bound, 18 change a file that always runs
  everything, #273 changes `.cg.yaml`, #292 changes `AppletFixtures`, and #302 reaches every class as a union. The
  first bound adds #298 and #324, each forced by a `Makefile` or workflow edit.
- The smoke set is the six classes the proposal names. It takes 8.1 minutes of recorded time, against "about 7".

**What it built.**

- `scripts/ui-test-map.txt`, keyed by package target, by file or folder under `App/`, and by helper folder, with the
  groups `@smoke`, `@script`, and `@declared`.
- A source change takes its UI classes from its own entry, plus the entry of each applet the module serves, plus the
  entry of each helper built from it. A module that every applet uses, or every applet but one, takes the smoke set in
  place of the applets' entries. Anything the script cannot place runs the full suite, and so does a change to the map.
- `scripts/check-ui-test-map.py` in `make check`. It fails when an app source target, an `App/` file, a helper, or a
  UI class has no entry, and when an entry names something that no longer exists.
- The nightly issue lists merged pull requests, pages the comparison, says when the list is cut, and with no full pass
  lists the newest 30 merges among the newest 300 commits.
- `ci-select.py replay` prints UI minutes. `CLAUDE.md` "Test Scope" and the README describe the rule.

**How large the selections are.** The review's map fixes pushed several entries to nearly the whole suite.

| Change | Classes, of 52 | Minutes, of 91.2 |
|---|---|---|
| `WindowKit` | 49 | 90.9 |
| `App/AppDelegate.swift` | 45 | 87.8 |
| `Preferences` | 41 | 85.1 |
| `AtomicFile`, which 6 applets use | 35 | 70.5 |
| `HelperHost`, which 5 applets use | 30 | 68.3 |
| `KeptFile`, which 4 applets use | 34 | 67.1 |
| `TableData` | 7 | 18.0 |

**Scope and checks.** The scope was the plan's, and the changed files stayed inside the paths it assumed. Every check
passed.

| Check | Where | Result |
|---|---|---|
| `make lint check test-ci` | host | exit 0, 518 passing cases on the final tree |
| `test-ci`, `fmt-check`, and `lint` | VM | exit 0, 518 passing cases on the final tree |
| `make test-app-changed`, on a committed scratch copy with one `TableData` file changed | VM | exit 0, 138 tests, 0 failures, 759 seconds, on the final tree |
| `proposals.py check` | host | on UTERM-088, the pending override and the queue row's move |

The UI run planned 7 classes: `CommandPaletteUITests`, `DataViewerUITests`, `FileExplorerUITests`, `FileOpenUITests`,
`ImageViewerUITests`, `ScreenshotReviewUITests`, and `TextViewerUITests`. It printed "The UI run opened no session
outside the build, in 152 endpoint request(s)." and left no crash report. The VM's `test-ci` run left three
`xctest-*.ips` reports from the watchdog fixtures.

**Red before green.** The new selection cases failed on the script before the change, apart from those where the old
script already ran everything. Each of those was seen failing under a mutation: unplaced source runs no UI class, the
map counts as a script that runs no test, and declared UI reads are ignored. The cutoff's cases fail under the earlier
cutoff of three. The nightly cases, the marker cases among them, failed on the script before each fix.

**The map audit.** The review found classes that are the only UI tests of a behavior and were not selected when its
module changed. So every class was checked by a one-off script, which is not committed. For each of the 52 classes it
followed the declarations the class reaches, and collected the `UNITERM_*` keys it sets and the source files that read
them, the string literals it queries and the files that declare them, and the applets, scripts, drivers, hooks, saved
layouts, and settings it uses. That gave 1248 pairs of a class and an owning part.

- 485 were already selected, and 558 are after the additions, which came to 106 class listings.
- 690 were judged not evidence: 483 rest on one common word, mostly JSON vocabulary and shared titles; 70 on a common
  word plus the identifiers every pane has; 59 on those identifiers alone; 27 on a literal that four or more parts
  declare; and 51 were read one by one.
- The word filter is a judgment. A class could still hide behind a common word, or behind behavior alone.

**Best guesses.**

1. The map is keyed by module, in a text file beside the times files.
2. "Drives" is read widely: a class is listed under a module when its tests open it and read from it. The proposal's
   own `BrowserFullscreenUITests` example forces that reading. When evidence is thin, the class is listed.
3. "Nearly every applet" means every applet, or every applet but one, counted from the graph. The decision says "only
   a few" and "nearly every", and leaves the middle open. The first build used a cutoff of three, which gave the smoke
   set to modules that 4 to 6 of 10 applets use. If this is wrong in the other direction, those modules run fewer
   classes.
4. A changed module adds the entry of every helper built from it, with no cutoff. The proposal names applets only.
   This is the costly rule: a small shared module such as `PathNames` selects most of the suite through the command
   line tool's script classes. Limiting it to modules that few applets use would shrink those selections.
5. An applet that another applet builds on adds that applet's entry.
6. `App/` takes one entry for each file or folder directly under it.
7. A source target the app does not link keeps the full UI suite unless a helper's entry covers it. The lookahead had
   guessed it could run no UI class, which would have run less than before on a guess.
8. `AppletFixtures`, `Support/ghostty-bin`, `Licenses/`, and `UITestFixtures/` keep the full suite.
9. An unreadable map, a class the sources lack, a missing entry, or a helper import the script cannot read runs the
   full suite.
10. The issue lists the merged pull requests. It does not say which subset each one ran.

**Deviations.** No decision's text changed, and no pending override was added. Two figures inside a user's decision no
longer hold, and As built records both: the smoke set at "about 7 minutes", and the median source change at "34 of 78
minutes". M1's and M2's cases that asserted a source change runs every UI class now expect a subset.

**Review.** The selection logic held: no path the script cannot place fails to fall back to the full suite. The
findings were in the map and the docs, and all are fixed.

- Map misses, confirmed by running the selection: `ScriptHost` and `ControllerTrust` did not select `ExecPaneUITests`,
  which holds the only UI test of the interpreter question and the driver approval tests; `WindowKit` did not select
  four classes with the only UI tests of the pane's load-failure strip, the tab menu's suspend item, and the pane
  control keys; and `App/AppDelegate.swift` did not select seven classes that set a key it reads. `adr-impact` found
  the same kind apart: key ownership for the terminal modules, quit handling for `AppDelegate`, and authority in the
  window layer. The audit above is the fix for the kind, not only for these.
- The cutoff, as best guess 3 says.
- `CLAUDE.md` said a source change also runs the classes of the applets a module serves. For a module nearly every
  applet uses that is false, and an agent would have skipped adding them by hand.
- As built's list of what still forces a full run did not match the replay.
- The nightly issue's state marker: the script took the first marker in the body, and the merge list above it holds
  pull request titles, so a title could forge the state. It takes the last marker, and breaks up the marker's opening
  in titles.
- A helper import the script cannot read dropped that helper's entry without a sign. It runs the full suite.
- `adr-impact` reported no conflict. No ADR's text requires a UI test or a run for each change. It noted that the
  nightly workflow is on this branch and not on `main`, so this row must land with it or after it.

**Not built, for the user.** The audit was a one-off. A standing check that ties each UI class to the parts it reads
from would guard the map as it ages. It adds a mechanism the proposal does not hold, so it is left as an addition for
the user to decide.

**Bugs found.** None in this milestone.

### Row review of UTERM-088 M1 to M3

Commits, by subject: "Fail the Janet and GhosttyKit boundary checks when their scan fails", then "Diff a pull
request's merge against main, and fit test-ci to its limits", then "Move the test selection's first row to history".

The reviewer read the whole range, and the final workflows and scripts as someone with a fork would. It found no new
way to write the issue, forge a full pass, or reach a write token, and no text from a pull request that reaches a
privileged command. It ran `make test-ci` three times in a scratch clone. It did not check the `test-ci` cases one by
one for empty assertions, rerun the replay, or audit the map again. `adr-impact` read the three milestones together
and reported no conflict, deviation, or supersession.

**Findings, all fixed.**

- `make test-ci` had outgrown a CI step limit. On this host it took 102 seconds at the row's base and 464 at its head.
  The reviewer measured 139, and then 555 and 609. One step that can run it had a 10-minute limit. About 320 of the
  464 seconds were runs of `ci-select.py`, two for each case, and most of each was `swiftsrc.py` reading the UI test
  sources one character at a time. Its scanner now jumps between the characters that matter. One selection fell from
  2.2 seconds to 0.63, and `make test-ci` to 265 seconds with the new cases. The old and new scanners give the same
  output, the inputs that raise included, on all 1860 Swift files and on 100,000 random inputs. No case was removed.
  The limits were then set from the measured time: the app job's checks step from 10 minutes to 20, the app job from
  120 to 130, and the Linux `checks` job from 15 to 20. Neither Linux nor a GitHub runner was timed.
- A file that `main` moved after the branch point selected the wrong tests. CI listed a pull request's changes from
  the merge base to its head, and read the test layout from the merge. The reviewer reproduced it: a pull request
  edits a test file, `main` moves it to another target, and the old target's tests run while the edited test does not.
  For a pull request the selection now lists the merge commit against its first parent, and reads the old `Makefile`
  and workflows from that parent. A checkout that is neither the merge nor the branch runs everything. Five new cases
  failed on the code before the fix. `make test-changed BASE=<ref>` reads its tree and its changes from the same
  place, so it needed no change. It does not test a merge with `<ref>`, and the README says so.
- Untrusted runs could fill the page that `last_full_pass` reads, so no trusted run was left and every pull request
  would warn that no full run has passed. Nothing could be forged. It now asks for `schedule` and `workflow_dispatch`
  runs, and keeps the trust test. Confirmed with a fake `gh`, not on GitHub.
- The log store tests. "How package tests are chosen", decided by the user, says they run "in package job 1 only".
  The code let any planned job run them. A subset with two jobs now puts every reached target with a log store class
  in job 1. Those three targets hold 777 seconds of recorded time, so the longer job can run about 140 seconds past an
  even split. A subset with one job has no job 1. That case is the second pending override below.
- Docs: M3's As built block states the helper rule. `CLAUDE.md` no longer tells an agent to run what a subset skips
  by hand, which cut against its own rule on the full suite. "Landing Branches" says full CI can take up to six macOS
  jobs. The proposal's References name `ci-select.py` in place of the two deleted scripts.

**A bug that predates the row, fixed in its own commit.** `scripts/check-janet-isolation.sh` and
`scripts/check-ghosttykit-imports.sh` passed when their scan never ran. With `python3` replaced by a failing stub,
each exited 0, and the same with a failing `grep`. A missing folder was skipped without an error, and so was a missing
manifest or Xcode project. Each now fails in those cases, and has a `--self-test` that `make check` runs. Both
self-tests pass under bash 3.2. The `test-ci` assertions for them ride the row's fix commit, since they share a file
with its other cases. Left open: either check would still pass if the manifest changed shape so far that its pattern
matched no target.

**Second pending override awaiting the user's ruling.**

- "How package tests are chosen" says the log store tests run "in a process of their own, in package job 1 only. A
  selection must keep that." The code keeps the process of their own everywhere, and job 1 where a subset has two
  jobs. The run recommends reading "that" as the process of their own, so a planned job runs the log store classes of
  its own targets: a subset with one job has no job 1, and pinning them to job 1 unbalances a split. The
  recommendation is a `**Pending override:**` line under the decision.

**Checks for the fixes.** Their scope came from their own diff: the workflows, the selection and nightly scripts, the
two check scripts, the `Makefile`, the docs, and the proposal. No Swift, no UI test, and no map entry changed, and the
package test recipe is as it was, so no package or UI run was owed. Every check passed.

| Check | Where | Result |
|---|---|---|
| `make lint check test-ci` | host | exit 0 in 303 seconds, 528 passing cases |
| `test-ci`, `fmt-check`, and `lint` | VM | exit 0, 528 passing cases |
| `proposals.py check` | host | on UTERM-088, the two pending overrides and the queue row's move |

The VM run left three `xctest-*.ips` reports from the watchdog fixtures, and listed no reached process.

**The row's finish.** The queue row is at the end of `history.md`. UTERM-088 stays `accepted`, since M4 is a row of
its own.

## What the measurements say

Replayed over the last 70 pull requests merged into `main`, the selection as built would not have changed what the
median pull request runs: no package test time skipped, and the full UI suite for the median source change. It helps
a pull request that changes only tests, or one module. Most recent pull requests change `Package.swift`, a test
runner script, or many modules at once. M4 measures the result on real runs, and the user rules there on whether the
subsets stay, widen, or narrow.

## Open after this row

- Two pending overrides wait for the user, both above.
- Ten checks are left to the user, listed near the top. None of the workflows has run on GitHub.
- The nightly workflow is the backstop for every subset. This row's commits must reach `main` together and in order.
- A standing check that ties each UI class to the parts it reads from is not built. It would be an addition.
- A pull request with a source change now carries `subset` in its job names, so the class times, the first-try
  report, and the waiting-evidence count read nightly runs in place of most pull request runs.

## The run's final review

Commits, by subject: "Fail every make check scan that cannot run", then "Count a full pass only behind a trusted
nightly run".

The final review covered the whole run, from the snip marker that follows "Schedule the byte path split first in the
queue" to "Move the test selection's first row to history": both rows and the three commits between them. It was also
the run's ADR review. The range adds and edits no ADR.

**The reviewer found no correctness, security, plan, proposal, or ADR defect.** It read the last fix round, which no
reviewer had seen. It ran the old and new source scanners on 800,000 random inputs and on all 1860 Swift files, and
they agree. It found no path through the merge diff that selects too few tests. It checked ten claims from the two
session reports by a rerun or by reading: all hold, apart from a file count that read 1859 and is 1860, corrected
above. It ran nothing on Linux, and no package or UI tests.

**One finding is left for the user.** The commit "Diff a pull request's merge against main, and fit test-ci to its
limits" holds several changes: the merge diff, the faster scanner with the new limits, the log store pinning, the
change to `last_full_pass`, and doc edits. Its message does not name the last of those. The project asks for one
logical change in a commit. Splitting it rewrites history, so it stands as it is. It is not pushed.

**Four notes, applied.** A check run named `full-pass` counts only when a trusted nightly run of `main` succeeded on
that commit. A pull request from a fork can write a check run of that name on its own head commit, which would count
if that commit became `main`'s head. This sits under the user's decision "Where the full suite still runs" as a
`**Correctness fix:**` line: it guards what was decided, and the decision's text is unchanged. It was traced, not run
on GitHub. The nightly's decide job gained `actions: read` to list runs. The header of `check-path-names.sh` names one
more form the scan cannot see. Two budget comments in the workflow state where each figure was measured.

**A bug that predates the run, in its own commit.** `adr-impact` reproduced that `scripts/check-sandbox-off.sh`, which
guards ADR-10, printed "The App Sandbox is off." and exited 0 when its Python step failed. An audit of every script
that `make check` runs then broke each scan step on purpose, on scratch copies.

- 15 scripts passed when a scan failed: a failed `find`, `grep`, `perl`, `awk`, `python3`, or `codesign`, or a folder
  that was missing or unreadable, read as nothing found. Four scripts had no such defect.
- `check-ghosttykit-imports.sh` still passed on a failed search inside one loop, so the row review's fix of it was
  incomplete.
- Under macOS's bash 3.2, two scripts stopped scanning after about 250 files, since that bash keeps a descriptor open
  for each scan in a loop. `check-resolved-directory.sh` accepted a planted violation on the real tree, and
  `check-file-url-kind.sh` missed one in a tree of 600 files. `check-no-setenv.sh` failed on a healthy tree. No CI run
  uses that bash for these scripts, and the `Makefile` refuses to run under it, so this reached a person who runs a
  script by hand.
- Each script now fails when a scan step fails, and says which. `scripts/self-test-lib.sh` fails each call of each
  scan tool in turn and requires that failure. Each new self-test failed on the script before its fix.

**This fix got a review of its own,** which the run's procedure does not ask for: about 1,200 lines across the
scripts that guard the project's boundaries. The reviewer ran old against new with planted violations for 13 scripts.
On macOS no guard got weaker. Three findings, all fixed:

- Under GNU `grep`, two guards would accept a violation on a line that also holds a NUL byte. They had taken the
  answer from the exit status and now tested the output, which is empty for a file GNU `grep` treats as binary. Six
  scripts now scan with `grep -a`, and each has cases with a NUL byte and with an invalid UTF-8 byte. This was shown
  with a stand-in for GNU `grep`, not on Linux.
- The 600-file case for `check-file-url-kind.sh` passed on the unfixed script at this session's descriptor limit. The
  three such cases now run under `ulimit -n 256`, and each fails on the script before its fix there.
- A docstring in `ci-nightly.py` still said only the nightly workflow writes the full-pass check.

Notes applied from that review: a dangling link named like a Swift file, which an unsaved Emacs buffer leaves, no
longer fails four checks; `check-resolved-directory.sh` no longer walks into build output; and
`check-external-versions.sh` no longer pipes `perl` into `perl`, which made the order of its two calls a race.

**Checks for the fixes.** Their scope came from their own diff: the check scripts, the nightly script and workflow,
the `Makefile`, the README, and the proposal. No Swift, no test, and no map entry changed. Every check passed.

| Check | Where | Result |
|---|---|---|
| `make lint check test-ci` | host | exit 0 on the final tree |
| Each changed check's `--self-test`, and the check on the tree, under `/bin/bash` 3.2 | host | all exit 0 |
| `test-ci`, `fmt-check`, `lint`, `check`, and `test-helper-sandbox` | VM | exit 0, 535 passing cases, and the sandbox check passed on the built app |
| `proposals.py check` | host | on UTERM-088, the two pending overrides |

One edit came after the VM run: a figure in a workflow comment, 70 seconds to 87 for `make check`, from a new timing
on this host. Only the host checks ran after it. `make check` took 46 seconds before the self-tests were added. The VM
run left two `xctest-*.ips` reports from the watchdog fixtures, and listed no reached process.

**Not filed.** The selection reads a helper's folder with a walk that skips a folder it cannot read. A probe on a
scratch clone confirmed that an unreadable helper folder drops `test-helper-sandbox` and `swiftpm-offline-check` from
the selection, while the UI tests widen to the full suite. Nobody reaches it in normal use: a CI checkout and a
developer's `make test-changed` both read folders the same user wrote. So it is neither fixed nor filed.

**Still not proven anywhere.** `make check` and `make test-ci` have never run on Linux, where CI's `checks` job runs
them. The stand-in for GNU `grep` and a read of the scripts are all that cover it.

## The rulings

Commits, by subject: "Limit the lost-cache Ghostty job to a push, and unpin log store tests", then "File the stale
crash reports a VM run lists".

Both rulings were built after the final review, on 2026-12-30.

- `ghostty-offline`: a pull request whose only cause is a lost cache on `main` starts no offline job. A push still
  rebuilds the cache. A changed proof-key file still starts the job on any event, and so do the nightly run, the
  `ci/full` label, a manual run, and each fallback that runs everything. The changed case failed before the code
  change. The workflow itself is a proof-key input, so the pull request that lands this starts the job once.
- The log store tests: a subset with two package jobs splits by recorded time alone, so either job may hold a target
  with a log store class, and each job runs its own in a process of their own. A full run still runs them in its
  second half. The split case failed before the change. A second case runs the real recipe for each planned job
  with a stand-in `swift`, and asserts that each log store class runs exactly once. It was not run on the code
  before the change.
- In the proposal, both `**Pending override:**` lines are gone, each decision's changed clause states the ruling, and
  each line reads `**Decided by:** user, 2026-12-30`. `proposals.py check` reports nothing on UTERM-088.

| Check | Where | Result |
|---|---|---|
| `make lint check test-ci` | host | exit 0, 537 passing cases |
| `test-ci`, `fmt-check`, and `lint` | VM | exit 0, 537 passing cases |
| `proposals.py check` | host | nothing on UTERM-088 |

No Swift, test, recipe, or map entry changed, so no package or UI run was owed. The two rulings share one commit:
their Decision Log entries sit in one hunk of the proposal, and only the combined tree was checked.

**A bug found, filed as not confirmed.**
`spec/bugs/20261230-a-vm-run-lists-crash-reports-from-hours-before-it-started.md`. Three VM runs in a row listed the
same two `xctest` reports as written since the run began. Their capture times are 16:11 and 18:56 UTC on 2026-12-30,
and the runs began at about 22:04 UTC, 00:30 UTC, and 02:25 UTC. The two later runs listed no report of their own.
Both reports are the watchdog fixtures' stand-ins, so no run failed for them. The cause was not found.

## Status of this report

The run is finished, and both of its pending overrides are ruled on and built. Nothing is pushed.
