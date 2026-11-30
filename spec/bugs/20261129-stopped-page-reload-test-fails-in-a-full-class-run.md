# The stopped-page reload test fails once in a full `BrowserPageUITests` run

**Status:** open, not confirmed
**Triaged:** 2026-11-30 (not reproducible in 18 runs; diagnostics added; see investigation notes)
**Observed:** 2026-11-29, during a run of the whole `BrowserPageUITests` class
**Validation:** not confirmed. It failed once and passed alone right after.

## Observed

`BrowserPageUITests.testAStoppedPageShowsItsMessageWideAndNarrowAndReloadsLight` failed with `Reload never asked for the
page again` at `BrowserPageUITests.swift:517`. The class run held 8 tests and took 128 s. The other 7 passed. The run's
change touched only the browser's context menu for Download Linked File. The test passed alone right after, in 8.4 s.

## Suspected cause

Not traced. Another session's UI run may have held the screen, though the Makefile's lock makes that unlikely. The
test may also depend on an earlier test's state or on timing under a longer class run.

## Next step

Run the whole class several times and note whether the failure recurs, and after which test.

## Investigation notes

Triage run on 2026-11-30.

- It did not reproduce in 18 runs: once alone, two runs of the whole class, and 15 repeats of the test with
  `-test-iterations 15 -run-tests-until-failure`.
- The fixture server sends `Cache-Control: no-store`, so a cached reload does not explain the missing request.
- In the failing run, the Reload click came at 23:00:03. XCTest then waited 5.4 s for the app to go idle. WebKit's
  `Loading` and `Process` categories logged nothing for the app from 23:00:01 to 23:00:29. So the click never started a
  load.
- The next test in that run, `testTheDownloadSegmentShowsTheNamePercentAndCountLight`, took 30 s before its first click.
  That points to a stall across the machine, but nothing confirmed it.
- No crash report was written in that window.

The test now attaches diagnostics when Reload never reaches the server. The app's debug hook takes a new
`describe-web-views` request and writes each web view's address, load state, progress, content process, and history
counts. The test attaches that text and a window screenshot, prints the text, and says whether the stopped heading
still shows. No assertion or timeout changed. A forced failure showed the attachment works.

Next step: when it fails again, read the attachment. A heading that still shows with no new view means the click never
reached the tab. A new view with no load means the tab's reload took a branch that loads nothing.
