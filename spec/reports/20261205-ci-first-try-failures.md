# CI first-try failures

<!-- session-report owner: CI timing and flake review on agent/petunia, 2026-12-05 -->

This report records how often a pull request's CI run failed on its first attempt, what failed, and what a retry
cost. It is the baseline for a second measurement. It also records why two ideas were not taken up, and what would
change that.

## How to measure again

```sh
make ci-first-try-report SINCE=2026-12-05T19:08:00Z
```

`UNTIL` ends the window, and defaults to now. The baseline below came from
`SINCE=2026-12-01T00:00:00Z UNTIL=2026-12-05T19:08:00Z`. The command reads GitHub, so it needs the sandbox off.

The script keeps each answer under `.build/ci-first-try-report`. When GitHub fails a request, the script stops, and
a second run resumes from what it kept. The script has no fixture test.

`make ci-waiting-evidence` counts the pull request runs since the baseline's end. It prints FIRED once 50 have
finished. Every `/work-queue` plan runs that command, so the reminder needs nobody to remember it.

Measure soon after the check fires. GitHub stops serving old job logs, and the failing tests come from those logs.

## What is counted

- The unit is a run: one push to a pull request. Its first try is attempt 1.
- A retry is a rerun of the same commit, which GitHub records as a later attempt of the same run.
- A failure fixed by a new push is a new run, not a retry.
- A run that changed only documents skips the test jobs, and is left out.
- This is not the first-try rate in the coding standards' `testing.md`. That one counts only a pull request's first
  commit, so the two numbers do not compare.

## Baseline

The window is 2026-12-01 00:00 UTC to 2026-12-05 19:08 UTC. It holds 63 runs across 34 pull requests.

| Measure | Value |
| --- | --- |
| Runs whose first try failed | 45 of 63, 71% |
| Runs that failed and then passed on a rerun of the same commit | 17 of 63, 27% |
| Runs that ended green | 35 |
| Attempts those 35 took | 18 took one, 10 took two, 6 took three, 1 took four |
| Runs that ended failed or cancelled | 23 failed, 5 cancelled |

The median green run took no retry, but only 18 of 35 passed first try.

| Minutes | Median | p90 |
| --- | --- | --- |
| Wall time of a run that passed first try | 33.2 | 47.3 |
| macOS runner minutes of a run that passed first try | 88.4 | 100.0 |
| A passing `package` job | 31.7 | 35.0 |
| A passing `app` shard | 18.1 | 21.9 |
| Wall time of one rerun | 25.6 | 36.7 |
| macOS runner minutes of one rerun | 30.9 | 74.1 |
| First start to green, for a run that needed a rerun | 77.9 | 174.4 |

The runs used 6,420 macOS runner minutes. Reruns took 18% of them, and jobs that failed took 23%. The repo is
public, so the cost is time, not money.

### What failed

The 61 failed jobs named 52 distinct tests. Ten tests failed on two or more branches.

| Failed jobs | Branches | Test | State on 2026-12-05 |
| --- | --- | --- | --- |
| 5 | 5 | `BrowserPageUITests.testASiteLoginSurvivesAQuitAndARelaunch` | fixed, awaiting clean runs |
| 5 | 4 | `BrowserInputTests.testTypedTextEntersAFieldThroughTrustedKeyEvents` | unresolved, traced |
| 5 | 4 | `ControllerRunTests.testANativeEntryThatLoadsOutsideCodeIsRefusedBeforeItRuns` | fixed, awaiting clean runs |
| 4 | 3 | `BrowserEventsTests.testAThousandIframesNeverPushAReplyPastTheCapOrBlockTheMainThread` | fixed, awaiting clean runs |
| 3 | 3 | `TextAsideLoadTests.testAReloadOfTheOldFileDuringAnAsideLoadNeitherDropsNorCommitsIt` | unresolved, traced |
| 3 | 3 | `BrowserNetworkTests.testFourTabsStayInsideTheRunBudget` | unresolved, traced |
| 3 | 3 | `SlideImageTests.testEveryImageThatCannotBeShownLooksLikeAMissingOne` | unresolved, traced |
| 2 | 2 | `MapCaptureTests.testAPinInTheImageIsTheLiveMarkerAtItsPlace` | not read |
| 2 | 2 | `BrowserInputTests.testASynthesizedClickOnADownloadLinkNeverCountsTowardTheQuestion` | not read |
| 2 | 2 | `MessageHistoryUITests.testFocusMessageHistoryDrivesARowCursorWithRealKeys` | not read |

