# The CI first-try report leaves unmerged pull requests out of its test selection estimate

**Status:** fixed 2026-12-29
**Fixed:** 2026-12-29
**Estimate:** small; no open design decisions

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

## Fix note

`scripts/ci-first-try-report.py` reads `pulls?state=all` and matches each run by head repository, head branch, and the time
the pull request was open. The selection estimate now covers unmerged pull requests, and the report prints how many runs
matched none. The list's saved answers are named by `--until`. The regression test is in the first-try report section of
`scripts/test-ci.sh`.

## Triage, 2026-12-29

The bug still reproduces. It is a bug of low severity.

### Is it a bug?

Yes. The report's other numbers count every pull request run, merged or not. The selection estimate is meant to cover
the pull requests behind those runs. It is built from each run's head commit, and nothing says it covers only merged
ones. Which ones it drops depends on what GitHub answers for a commit, not on a rule.

The module docstring of `scripts/ci-first-try-report.py` says "Finished runs never change, so each answer is kept under
.build and read once." A commit's pull request list does change, and the script keeps it too.

The case for harmless is that the line states its own count, and that the numbers barely move. The count is right about
what was read, but it does not say that anything was left out. Past reports quote it as the number of pull requests
in the window.

### What was run

- On 2026-12-29, `commits/<sha>/pulls` for the head of #339, open from a fork, answered `[]`. The repro above now
  answers `[323]`, since #323 has merged.
- The report was run over four windows with a copy of the saved answers. It was run again with each run matched to its
  pull request by head repository, head branch, and the time the pull request was open.

| Window ends      | Counted | By branch | Left out   | Build-wide       | Median share skipped |
|------------------|---------|-----------|------------|------------------|----------------------|
| 2026-12-05 19:08 | 34      | 36        | #179, #181 | 11, then 13      | 19%, unchanged       |
| 2026-12-12 01:19 | 42      | 43        | #244       | 17, then 18      | 16%, unchanged       |
| 2026-12-21 05:44 | 36      | 37        | #283       | 19, then 20      | 0%, unchanged        |
| 2026-12-29 09:50 | 29      | 29        | none       | 18               | 0%                   |

No run was left without a pull request, and none matched two.

#244 merged. Its only run that ran the test jobs was on a head that was later replaced, and GitHub answers `[]` for that
head. So merged pull requests are left out too.

### Fix shape

- Match as in "Fix" above, from `pulls?state=all`, and only a pull request that was open when the run was created. A
  branch name is reused: #321 and #322 share one.
- Print how many runs matched no pull request, as the report already does for logs GitHub no longer serves. A deleted
  fork leaves no head repository to match. That case was not seen.
- Test in the first-try report section of `scripts/test-ci.sh`. Its fake `gh` answers `pulls?state=all` with a closed,
  unmerged pull request and two that share a branch. Its `commits/<sha>/pulls` answers `[]`. Expect the right count in
  "over N pull requests".
