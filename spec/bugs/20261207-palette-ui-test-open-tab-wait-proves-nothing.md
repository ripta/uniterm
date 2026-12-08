# The palette UI tests' wait for a new tab's prompt may pass on the first tab's prompt

**Status:** open
**Observed:** 2026-12-07, while diagnosing a failure of `CommandPaletteUITests.testAProgramTitleShowsNeutralizedAsATab`
**Validation:** not confirmed. Two runs show the helper returning in about 0.2 s. Which tab's text the query read was
not checked.

## Observed

`CommandPaletteUITests.openTab` types Cmd-T, then waits for the terminal's text to contain `"% "`. Its doc says it
"waits for its shell to show a prompt". In two test runs of one full `make test-app` run, the helper returned about
0.2 s after Cmd-T. A new shell rarely shows a prompt that fast. The query may have matched the first tab's terminal,
whose prompt was already on screen.

If so, the wait proves nothing about the new tab. A test that types right after it can type into a shell that is not
ready.

This did not cause the failure that led here. That failure had hardware keys in the terminal before the test typed. See
the 2026-12-07 sighting in `spec/flaky-tests.md`.

## Cause

`UITests/CommandPaletteUITests.swift:327`. The helper queries `mainWindow(in: app).textViews["terminal"]`. Every
terminal tab's view carries that identifier. Whether the query resolves to the new tab's view, or to the old one while
the new one is still being built, is not known.

## Repro

Not reproduced. To check it: in `openTab`, record the terminal's text when the wait returns, in a test whose first tab
holds a distinct marker line. Expected: the text is the new tab's, with no marker. A bug shows the marker.

## Fix

Wait on a signal that belongs to the new tab. The tab bar's `tab-1` element appearing and being selected is one. A
prompt in a terminal whose text lacks the first tab's marker is another. The fix follows `spec/flaky-tests.md`: no
retry, no longer wait, no weaker assertion.
