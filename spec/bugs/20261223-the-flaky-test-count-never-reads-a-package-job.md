# The flaky-test count never reads a package job

**Status:** open
**Observed:** 2026-12-23, by reading the code during a design review

## Observed

`wants` in `scripts/flaky-clean-runs.py` picks the CI jobs whose logs a flaky-test entry is counted from. For a
package test it requires `job["name"] == "package"`. CI's package job is a matrix of two, and GitHub names its jobs
`package (0)` and `package (1)`. Pull request 305's checks list both names. No job is named `package`.

So no package job's log is read, and the clean-run streak of a package test entry cannot advance. The UI side uses
`startswith("app")`, which matches `app (0)` and the others.

That the streaks do in fact stand still was not checked against `make ci-waiting-evidence` output.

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
