# Work-queue run: UTERM-058 M1-M3, palette tab work off the main thread

Third row of the run that began 2026-12-08. The run state and the held rows are in
[the first row's report](20261208-uterm-068-m1-m4-browser-content-blocking.md). The user added this row on
2026-12-09 and approved a plan addendum for it.

Row base: the snip commit after "Mark the terminal change check work implemented".

## Plan for the row

- **M1** records three costs at 1,000 and 10,000 tabs in a release build, with a gated test and a make target. It
  changes no product code and cannot cancel M2 or M3.
- **M2** makes every tab report name what changed, with one change type in AppletKit. The terminal gains an ID map
  with one owner.
- **M3** moves tab ranking to an index on a serial queue, fed by M2's reports.

Check scope: `make lint`, `make check`, `make test-package` each milestone. M1 adds its release-build cost target.
M2 adds `make test-app-select UI_TESTS='TabsUITests CommandPaletteUITests'`. M3 adds
`make test-app-select UI_TESTS='CommandPaletteUITests DockedPaletteUITests TabsUITests'`. No shared UI helper
changes, so no full UI suite.

## Best guesses from the addendum

- **The palette list still holds still.** M3 says a background change re-ranks the list, and a closed tab leaves it.
  The user's later decision in UTERM-061, "The palette list holds still", says a change the user did not cause never
  adds, removes, or reorders rows. The later decision wins. M3 is amended: the index and ranking move off the main
  thread, the worker updates rows in place, and the list re-ranks only when the user types. If wrong, M3's
  background re-rank checks come back as written.
- **M2 replaces the per-report walk that forgets closed tabs' identities.** A later commit fixed that bug by diffing
  every tab at each report, which this proposal rejected. M2 drops identities from the reported remove. Its check
  wording about "a number never issued before" is amended, since identities are random now.
- **M2 also removes the terminal's sync walk in `publishedTabs`.** The check "reads by ID with no scan" cannot pass
  with it.
- **M3 also fixes the tab-menu availability checks that copy every tab per keystroke.** The check "typing one
  character walks no tabs on the main thread" cannot pass with them.
- **10,000-tab tests run in the gated cost tier**, since a debug build may pass the package runner's 120 s limit.

## M1: Measure the palette's tab work

Commit: "Measure what the palette's tab work costs at 1,000 and 10,000 tabs".

### What was built

A gated cost test, `PaletteCostTests`, and a `make palette-cost` target. The test puts a real browser pane of 1,000
or 10,000 tabs in a real window and times the palette's own code. No product code changed. A test fixture gained
one optional parameter.

### Numbers

Apple silicon, 14 cores, 36 GiB, macOS 26.7.3. `caffeinate -dimsu make palette-cost`, three separate processes,
seven samples a row in each. Median of the three medians, in ms of main thread:

| | 1,000 tabs | 10,000 tabs |
|---|---|---|
| Rebuild, empty query | 3.81 | 36.0 |
| Rebuild, one-letter query | 4.52 | 43.9 |
| One keystroke | 5.00 | 47.1 |
| Background retitle, report to the window | 0.12 | 1.03 |
| Background retitle, the wake that lists every tab | 4.03 | 39.9 |
| Per second at 10 retitles a second, derived | 41.5 | 409 |

The per-second row is derived from the medians and not timed. Wakes coalesce to at most ten a second. Listing the
tabs dominates: about 36 of 44 ms at 10,000 tabs. Ranking is about 8 ms.

### Checks and scope

Scope as planned. `make fmt`, `make lint`, `make check` passed. The full `make test-package` passed, and the cost
test skipped in it. `make palette-cost` passed three times. No UI classes.

### Best guesses and deviations

- **An optimized test build, not a release build.** The target builds with `-O` in the debug configuration, as
  `map-cost` and `page-draw-cost` do. The check's text is amended. M3's comparison must use the same target.
- **A title change with no page.** A restored background tab has no page. The test moves the tab's published entry
  off its title and calls the applet's own refresh, which is the function a page title change calls.
- **"One rebuild"** is read as one `refreshCommandPalette()`.

### Review findings

- Fixed: a doc comment sat on the wrong type; As built misdescribed the scratch path.
- Amended: the proposal's rationale said moving the match and the sort bounds the cost per keystroke. The numbers
  show the per-tab listing dominates, so the sentence now names it. The design already keeps the listing off the
  main thread, so the plan does not change.
- Clean: the retitle path matches a real title change; the derived formula matches the code's coalescing; the gate
  skips before any fixture is built.
- ADR check: no ADR touched. The proposal's two ADR-08 deviations still read true.

### Left open

- The implementer's `sysctl` and `sw_vers` calls sat on a permission prompt for 50 minutes. The coordinator stopped
  the agent and resumed it without them. The machine line comes from `ProcessInfo` inside the test.
- The window builds a set of every tab ID on each report, about 1 ms at 10,000 tabs. M2 removes it.
