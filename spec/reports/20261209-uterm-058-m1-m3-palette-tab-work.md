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

## M2: The tab report names what changed

Commit: "Name what changed in every tab report".

### What was built

- `AppletTabChange` in AppletKit: one value that can carry a whole-list flag, removed IDs, inserted ranges, changed
  IDs, and a selection move. `appletTabsDidChange` requires one. A consumer applies removes, then inserts by
  position, then changes by ID.
- The shared tab store journals its own writes. An applet drains the journal right before it sends the report.
- The terminal has one owner for its tab list and its ID map, with one write path. Its walk of every tab at each
  read of the published list is gone.
- The window drops identities from a reported remove by key, through a per-pane index. It no longer compares every
  tab at each report.
- A reader, `PaneTabUpdate`, and a sink exist for M3. Production leaves the sink unset.
- `TabReportReplayer` in the test support rebuilds a pane's list from reports alone. The viewer tabs row can reuse
  it.

A window report at 10,000 tabs costs 0.12 ms, against 1.03 ms in M1.

### Checks and scope

Scope as planned, and no file under `UITests/` changed. After the last edit: `make fmt`, `make lint`, the full
`make test-package` with 6,623 tests and no failure, and `TabsUITests` with `CommandPaletteUITests`, 31 tests and no
failure. `make check` passed before the last test-only edit. `make palette-cost` ran before the review fixes.

### Best guesses and deviations

- **One report carries several forms.** The questions applet swaps its placeholder for its first question in one
  step. A single-form value cannot say that. If wrong, the type becomes an enum with a replace case.
- **The store journals, and the applet drains.** The proposal rejected observing each entry's setter. The journal
  has no callbacks, nothing fires mid-pass, and the store is the one writer. Details and pane-level events are
  still marked by the applet. If wrong, applets build each value by hand.
- **A whole-list report prunes identities for its pane only.** If wrong, stale identities stay until the pane
  closes.
- **A terminal multi-close sends one remove per tab.** Batching would change the closed-tab record's indexes.
- **The terminal's start reports only the tabs it dropped.** The whole-list form is kept for an authority change.
- **Twelve passages of the proposal were amended** where the code had moved: script tab numbers are identities
  now, the terminal has no bulk open, and a background retitle no longer re-ranks.
- **UTERM-053 was left unedited.** It is frozen, and its text is still true in substance.
- **Not built from the lookahead plan:** a cap that collapses a large journal to the whole list. The journal is
  bounded by the tab count at the last drain plus the current count. A reader's cost follows the removed count.
- **Left as they are:** by-ID scans in window scripting, go-to, the control handlers, and the pane picker. No M2
  check needs them. M3 takes the ones on the keystroke path.

### Review findings

- No correctness defect. The reviewer traced every write path of the journal, the terminal's table, and the
  identity index.
- Fixed: the browser and the questions applet drained the journal a few calls before the send. A callback that
  re-entered could send its report first. The drain now sits right before the send. A new test fails on the old
  order for the questions applet. The browser has no seam to re-enter, so its change is pinned, not proven.
- Fixed: long lines, two Decision Log changes with no prior meaning, and three claims stated too strongly: the
  journal's bound, "never reissued" for identities, and "the applet cannot name the wrong tab".
- Fixed: a read-count test with a loose bound now asserts equal reads at 100 and 1,000 tabs.
- Traced, not confirmed: a terminal's pending program changing a directory with no report. The value written is
  equal, so nothing is marked.
- Kept: the browser's refresh still takes a full declaration, though only its changed IDs drive work. Call sites
  read better, and the debug check uses the rest.
- ADR check: no conflict. ADR-08's two declared deviations still read true.

### Left open

- The window reads 13 entries per pair of reports at 10 tabs and 17 at 100 and 1,000. It is flat after, so it is
  not a scan. The cause of the step is not traced.
- Seven older lines in the proposal run past 120 columns. The run did not touch them.
