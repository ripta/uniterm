# The first-try report measures package tests from half a job

**Status:** open
**Validation:** confirmed on 2026-12-29 by running the script's totals over saved CI logs

## Observed

`scripts/ci-first-try-report.py` takes package test times from failed package jobs, and keeps a log only when its tests
total more than 900 seconds. The rule is meant to drop a job that stopped early. Since "Split CI's package tests into
two jobs by test target", each log holds one half, and the rule fails both ways:

- It drops whole logs. Six of seven saved logs of half 0, from 2026-12-18 to 2026-12-20, total 694 to 793 seconds. All
  six are dropped.
- It keeps a log that was cut off. One totals 939 seconds and has no closing line.

## What it distorts

- `spec/reports/20261220-ci-first-try-third-measurement.md` gives `BrowserAppletTests` 586 seconds, from one log. The
  median of the seven is 417 seconds, so the figure is about 40% too high. Its total of 2,088 seconds is too high too.
- In the window that ends on 2026-12-29, no log of half 0 passes. Each of its targets counts as 0 seconds and drops out
  of the list of slowest targets. The share a pull request would skip comes from half 1 alone.
- "From N logs" counts the logs of whichever target comes first, so it can describe one half only.

The median share skipped, 0%, probably holds, since more than half the pull requests run everything.

## Fix

Keep a log when XCTest's `Selected tests` suite finished, not by a number of seconds. That much has one right answer.

The rest is a decision for the user, since a window can then still hold no whole log of one half:

1. Read passing jobs' logs too. Every window then has times, and they no longer compare with the older reports.
2. Print "no time" for a target that has none, and never 0 seconds.

UTERM-088 M2 plans recorded package test times with a refresh command, which may supply them instead.
