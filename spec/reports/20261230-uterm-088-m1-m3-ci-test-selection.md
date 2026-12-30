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
| UTERM-088 M2 | IN PROGRESS |
| UTERM-088 M3 | QUEUED |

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

## Pending override awaiting the user's ruling

- "How a selection maps onto CI jobs", decided by the user on 2026-12-26, says `ghostty-offline` starts "only when a
  file its proof key names has changed, or when `main`'s Ghostty cache is gone". The code is built as written: the job
  starts on any event when `main`'s cache is gone. The run recommends starting it for that cause only on a push to
  `main`, since a pull request cannot save the cache that others read. The recommendation is a `**Pending override:**`
  line under the decision, and nothing is built on it.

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

## Status of this report

UTERM-088 M1 is committed. M2 and M3 are not started.
