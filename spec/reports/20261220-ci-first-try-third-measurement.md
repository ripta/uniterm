# CI first-try failures, third measurement

<!-- session-report owner: work-queue run of 2026-12-20 -->

This report compares a third measurement of first-try CI failures with the
[second measurement](20261212-ci-first-try-second-measurement.md) and the baseline in
[CI first-try failures](20261205-ci-first-try-failures.md). `make ci-waiting-evidence` reported the check as fired on
2026-12-20, with 50 of 50 runs.

## How it was measured

```sh
make ci-first-try-report SINCE=2026-12-12T01:19:18Z
```

The window is 2026-12-12 01:19 UTC to 2026-12-21 05:44 UTC. It holds 54 runs across 35 pull requests. The command
reads GitHub, so it ran with the sandbox off. GitHub served every failed job's log.

The baseline's definitions hold here: the unit is a run, a retry is a rerun of the same commit, and a run that changed
only documents is left out.

## Results beside the earlier measurements

| Measure | Baseline, 12-01 to 12-05 | Second, 12-05 to 12-12 | Third, 12-12 to 12-21 |
| --- | --- | --- | --- |
| Runs | 63 across 34 pull requests | 61 across 41 pull requests | 54 across 35 pull requests |
| Runs whose first try failed | 45, 71% | 26, 43% | 24, 44% |
| Runs that failed and then passed on a rerun of the same commit | 17, 27% | 6, 10% | 5, 9% |
| Runs that ended green | 35 | 41 | 35 |
| Green runs that took one attempt | 18 of 35 | 35 of 41 | 30 of 35 |
| Runs that ended failed or cancelled | 23 failed, 5 cancelled | 14 failed, 6 cancelled | 12 failed, 7 cancelled |
| Failed jobs | 61 | 28 | 22 |
| Distinct failing tests | 52 | 32 | 21 |
| Tests that failed on two or more branches | 10 | 0 | 0 |

| Minutes, median and p90 | Baseline | Second | Third |
| --- | --- | --- | --- |
| Wall time of a run that passed first try | 33.2, 47.3 | 39.4, 60.5 | 39.2, 57.7 |
| macOS runner minutes of a run that passed first try | 88.4, 100.0 | 109.9, 134.2 | 140.6, 165.6 |
| A passing `package` job | 31.7, 35.0 | 37.6, 43.3 | 26.3, 31.1 |
| A passing `app` shard | 18.1, 21.9 | 24.1, 30.0 | 28.8, 33.1 |
| Wall time of one rerun | 25.6, 36.7 | 34.3, 38.7 | 26.5, 31.3 |
| First start to green, for a run that needed a rerun | 77.9, 174.4 | 85.9, 134.7 | 85.1, 604.9 |

The runs used 7,494 macOS runner minutes, against 6,870 in the second window. Reruns took 2% of them, down from 8%.
Jobs that failed took 7%, down from 11%.

The script sorts the 24 failed first tries by the baseline's rule:

| Kind | Baseline | Second | Third |
| --- | --- | --- | --- |
| Proven flake, the same commit passed on a rerun | 17 | 6 | 5 |
| Likely flake, every failing test also failed on another branch | 4 | 0 | 0 |
| The branch's own failure, or a job that named no test | 24 | 20 | 19 |

## The baseline's four questions

- **Did the fixes hold?** Yes, by this measure. For the second window in a row, no test failed on two or more
  branches. This report did not read which single-branch tests failed, so it cannot say whether any of the baseline's
  ten failed once.
- **Is the rerun rate down?** It held flat. Runs that passed on a rerun went from 10% to 9%, the floor of the flake
  rate. The first-try failure rate, its ceiling, went from 43% to 44%. The drop from the baseline held, and nothing
  fell further.
- **Where do the remaining failures sit?** Mostly in a branch's own work. 19 of the 24 failed first tries are the
  branch's own failure or a job that named no test. Failed tests in the slowest package targets:
  `BrowserAppletTests` 3, `TextViewerAppletTests` 2, and one each in `WindowKitTests`, `ExecDriverTests`,
  `ScriptHostTests`, and `ImageViewerAppletTests`. That names 9 of the 21 distinct failing tests. The script does
  not say where the other 12 sit.
- **Is the sample different?** Not much from the second window. This window holds 54 runs across 35 pull requests,
  about 1.5 runs each, the same ratio as the second window's 61 across 41.

## What got slower

Run cost rose, and wall time did not. A run that passes first try takes a median of 39.2 minutes of wall time, against
39.4. It now costs a median of 141 macOS runner minutes, up from 110.

The package job is two jobs throughout this window. The split merged to `main` on 2026-12-11, before the window
starts. So a passing `package` job here is one half, at a median of 26.3 minutes, and two of them run in each run. The
drop from 37.6 is the split, not faster tests. Median package test time on CI is 2,088 s, from 6 logs, against 1,618 s
from 13.

A passing `app` shard takes a median of 28.8 minutes, up from 24.1. The two package halves and the longer shards
together account for the rise in runner minutes per run.

The p90 of 604.9 minutes from first start to green comes from 5 runs. At that count, one slow rerun sets the p90.

## Selecting package tests by reach

The baseline asked whether running only the test targets a change can reach is worth a proposal. It set the bar:
first-try failures stay high and still cluster in targets most pull requests do not reach.

| Measure | Baseline | Second | Third |
| --- | --- | --- | --- |
| Package test seconds a pull request would skip, median | 28% of about 1,337 s | 17% of 1,618 s | 0% of 2,088 s |
| Pull requests that change a build-wide file, and so run everything | 11 of 34 | 17 of 41 | 19 of 35 |

| Test target | Seconds | Failed tests | Pull requests that still run it |
| --- | --- | --- | --- |
| `BrowserAppletTests` | 586 | 3 | 23 of 35 |
| `WindowKitTests` | 529 | 1 | 26 of 35 |
| `BrowserInspectorTests` | 195 | 0 | 19 of 35 |
| `TextViewerAppletTests` | 195 | 2 | 23 of 35 |
| `ExecDriverTests` | 107 | 1 | 20 of 35 |
| `ScriptHostTests` | 92 | 1 | 21 of 35 |
| `ImageViewerAppletTests` | 85 | 1 | 20 of 35 |
| `MapViewerAppletTests` | 45 | 0 | 19 of 35 |

The bar is not met. More than half the pull requests changed a build-wide file, so the median pull request would skip
nothing. The target with the most failures still runs on 23 of 35 pull requests. The case for selection is weaker
again than in the second window.

## What this leaves

- The flake rate did not move. The fixes that brought it down from the baseline held, and no new test failed on two
  branches. Nothing here asks for a new proposal.
- The growing cost is runner minutes, not reruns. `spec/reports/20261205-ci-package-job-speed.md` tracks the package
  job against its time limit.
- The check in `scripts/ci-waiting-evidence.sh` now starts at this window's end, 2026-12-21 05:44:40 UTC, and names
  this report as the one to compare with. A fourth measurement after 50 more runs would show whether 44% is the floor
  the current suite settles at, or whether it moves. Remove the check when nothing is left to watch.

## Limits of the numbers

The baseline's limits apply unchanged. Three more apply here:

- The script printed no list of single-branch failing tests, so this report names targets, not tests.
- The failed tests it names by target cover only the eight slowest package targets, 9 of the 21.
- The median package test time comes from 6 logs, against 13 in the second window.
