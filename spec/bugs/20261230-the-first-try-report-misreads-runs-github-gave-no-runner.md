# The first-try report counts a missing runner as a failed or flaky first try

**Status:** open
**Validation:** items 1 to 4 confirmed on 2026-12-30 against one run of the report and GitHub's job records
**Purpose:** say how often a pull request's first CI attempt fails and which tests fail, per the docstring of
`scripts/ci-first-try-report.py` at lines 2 to 12 and the `ci-first-try-report` target in the `Makefile` at line 555.
"Queue Rows That Wait on CI" in `CLAUDE.md`, line 229, has each measurement compared with the last, and "Landing
Branches", line 250, waits for first tries to pass reliably.
**Reach:** whoever runs `make ci-first-try-report` for the next measurement, and whoever reads the report it feeds.

Items 1 to 3 share a cause: the report misreads a run in which GitHub supplied no runner. Item 4 does not share it. It
is filed here because one reader fixes all four in the same script.

## Observed

The window is 2026-12-21 05:44:40 UTC to 2026-12-30 15:18:30 UTC. The
[fourth measurement](../reports/20261230-ci-first-try-fourth-measurement.md) holds the full sorting.

1. It prints "first try failed: 41 of 47 (87%)". In 30 of the 41, a job got no runner and no job that ran failed. It
   prints "proven flake, the same commit passed on a rerun: 24". 23 of the 24 are such runs, and 1 is a test.
2. It leaves out 19 more runs whose first try got no runner. All 19 ran their tests on a later attempt. 12 ended green
   and 7 failed. So the command counts 47 runs where `make ci-waiting-evidence` counted 61 from the same start.
3. It prints 8,121 macOS runner minutes. 2,111 of them belong to 122 jobs that no runner took. It leaves out the 722
   minutes of 36 GetMac jobs, so 2 of the 6 runs that passed first try count as about 0 macOS minutes.
4. A test that fails by passing its time allowance, or by ending the test process, is missing from the failing tests.
   `DataViewerUITests.testTheTabKeysAddSelectCloseAndReopenTabs` in job 156585186766 is one. The WebKit allocator crash
   under `BrowserFullscreenTests` in job 158311343386 is the other.

## Cause

Line numbers are in `scripts/ci-first-try-report.py`. The causes were read from the code.

1. A job no runner took ends `cancelled`, which `FAILED` at line 32 leaves out. The `ci` job then ends `failure`, and
   `first_failed` at lines 289 to 290 counts any job, `ci` included. Lines 377 to 378 call any such run that later
   passed a proven flake.
2. Line 285 keeps a run only when attempt 1 lists an `app` job. Line 195 has already dropped skipped jobs. When no
   runner takes `swiftpm` or `ghostty-offline`, `app` is listed as skipped. The comment at line 284 means this filter
   for runs that changed only documents.
3. Lines 199 to 200 give every completed job its start-to-end minutes, so a job that waited 15 minutes for a runner
   counts 15. Line 200 also calls a job macOS only when a label holds `macos`. The GetMac label is `getmac-tahoe-rc`.
   Lines 306, 320, and 324 to 328 add those minutes up.
4. `FAILED_TEST` at line 38 matches a `Test Case ... failed` line or an `error: -[...]` line. In job 156585186766, the
   test's own line reads `passed (60.440 seconds)`, and only xcodebuild's `Failing tests:` list names it. A process that
   dies prints neither line for the test it was running.

## Repro

Run, with the sandbox off:

```sh
make ci-first-try-report SINCE=2026-12-21T05:44:40Z UNTIL=2026-12-30T15:18:30Z
```

The measurement ran it without `UNTIL`, at that end time. The run was not repeated with `UNTIL`.

The runs were then sorted by a one-off script that is not kept. For each job of an attempt that did not pass, other than
`ci`, it read the job's annotations:

```sh
gh api repos/space-armada/uniterm/check-runs/<job>/annotations --jq '.[].message'
```

A job got no runner when a message says it "was not acquired by Runner". It failed when it ended `failure` or
`timed_out`. A newer push shows as "Canceling since a higher priority waiting request". Example: job 157158809162, `app
(2)` of attempt 1 of run 50911897919, ended `cancelled` with no runner and no steps, and carries the first message.

For item 4, the script's `failing_tests` was run on the two jobs' saved logs and returned nothing for either. Expected:
each names its test. For items 1 to 3, expected: a run or a job that got no runner is not reported as a test failure, a
flake, or time on a machine, and its run is not dropped.

No fixture test was written or run.

## Fix

These have one correct answer:

- Tell a job no runner took from any other. `scripts/ci-rerun-unstarted.sh` already does: `cancelled`, no runner, no
  steps, and the "was not acquired by Runner" annotation.
- Never count such a run as a failed first try on the strength of the `ci` job alone, or as a proven flake. A first
  try that also had a real failure stays failed.
- Keep a run whose attempt 1 skipped its test jobs for lack of a runner. A run that changed only documents stays out.
- Leave jobs no runner took out of every minute total and timing.
- Count GetMac jobs as macOS.
- Name the tests in xcodebuild's `Failing tests:` list. For a process that died, name the test it was running, or say
  that a job's failure names no test.

One design call is open: how the report shows a first try that lost a job to no runner, with no job that ran and failed.

- **Its own bucket, beside failed and passed.** The three add up to every run, so a reader sees how often the runner
  supply decided the first try. The failure rate then reads as a floor.
- **Left out of the rate, with its count shown.** The rate covers only first tries that could be judged. Here that would
  leave a small sample, since 49 of 66 runs would drop out of it.

Each item needs a fixture case in `scripts/test-ci.sh`, beside the existing `report:` cases.

[UTERM-088](../proposals/UTERM-088-ci-runs-the-tests-a-change-can-reach.md) changes this script too, since it makes
the report read only full runs. This fix should land with or after that work.

Two other open bugs are in the same script:
[package tests from half a job](20261228-the-first-try-report-measures-package-tests-from-half-a-job.md) and
[a crash when no run matches a pull request](20261228-the-first-try-report-can-crash-when-no-run-matches-a-pull-request.md).

## Workarounds

Sort the runs by annotation by hand, as under Repro, and read the failed jobs' logs for the tests. Remove this once the
report does both.
