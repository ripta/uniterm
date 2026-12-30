# CI first-try failures, fourth measurement

<!-- session-report owner: 2bd2b1de-5607-4e2b-8587-27f137ccbeeb -->

This report compares a fourth measurement of first-try CI failures with the
[third measurement](20261220-ci-first-try-third-measurement.md), and more briefly with the
[second](20261212-ci-first-try-second-measurement.md) and the baseline in
[CI first-try failures](20261205-ci-first-try-failures.md). `make ci-waiting-evidence` reported the check as fired on
2026-12-30, with 61 of 50 runs.

## Verdict

The measured first-try failure rate of 87% is mostly GitHub not supplying macOS runners, not failing tests. Of the 41
failed first tries, 30 lost a job to "no runner" and had no job that ran and failed, 8 had a job that ran and failed,
and 3 were cancelled by a newer push. The command also leaves out 19 more runs whose first try got no runner. Only 6 of
66 runs passed on their first try, so first tries do not yet pass reliably.

| Finding | Status |
| --- | --- |
| Most failed first tries are jobs that no runner took | Confirmed |
| 23 of the 24 "proven flakes" are such jobs, and 1 is a test | Confirmed |
| The script counts those jobs as failures, drops 19 runs, and counts minutes that never ran | Confirmed, not fixed |
| No test failed on two or more branches | Confirmed |
| Package test selection would still skip 0% on the median pull request | Confirmed, by the script's rule |
| Why GitHub ran short of runners | Not known |

## How it was measured

```sh
make ci-first-try-report SINCE=2026-12-21T05:44:40Z
```

The window is 2026-12-21 05:44:40 UTC to 2026-12-30 15:18:30 UTC, on the `ci` workflow of `space-armada/uniterm`. It
holds 47 runs across 32 pull requests. Add `UNTIL=2026-12-30T15:18:30Z` to repeat it. The command reads GitHub, so it
ran with the sandbox off. GitHub served every failed job's log.

The baseline's definitions hold here: the unit is a run, a retry is a rerun of the same commit, and a run that changed
only documents is left out. "Where the failed first tries come from" below shows where the script departs from them.