The states come from each test's entry in `spec/flaky-tests.md`.

Two more groups failed on several pushes of one branch each: three `SlideStyleTests` on the slide layout branch, and
two `PresentationUITests` on the presenter branch. Both passed locally. The slide tests failed because the CI Mac
shows legacy scroll bars. The presenter tests failed because the keyboard focus mark lagged on the runner. Both have
fixes awaiting clean runs.

The script sorts the 45 failed first tries by a fixed rule:

| Kind | Runs | Rule |
| --- | --- | --- |
| Proven flake | 17 | The same commit passed on a rerun |
| Likely flake | 4 | The run ended failed, and every test it failed also failed on another branch |
| The branch's own failure | 24 | It failed a test no other branch failed, or a job that named no test |

The third group is not all real defects. It holds the slide and presenter failures above, which only CI showed. It
also holds one run of an experiment that ran the package tests in parallel, which overloaded the runner.

Only one failure in the window was certain to fail in a local run of seconds:
`PrivateCapabilityTests.testTheCommittedDigestMatchesTheModulesSources`. A local scoped run takes a median of 15 s for
package tests and 37 s for UI tests, from 200 passing runs of each on one machine.

## Two ideas not taken up

### A proposal to fix the top flakes

Most of that work had landed by the end of the window. The four unresolved tests above each wait on a new CI sighting,
and no run may repeat a test to force one. `CLAUDE.md` already asks for a flake to be fixed when CI sees it.

### Running only the package test targets a change can reach

The script maps each pull request's changed files onto the target graph in `Package.swift`. A test target runs when
it depends on a changed target.

| Measure | Value |
| --- | --- |
| Package test seconds a pull request would skip, median | 28% of about 1,337 s |
| Pull requests that change a build-wide file, and so run everything | 11 of 34 |

| Test target | Seconds | Failed tests | Pull requests that still run it |
| --- | --- | --- | --- |
| `BrowserAppletTests` | 382 | 27 | 24 of 34 |
| `WindowKitTests` | 234 | 3 | 27 of 34 |
| `BrowserInspectorTests` | 186 | 5 | 13 of 34 |
| `TextViewerAppletTests` | 120 | 19 | 22 of 34 |
| `ImageViewerAppletTests` | 78 | 2 | 18 of 34 |
| `ExecDriverTests` | 75 | 0 | 19 of 34 |
| `ScriptHostTests` | 74 | 6 | 22 of 34 |
| `MapViewerAppletTests` | 44 | 3 | 19 of 34 |

- The flakiest target, `BrowserAppletTests`, would still run on 71% of pull requests.
- The `package` job would drop by about 6 minutes on the median pull request. The UI shards take 18 to 22 minutes, so
  a run would end at most about 10 minutes sooner.
- CI would gate on a graph that misses tests that start a helper process or read a data file. Main would need a full
  run to catch a miss.

Selecting UI tests the same way is not sound. Every UI test launches the whole app.

## What to look for next time

Compare the second measurement with the baseline tables above.

- **Did the fixes hold?** The tests marked "fixed, awaiting clean runs" should be gone from the list of tests that
  failed on two or more branches.
- **Is the rerun rate down?** The 27% of runs that passed on a rerun is the floor of the flake rate. The 71% first-try
  rate is its ceiling.
- **Where do the remaining failures sit?** Read the last table of the script's output. Selecting package tests by
  reach is worth a proposal only if first-try failures stay high and still cluster in targets that most pull requests
  do not reach.
- **Is the sample different?** This window was mostly one landing run of many small pull requests. A window of
  feature work will touch other targets.

After the second measurement, move `remeasure_since` in `scripts/ci-waiting-evidence.sh` to the new window's end, or
remove the check when nothing is left to watch.

## Limits of the numbers

- A rerun of the failed jobs lists the jobs it carried over again, with a new id and the new attempt's number. The
  script tells them apart by name and times. A count that does not is too high.
- Test seconds come from the logs of failed `package` jobs, because passing jobs were not downloaded. A failing test
  that waits out its timeout inflates its target.
- A change under `scripts/`, the `Makefile`, or the CI files counts as reaching every test target. That is
  conservative. Without those 11 pull requests, the share skipped is larger.
- The target graph is the one in the checkout that runs the script, not the one each pull request had.
- The window also holds two closed CI experiments, one that ran the package tests in parallel and one that split them
  into two jobs.
