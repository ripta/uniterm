# The stopped-page reload test fails once in a full `BrowserPageUITests` run

**Status:** open, not confirmed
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
