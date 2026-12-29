# A skipped test resets a flaky-test streak

**Status:** open
**Validation:** confirmed by running the script's own functions over CI logs in its cache on 2026-12-28

## Observed

`outcomes` in `scripts/flaky-clean-runs.py` reads `started`, `passed`, and `failed` lines only. A test that skips logs
`started` and then `skipped`, so its last word stays `started`. The count then reports "started and never finished" and
sets the streak back to 0.

## Who hits it

No entry has hit it yet. One entry with a Count line can: `BrowserFullscreenUITests` skips when WebKit starts no GPU
process, and its test
`testAPageThatClosesInFullscreenWhileTheAppIsHiddenCrashesNothing` has a Count line. Its cached runs held 39 passes, 4
failures, and no skip. `BrowserRemoteUITests.testAPausedPageShowsACardAndResumeClearsIt` has no Count line, and 44
cached logs of it read this way.

## Expected

A skip changes nothing. It is not a clean run, since a clean run needs every test to pass. It did finish, so it is not
a test that was cut off either. "Rule" in `spec/flaky-tests.md` does not name this case.

## Fix

Read `skipped` in `outcomes`, and treat a run with a skip and no failure as neutral. Add one line on it to "Rule" in
`spec/flaky-tests.md`. The regression test is one more counter case in `scripts/test-ci.sh`.
