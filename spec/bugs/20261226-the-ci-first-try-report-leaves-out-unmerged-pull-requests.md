# The CI first-try report leaves unmerged pull requests out of its test selection estimate

**Status:** open

## Observed

`scripts/ci-first-try-report.py` prints "Package test selection by the target graph, over N pull requests". N counts only
the pull requests that GitHub names for a run's head commit. It leaves out open ones, and ones closed without merging.
Their runs still count in the rest of the report, so the estimate covers fewer pull requests than the runs do. The
report does not say so.

## Cause

`main` in `scripts/ci-first-try-report.py` finds each run's pull request with `commits/<sha>/pulls`. For these pull
requests GitHub answers that call with an empty list.

The script keeps each answer in `pulls-of-<sha>.json`. An empty answer saved while a pull request was open is read again
after it merges, so a later report from the same cache leaves it out too.

"Rerun unstarted CI jobs on PRs from forks too" fixed the same lookup in `scripts/ci-rerun-unstarted.sh`.

## Repro

```sh
gh api repos/space-armada/uniterm/pulls/323 --jq .head.sha
gh api repos/space-armada/uniterm/commits/<that sha>/pulls --jq '[.[].number]'
```

Run while #323 is open. Expected `[323]`. Actual `[]`.

On 2026-12-26 the call was empty for the heads of #323, which was open, and #283, #320, #321, and #322, which were closed
without merging. It named #324 for two of its heads after that one merged. How far this moves the report's numbers was
not measured.

## Fix

Match each run to its pull request by the run's head repository and head branch, from `pulls?state=all`. A run's head
commit may be an older head of its pull request, so matching on the current head commit alone is not enough. Key the
saved answers by `--until`, as the file lists are.