Two changes to CI landed inside the window. [#315](https://github.com/space-armada/uniterm/pull/315), "Rerun CI jobs
that GitHub cancelled for lack of a runner", reruns such jobs without a person.
[#323](https://github.com/space-armada/uniterm/pull/323), "Use GetMac on attempt 5 when GitHub has no free Mac", adds a
paid fallback.

## Results beside the earlier measurements

| Measure | Baseline, 12-01 to 12-05 | Second, 12-05 to 12-12 | Third, 12-12 to 12-21 | Fourth, 12-21 to 12-30 |
| --- | --- | --- | --- | --- |
| Runs | 63 across 34 pull requests | 61 across 41 pull requests | 54 across 35 pull requests | 47 across 32 pull requests |
| Runs whose first try failed | 45, 71% | 26, 43% | 24, 44% | 41, 87% |
| Runs that failed and then passed on a rerun of the same commit | 17, 27% | 6, 10% | 5, 9% | 24, 51% |
| Runs that ended green | 35 | 41 | 35 | 30 |
| Green runs that took one attempt | 18 of 35 | 35 of 41 | 30 of 35 | 6 of 30 |
| Runs that ended failed or cancelled | 23 failed, 5 cancelled | 14 failed, 6 cancelled | 12 failed, 7 cancelled | 12 failed, 5 cancelled |
| Failed jobs | 61 | 28 | 22 | 15 |
| Distinct failing tests | 52 | 32 | 21 | 35 |
| Tests that failed on two or more branches | 10 | 0 | 0 | 0 |

The 30 green runs took these attempts: 6 took one, 10 two, 7 three, 4 four, 2 five, and 1 six.

| Minutes, median and p90 | Baseline | Second | Third | Fourth |
| --- | --- | --- | --- | --- |
| Wall time of a run that passed first try | 33.2, 47.3 | 39.4, 60.5 | 39.2, 57.7 | 43.8, 55.1 |
| macOS runner minutes of a run that passed first try | 88.4, 100.0 | 109.9, 134.2 | 140.6, 165.6 | 133.8, 171.4 |
| A passing `package` job | 31.7, 35.0 | 37.6, 43.3 | 26.3, 31.1 | 26.9, 35.2 |
| A passing `app` shard | 18.1, 21.9 | 24.1, 30.0 | 28.8, 33.1 | 34.5, 38.1 |
| Wall time of one rerun | 25.6, 36.7 | 34.3, 38.7 | 26.5, 31.3 | 32.2, 45.0 |
| First start to green, for a run that needed a rerun | 77.9, 174.4 | 85.9, 134.7 | 85.1, 604.9 | 110.1, 151.5 |

The script reports 8,121 macOS runner minutes, against 7,494 in the third window. It puts 33% in reruns, against 2%,
and 4% in jobs that failed, against 7%. 2,111 of the 8,121 minutes belong to 122 jobs that no runner took. Without them
the total is 6,009 minutes, and reruns hold 2,085 of them, or 35%.

The script sorts the 41 failed first tries by the baseline's rule:

| Kind | Baseline | Second | Third | Fourth |
| --- | --- | --- | --- | --- |
| Proven flake, the same commit passed on a rerun | 17 | 6 | 5 | 24 |
| Likely flake, every failing test also failed on another branch | 4 | 0 | 0 | 0 |
| The branch's own failure, or a job that named no test | 24 | 20 | 19 | 17 |

## Where the failed first tries come from

### How the script counts

`scripts/ci-first-try-report.py` calls a first try failed when any job of attempt 1 ended `failure` or `timed_out`. A
job that no runner took ends `cancelled`, so it is not counted itself. The `ci` job, which checks that every other job
passed, then ends `failure`. That counts the run. A run that later passed is a "proven flake", whatever failed.

### The 41, by cause

Each job of attempt 1 that did not pass, other than `ci`, was sorted by its annotations.

| Attempt 1 of the run | Ended green | Ended failed | Ended cancelled | Total |
| --- | --- | --- | --- | --- |
| No runner took a job, and no job that ran failed | 23 | 5 | 2 | 30 |
| A job ran and failed, and every job got a runner | 1 | 5 | 0 | 6 |
| A job ran and failed, and another got no runner | 0 | 2 | 0 | 2 |
| Cancelled by a newer push, with no failed job and no missing runner | 0 | 0 | 3 | 3 |
| Total | 24 | 12 | 5 | 41 |

The 2 cancelled runs in the first row were also cancelled by a newer push. None of the 41 was left unsorted. The 5 runs
that ended failed in the first row each had a job fail on a later attempt: two on
[#291](https://github.com/space-armada/uniterm/pull/291)'s fullscreen tests, one on a
[#324](https://github.com/space-armada/uniterm/pull/324) test that found no private-capability record for the runner, one on
a known `CommandMarksUITests` flake, and one on a UI shard's deadline after all 199 of its tests had passed.

So the 24 "proven flakes" are 23 runs that waited for a runner and 1 test that failed and then passed. That test is
`DataViewerUITests.testTheTabKeysAddSelectCloseAndReopenTabs`, past its 1-minute allowance in run
[50743356333](https://github.com/space-armada/uniterm/actions/runs/50743356333). It has an entry in
`spec/flaky-tests.md`.

The script's 17 in the other bucket are the 5 runs above, the 2 cancelled runs of the first row, the 3 cancelled by a
push, and the 7 runs of the second and third rows that ended failed.

### The 8 with a job that ran and failed

| Run | What failed on attempt 1 | Where it is recorded |
| --- | --- | --- |
| 50743356333 | 1 data viewer UI test past its time allowance | `spec/flaky-tests.md` |
| 50763092616 | 17 `BrowserFullscreenUITests` | The branch's own, [#291](https://github.com/space-armada/uniterm/pull/291) |
| 51250525257 | WebKit's allocator ended the package test process | `spec/flaky-tests.md`, open |
| 51924086909 | 11 package tests, and a UI shard that reached Finder, on GetMac | See below |
| 52040264186 | A key replayed by macOS, and a shard that stopped after 2 minutes, on GetMac | `spec/flaky-tests.md`, in part |
| 52175387026 | A key replayed by macOS, on GetMac | `spec/flaky-tests.md` |
| 52184065680 | A window drag held at the Dock's edge, on GetMac | `spec/flaky-tests.md` |
| 52453090189 | A live reload test, from a text viewer fault the branch did not touch | `spec/flaky-tests.md`, fixed |

The Finder reach of run 51924086909 is in `spec/flaky-tests.md`. Its 11 package tests are named as the likely cost of a
fault in `spec/bugs/20261207-package-test-window-closes-block-dispatch-workers.md`. The 2-minute shard of run
52040264186 ended before any build product existed, and its cause was not read. So 7 of the 8 were not the branch's
fault, as far as the records show.

### Runs the command leaves out

The command keeps a run only when attempt 1 lists an `app` job that was not skipped. When no runner takes `swiftpm` or
`ghostty-offline`, the test jobs that need it never start, and `app` is listed as skipped. 19 runs did that and ran their
tests on a later attempt. The annotations show that all 19 lost their setup job to "no runner". 12 ended green and 7
failed.

That is also why this command counts 47 runs and `make ci-waiting-evidence` counted 61 from the same start. The check
counts a run when any attempt ran an `app (` job and the run ended `success` or `failure`. The command asks about attempt
1 only, and keeps cancelled runs: 61 minus the 19, plus 5 cancelled, is 47.

With the 19 included, the window holds 66 runs:

| First try | Runs of 66 |
| --- | --- |
| Passed | 6, 9% |
| No runner took a job, and no job that ran failed | 49, 74% |
| A job ran and failed | 8, 12% |
| Cancelled by a newer push | 3, 5% |

The 12% is a floor for real failures. A job that no runner took might have failed had it run. Of the 12 runs whose first
try got a runner for every job and was not cancelled, 6 passed and 6 failed.

### The earlier windows, sorted the same way

| First try failed | Second | Third | Fourth |
| --- | --- | --- | --- |
| Total, as sorted here | 26 | 25 | 41 |
| A job ran and failed | 19 | 18 | 8 |
| No runner took a job, and no job that ran failed | 3 | 4 | 30 |
| Cancelled, with no failed job and no missing runner | 4 | 3 | 3 |
| Passed on a rerun after a job failed | 4 | 2 | 1 |

Each earlier window holds one more run here than its report does. The difference was not traced. The second and third
windows also left out 5 and 3 runs that ran `app` jobs only on a later attempt. Their causes were not read. The baseline
was not sorted this way.

## The baseline's four questions

- **Did the fixes hold?** Yes, by this measure. For the third window in a row, no test failed on two or more branches.
- **Is the rerun rate down?** No, it rose from 9% to 51%, but not from flakes. Runs that passed on a rerun after a job
  had failed fell from 2 to 1.
- **Where do the remaining failures sit?** The 35 distinct tests come from 15 failed jobs, and two groups hold 28 of
  them. 17 are `BrowserFullscreenUITests`, which failed in three runs of one branch until it was fixed there. 11 are
  `SourceOpeningTests` and `TerminalStartTests` in one job on GetMac. The empty list means that each of the 35 failed on
  one branch only. No single test stands out. One cause does span two branches and two tests: macOS replaying a key
  during a UI test, which "Drop the keys macOS replays during a UI test" fixed.
- **Is the sample different?** Yes. Runner supply changed, so the first-try and rerun figures do not compare with the
  earlier windows as they stand.

## What got slower

A passing `app` shard takes a median of 34.5 minutes, up from 28.8. The `package` job held, at 26.9 against 26.3. A run
that passes first try takes a median of 43.8 minutes of wall time, against 39.2.

Only 6 runs passed first try. 2 of them ran on GetMac, whose runner labels do not say `macos`, so the script gives them
about 0 macOS minutes. The other 4 used 133.5 to 171.4, so the median of 133.8 understates a GitHub-hosted run. 36 GetMac
jobs, 722 minutes, are missing from the runner minute totals.

## Selecting package tests by reach

| Measure | Baseline | Second | Third | Fourth |
| --- | --- | --- | --- | --- |
| Package test seconds a pull request would skip, median | 28% of about 1,337 s | 17% of 1,618 s | 0% of 2,088 s | 0% of 1,397 s |
| Pull requests that change a build-wide file, and so run everything | 11 of 34 | 17 of 41 | 19 of 35 | 21 of 32 |

| Test target | Seconds | Failed tests | Pull requests that still run it |
| --- | --- | --- | --- |
| `WindowKitTests` | 655 | 2 | 25 of 32 |
| `TextViewerAppletTests` | 190 | 1 | 25 of 32 |
| `ScriptHostTests` | 118 | 0 | 24 of 32 |
| `ImageViewerAppletTests` | 88 | 0 | 24 of 32 |
| `MapViewerAppletTests` | 67 | 0 | 24 of 32 |
| `FileExplorerAppletTests` | 39 | 0 | 24 of 32 |
| `DataViewerAppletTests` | 36 | 0 | 25 of 32 |
| `DefaultsTestSupportTests` | 26 | 0 | 21 of 32 |

The seconds come from 1 log, so they are weak.

The accepted proposal [UTERM-088](../proposals/UTERM-088-ci-runs-the-tests-a-change-can-reach.md), "CI runs the tests a
change can reach", changes what forces every package test. Its second milestone measures this share again under its own
rule, so this 0% does not answer it.

## What this leaves

- No new test failed on two branches. Nothing here asks for a new flake proposal.
- The "Landing Branches" rule in `CLAUDE.md`, not to stack pull requests until first tries pass reliably, still holds.
  6 of 66 runs passed first try. A stack's rebases would also ask for more macOS jobs while runners are short.
- The script needs three corrections before a fifth measurement can be read without this report's extra work. It should
  tell a job that no runner took from a failure. It should keep a run whose first attempt skipped its test jobs for that
  reason. It should leave never-run jobs out of the minutes. None is fixed here.
- The script also misses a test that fails by passing its time allowance or by ending the test process. The data viewer
  test and the WebKit crash above are not among the 35.
- The check in `scripts/ci-waiting-evidence.sh` now starts at this window's end, 2026-12-30 15:18:30 UTC, and names this
  report as the one to compare with. Remove the check when nothing is left to watch.

Not confirmed: that GitHub's capacity limit explains the shortage. Each affected job carries GitHub's notice about macOS
arm64 capacity, or its "not acquired" error, and nothing here reads GitHub's side.

## How to check the sorting

Prerequisites are `gh` with read access to the repo's Actions runs, and the sandbox off. GitHub expires logs after a
while. `<run>`, `<attempt>`, and `<job>` come from the step before.

List the window's runs, one page of up to 100. It held 82 runs of all workflows:

```sh
gh api 'repos/space-armada/uniterm/actions/runs?event=pull_request&status=completed&created=2026-12-21T05:44:40Z..2026-12-30T15:18:30Z&per_page=100'
```

List one attempt's jobs:

```sh
gh api 'repos/space-armada/uniterm/actions/runs/<run>/attempts/<attempt>/jobs?per_page=100'
```

Attempt 1 of run 50911897919 holds `app (2)`, job 157158809162, which ended `cancelled` with an empty runner name and no
steps. Read its annotations:

```sh
gh api repos/space-armada/uniterm/check-runs/<job>/annotations --jq '.[].message'
```

```text
The job was not acquired by Runner of type hosted even after multiple attempts
Due to capacity constraints, jobs targeting macOS arm64 runners may experience longer queue times.
```

A job counts as "no runner" when an annotation says it "was not acquired by Runner". It counts as failed when it ended
`failure` or `timed_out`. A newer push shows as "Canceling since a higher priority waiting request". The `ci` job is left
out. The sorting was done with a one-off script that is not kept.

## Limits of the numbers

The baseline's limits apply unchanged. These also apply here:

- The first-try rate, the rerun rate, the rerun timings, and the runner minutes are all shaped by jobs that never ran.
- "First start to green" includes waits for a runner and the automatic reruns.
- The median package test time comes from 1 log, against 6 in the third window.
- The script printed no list of single-branch failing tests. The names above were read from the failed jobs' logs.

## Status

Analysis, except for one change: the start of the check in `scripts/ci-waiting-evidence.sh` moved to this window's end.
The three corrections to `scripts/ci-first-try-report.py` and its missed failures remain open. `CLAUDE.md` and UTERM-088
are unchanged.
