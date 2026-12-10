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

## M3: The palette ranks tabs off the main thread

Commit: "Rank the palette's tabs off the main thread".

### What was built

- The window keeps an index of every pane's tabs for its life. A worker on one serial queue owns it. M2's reports
  feed it.
- A keystroke sends a query to the worker. The worker lists, neutralizes, and ranks. Stale replies are dropped by
  generation.
- The list holds still. The worker keeps the ranking of the last typed query. A background change updates a row
  where it stands. A closed tab's row stays and says it has closed when chosen.
- The view holds a page of 200 rows and fetches more near the end. Keys pressed while a reply is pending queue up
  and replay. A spinner shows when a reply is 0.25 s overdue.
- Go-to links are built when the palette shows, and again only when the target tab's markers or the selection
  change.
- The tab menu's availability checks, go-to's owner lookups, and the control handler's source-tab check read by ID.

### Numbers

`caffeinate -dimsu make palette-cost`, three processes, median of medians, ms of main thread at 10,000 tabs:

| | M1 | M3 |
|---|---|---|
| Rebuild | 36.0 | 0.057 |
| One keystroke | 47.1 | 0.28 |
| A background retitle's update | 39.9 | 0.030 |
| A report to the window | 1.03 | 0.016 |
| Per second at 10 retitles a second, derived | 409 | 0.40 |

The rows changed meaning. M1 timed a synchronous rebuild. M3 times the main thread's send plus its apply of the
reply. The worker's ranking is its own row: 0.48 ms at 1,000 tabs and 4.52 ms at 10,000.

### Checks and scope

Scope as planned, and no file under `UITests/` changed. After the last edit: `make fmt`, `make lint`,
`make check`, and the full `make test-package` with 6,681 tests and no failure.

**UI classes not run on the final tree.** `CommandPaletteUITests`, `DockedPaletteUITests`, and `TabsUITests` passed
with 40 tests before the review fixes. After the fixes the run could not start, three times: "Timed out while
enabling automation mode". No test ran. The fixes changed two things those classes reach: a seam for the near-end
fetch with the same production behavior, and a narrower trigger for rebuilding go-to links.

### Best guesses and deviations

- **Eleven checks and three design passages amended to UTERM-061's "the palette list holds still".** If wrong, the
  worker re-ranks on every index change, as M3 first said.
- **The fake applet in the window tests now reports its changes.** An index fed by reports would be stale without
  it. No existing test's expected count changed.
- **Go-to links are cached.** One walk of a controller's tabs stays at show. It is declared under ADR Deviations
  and filed as `spec/bugs/20261209-palette-go-tos-walk-every-tab-of-controlled-panes.md`. The full fix needs an
  index shared across windows.
- **Page size 200**, not the plan's 50, so every command fits on the first page.
- **Up on the first row still wraps to the last.** It fetches the whole ranking once.
- **A text change clears every queued key.** A Return pressed before it runs nothing.
- **A report for a pane not yet ingested ingests it.**
- **A controller-only refresh returns rows only when a controller row left.**
- **The cost rows changed meaning**, as above.

### Review findings

- Traced clean: holds still, generations, thread safety, the re-read protocol, the key queue, the go-to recheck at
  choose.
- Fixed: a check with no test, for a click outside the palette. Two tests that ended on "the palette is hidden",
  which any choice satisfies. A join test that compared a count and not the ranking. A test that did not show the
  main thread neutralized nothing. Six more tests strengthened the same way, one of which never tested its swap.
- Fixed: ADR-08 deviation 2 now names any whole-list report, since each reads its pane on the main thread.
- Fixed: a Decision Log entry spoke for the user. It now cites the run's approved plan.
- Confirmed by trace and fixed: any change to the selected tab rebuilt the go-to links at each wake. A title
  cannot change a link, so only a marker change does now. The test was not run against the old trigger, so it pins
  the fix and not the bug.
- Fixed: the near-end fetch hopped on the real run loop. It goes through an injected seam now.
- ADR candidate "a list that holds still while a worker ranks": declined. It applies ADR-08 and restates UTERM-061.

### Left to the user

- **The pending spinner's look, in light and dark.** No UI test can catch it without a new hook in product code,
  since the worker answers in under a frame.
- The three UI classes on the final tree.
- Freeze hunks in UTERM-003, UTERM-017, and UTERM-042 with origin `other`. The run did not make them.

## Row review

Commit: "Report a restored program's run, and correct the palette work's record". Then "Mark the palette tab work
implemented".

A fresh reviewer read the three commits as one change, with an ADR check beside it.

- Traced clean: every applet's real report sequences leave the index equal to its published list. No correct
  report triggers a re-read. No path sends two reports for one pane out of order. UTERM-061 has no diff in the row.
- Not confirmed, guarded anyway: a restored program tab's Run could change its directory with no report after it.
  A new test builds the real fallback case and passed before any change, since that path already reports. The
  write batch in the Run path now ends with a report too. That call has no failing test, because the state cannot
  be built through the applet's inputs.
- Removed: a merge function on the change type that no product code called.
- Fixed: one more by-ID read, in window scripting's tab facts. With it, the bug
  `20261122-palette-rebuild-walks-every-tab` is fixed in full and marked so.
- Fixed in the proposal before it froze: a pointer to a passage that was only in this report; one decline entry
  with no best-guess tag; a rationale that still called in-place updates rejected; "bulk open" named as an ingest;
  the whole-list form described too narrowly; M1's numbers with no warning that M3's rows mean something else.
- Corrected: the derived per-second figure at 10 retitles a second is 0.46 ms, not 0.40. The first figure left out
  the main thread's apply. The cost test's derived line had the same gap.
- Fixed: the `palette-cost` comment and help text in the Makefile described the old synchronous rebuild.
- ADR check: no conflict, and no ADR file changed.

Checks after the fixes: `make fmt`, `make lint`, `make check`, the full `make test-package` with 6,679 tests and no
failure, and `CommandPaletteUITests`, `DockedPaletteUITests`, `TabsUITests` with 40 tests and no failure. The UI
run started this time, so the three classes have now passed on the row's final tree.

### For a hand check

Only a real run shows these:

- The pending spinner at the field's trailing edge, in light and dark, and what VoiceOver says.
- Keys typed fast into the real field while a reply is pending.
- Scroll and selection position after more rows are fetched in a long list.
- A controller tab's go-to rows, which now hold until the next show or marker change.
