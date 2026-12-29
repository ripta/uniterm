# The flaky-test count never reads a package job

**Status:** fixed 2026-12-28
**Fixed:** 2026-12-28. `wants` in `scripts/flaky-clean-runs.py` now takes every job whose name starts with
`package`, so the logs of `package (0)` and `package (1)` are read, and runs from before the split still are. A
package test entry's streak now counts the runs since the split. The counter cases in `scripts/test-ci.sh` name the
jobs as CI does, and keep one run with a plain `package` job. Before the fix they read `WAITING: 1 of 3`.
**Estimate:** small; no open design decisions
**Observed:** 2026-12-23, by reading the code during a design review

## Observed

`wants` in `scripts/flaky-clean-runs.py` picks the CI jobs whose logs a flaky-test entry is counted from. For a
package test it requires `job["name"] == "package"`. CI's package job is a matrix of two, and GitHub names its jobs
`package (0)` and `package (1)`. Pull request 305's checks list both names. No job is named `package`.

So the log of no package job from after the split is read, and runs since then do not advance the streak of a package
test entry. Runs from before the split, whose job is named `package`, are still read. The UI side uses
`startswith("app")`, which matches `app (0)` and the others.

That the streaks do in fact stand still was run on 2026-12-28. See "Confirmed" below.

## Cause

The package job became a matrix when its tests split into two halves. The name test kept the old exact match. The
fixtures in `scripts/test-ci.sh` still name the job `package`, so the tests pass.

## Repro

1. Read `wants` in `scripts/flaky-clean-runs.py`.
2. Run `gh pr checks <a recent pull request>` and read the package jobs' names.

Expected: the two names match. Actual: the script wants `package`, and GitHub gives `package (0)` and `package (1)`.

## Fix

No design call. The match takes `package` and `package (N)`, as the UI side takes `app (N)`. The `test-ci.sh` fixtures
name the jobs as GitHub does, and a case with the matrix names fails before the fix.

A package test runs in only one of the two halves. The script already skips an attempt in which the test did not
start, so reading both jobs is safe.

## Why it matters

`CLAUDE.md` moves a flaky-test entry to Fixed when its Count line reaches its target. A package test entry would never
reach it.

## Confirmed

Run on 2026-12-28 against GitHub, read-only. `scripts/flaky-clean-runs.py` got a scratch entry for
`CanvasWindowTests.testADriversCommandOverTheCanvasBoundIsRefusedAndTheDriverGoesOn`, with a recent commit on main
standing in for the fix and N 1.

- The script as it is printed `WAITING: 0 of 3`.
- A copy that also takes `package (N)` printed `FIRED: 3 of 3`. The logs it read show the test passing in one half
  of each attempt and absent from the other.

## Is it a bug?

Yes. `spec/flaky-tests.md`, "Rule", says `make ci-waiting-evidence` reports an entry's streak and says FIRED at 3N. The
docstring of `scripts/flaky-clean-runs.py` says package tests are judged from the package job's log. Six entries with a
Count line name package tests, and no run since the split advances their streaks. A streak can stand still above 0,
since runs from before the split are still read. Whoever runs `make ci-waiting-evidence` sees that, including each
`/work-queue` run. The error never moves an entry to Fixed too early. Nothing says it is meant: the match predates the
split of the package job into two.

## Triage

The fix touches `scripts/flaky-clean-runs.py` and `scripts/test-ci.sh`. Match the job by
`startswith("package")`, as `scripts/ci-first-try-report.py` and the UI side's `startswith("app")` already do. It also
keeps the runs from before the split, whose job is named `package`.

The regression test names the fixture jobs `package (0)` and `package (1)` in the counter cases of
`scripts/test-ci.sh`, with one half's log not naming the tests. `make test-ci` runs it. No package or UI test class
checks this script.

The first run after the fix fetches every package job's log since the oldest counted fix, at about 4 to 6 MB each. The
script caches them.
