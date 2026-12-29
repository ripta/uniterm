# The first-try report can crash when no run matches a pull request

**Status:** open
**Validation:** traced through the code, not run

## Observed

`main` in `scripts/ci-first-try-report.py` takes `statistics.median` of the share each pull request would skip,
whenever it has package test times. With no matched pull request the list is empty, and `statistics.median` raises
`StatisticsError`. The report ends in a traceback, after most of its lines are printed.

## Who hits it

Nobody so far. It takes a window with package times in which every run comes from a deleted fork, or has no pull request.

## Fix

Print the line only when a pull request matched. The fixtures in `scripts/test-ci.sh` can drive it.
