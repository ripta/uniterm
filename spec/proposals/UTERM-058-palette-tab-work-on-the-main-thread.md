# UTERM-058: The Palette's Tab Work on the Main Thread

**Status:** implemented
**Created:** 2026-11-23
**Updated:** 2026-12-09

## Dependencies

- UTERM-002, for the command palette and its tab entries
- UTERM-053 M1, for the published tab list's read-through view and its change type. M1 here measures after it lands

## Impacts

- UTERM-053 — "The window's host-side walks stay out of scope, and the palette's cost is filed as a bug". This proposal
  is where the palette's cost lands.
- UTERM-053 — "Scripting's tab lookups need no new contract" adds a check to UTERM-053 M1: the browser's `contains` and
  `selectTab(id:)` resolve through its ID map. "The tab report names what changed by ID" makes the read-through view
  return a tab's details by ID. It also makes the host's change value share UTERM-053's change type, so UTERM-053's
  refresh change names removed tabs by ID instead of by position. UTERM-053 records these amendments in its own
  decisions and Decision Log.
- Bug `20261122-terminal-tab-changes-walk-every-tab` — M2 fixes its lookups by tab ID. Its other walks stay with it.
- Bug `20261123-script-tab-numbers-keep-closed-tabs` — "The tab report names what changed by ID" closes it. A reported
  remove drops the removed tabs' identities. Amended 2026-12-09; see Decision Log. The bug's pane-level half is already
  fixed.
- UTERM-002 — "The palette ranks tabs off the main thread" replaces the live query's walk of the pane tree, and keeps a
  second copy of each tab's derived text. UTERM-002 is implemented, so it is superseded in part, not edited.

## ADR Deviations

- ADR-08, no carve-out: an ingest into the palette's index reads each of a pane's tabs once on the main thread. It runs
  at a pane's first bind, at an applet swap, and at a re-read. A bulk open is an update, which reads the tabs it
  inserts. Each read is linear in the tabs the event brings, and rides on work that is already linear in them. UTERM-053
  declares the applet's own share of that work. This entry covers the window's share. Amended 2026-12-09; see Decision
  Log.
- ADR-08, no carve-out: a pane is read again in full after a pane-level event, such as a terminal's authority change,
  after the index finds its count disagrees with the pane's, after a report names a tab the index lacks, and after any
  whole-list report. The window reads every tab
  of the pane once for each such report, so the cost is linear in the pane's tabs and happens once per report. A
  pane-level event already walks every tab once, per UTERM-053. A count mismatch happens only after an applet reports a
  change wrongly. The terminal's start is no longer such an event, since it reports the tabs it dropped by ID. Today a
  large pane can send a whole-list report from the browser, whose `reconcile` reports a reorder that way, and from the
  terminal, for a pane-level event. The viewers and the Repl send it too, with one or a few tabs. Amended 2026-12-09;
  see Decision Log.
- ADR-08, no carve-out, ended 2026-12-12: the go-to rows for a controller's tabs used to read every tab of each pane
  the controller reaches. Each pane's tab store now indexes its tabs by grant, so the rows read the controller's own
  tabs. Bug `20261209-palette-go-tos-walk-every-tab-of-controlled-panes` is fixed. Added 2026-12-09; see Decision Log.

## Summary

Decide how the command palette lists and filters tabs without main-thread work that grows with the number of tabs.

## Motivation

While the palette shows, every change a pane reports schedules a rebuild. `schedulePaletteRefresh` in
`MainWindowController+Palette.swift` coalesces rebuilds to at most one per 100 ms. It bounds how often a rebuild runs,
not the work in each.

Each rebuild runs `tabCandidates(target:)`. It loops over every pane and every tab of `publishedTabs.all`. It
neutralizes each title and detail, and builds a `PaletteEntry` for each tab. It then builds a `Set` of the live keys to
prune the recency list, and runs `firstIndex` on the recency list once per tab.

Each keystroke runs the same full rebuild, not only a filter. `onQueryChange` calls `refreshCommandPalette`, which calls
`tabCandidates`, and nothing coalesces it. The ranking then matches the query against every candidate and sorts the
matches. A pane tree change also rebuilds at once, from `onTreeChange` in `MainWindowController.swift`. The palette view
scans every entry it is given for the selection.

Some of the cost sits in today's tab list. `AppletTabList.all` copies its tabs at each read, and the terminal's
`publishedTabs` maps every tab at each read. UTERM-053 M1 replaces both with a read-through view.

Choosing a tab, and scripting's tab lookups in `WindowScripting.swift`, scan the published list once per call.

So a background page in a large browser pane that changes its title in a loop costs up to 10 full rebuilds a second,
while the palette shows. Typing costs one more full rebuild per keystroke. A pane has no tab cap, per UTERM-039 and
UTERM-053. Since UTERM-061 the wake updates the rows in place, which lists every tab and ranks none, so the cost is that
listing and not a rebuild. Amended 2026-12-09; see Decision Log.

UTERM-053 kept these walks out of its scope. It rejected bounding the rebuild there as an addition, since that leaves
the per-keystroke filter linear and needs a per-tab change report from every applet to the host.

Filed from bug
[20261122-palette-rebuild-walks-every-tab](../bugs/20261122-palette-rebuild-walks-every-tab.md). The trace was
confirmed against the tree on 2026-11-23. The cost was not measured.

## Design Decisions (Settled)

### Scripting's tab lookups need no new contract

Original question: whether scripting's tab lookups change too. `chooseTab` and scripting's tab lookups scan the
published list once per call. Open: whether they move to the same index, or stay out of scope as one bounded scan per
call.

Decision: no new contract here.

- After UTERM-053 M1, the browser's published list is a read-through view, and its settled per-change bound says a
  lookup by ID goes through the applet's map from ID to tab with no scan. The view's `contains` and `selectTab(id:)` are
  lookups by ID, so they fall under that bound. UTERM-053 M1 gains a check that says so.
- `chooseTab` drops its `contains` guard. `selectTab(id:)` already returns false for an ID the applet does not hold, so
  the guard is a second scan that changes no behavior.
- The terminal's lookups by ID still scan, since UTERM-053 left the terminal's own walks out of scope. M2 gives the
  terminal a map from ID to tab. See "The tab report names what changed by ID". Amended 2026-11-23; see Decision Log.
- `tabs(of:)` lists every tab of a pane. Its cost is linear in its own output, which is inherent.

Rationale: the browser's bound is already settled, so a second requirement on the tab list would say the same thing
twice. A requirement on every applet's view would bring in an ID map for the questions applet, whose tab cap already
bounds its scan. The terminal has no cap, so M2 gives it a map for the tab report's own reads. Routing lookups through the palette's index was rejected. Scripting would then depend on palette
state, and every lookup would wait on the index's queue. Amended 2026-11-23; see Decision Log. One scan
per call left as is was rejected. A controller that names tabs in a loop would pay a scan per call, the program-driven
class UTERM-053 rejected.

### The palette ranks tabs off the main thread, from an index kept for the window's life

Original question: how the palette's tab work is bounded. Candidates were an incremental palette index, a bound on the
candidates, and no rule. The measurement in M1 might show the cost is too small to matter at realistic tab counts.

Decision: a tab index that lives as long as the window, owned by one serial queue off the main thread. The main thread
never shares a mutable copy with it. Messages apply in the order the main thread sends them, so an insert never lands
after its own retitle and a remove never lands before its insert.

- The main thread sends the index a message for each per-tab change, and for each pane added, dropped, or given a new
  applet. At each tree change the window diffs each pane's applet identity against the last one it sent. So a replaced
  applet, which keeps its pane ID, reads as a swap. A tree change also sends the pane order. Each message costs
  main-thread work in proportion to the change.
- A pane's first ingest reads each of its tabs once on the main thread. It runs at the pane's first bind, at an applet
  swap, and at a re-read. A bulk open is an update that reads the tabs it inserts. The window's first panes, which
  arrive before any tree change, get the same ingest. It is declared under ADR Deviations. Amended 2026-12-09; see
  Decision Log.
- Each report also carries the pane's live tab count. When it disagrees with the index, the window reads that pane
  again in full. Choosing a tab that turns out to be gone also sends a remove for it. So a wrong report that changes the
  count heals at the pane's next report. A report that names a tab the index lacks reads the pane again too. A wrong
  report that keeps the count, such as a remove that names the wrong tab, heals only when the pane is next read in
  full. M2's contract test is what guards against it.
- Layout, focus, and divider changes no longer rebuild anything. Only a tab change or a pane change touches the index.
- Each keystroke sends the query and a generation number. The query also carries the recency lists, the target pane and
  its selected tab, the filter, the applet types, and the page size. It also carries the command candidates. Their
  availability is computed on the main thread, and there are a bounded number of them. Amended 2026-12-09; see Decision
  Log.
- The worker ranks tabs and commands together with today's ranking. It replies with the top rows, the total count, and
  the ID of the first choice, and the rows reach at least as far as that entry. The view fetches more rows as the user
  scrolls. So the view's selection, first-choice, arrow, and scroll lookups scan only the rows it holds. Amended
  2026-12-09; see Decision Log.
- A reply older than the current generation is dropped. While the palette shows, a change to the index updates the rows
  on show where they stand, coalesced. It adds no row, removes no row, and moves no row, per UTERM-061. So a tab that
  closes under an idle palette keeps its row, and choosing it says it has closed. A controller's command row whose
  controller ended is the one row that leaves. A hidden palette runs no ranking. Amended 2026-12-09; see Decision Log.
- A tree change, or a tab change in the target pane, refreshes the rows on show with fresh command availability. It
  rides on the coalesced update. So a command a closed pane or a closed tab made available shows as it can run now, in
  the row it already has. Amended 2026-12-09; see Decision Log.
- Keys that read the list, such as the arrows, Return, and Tab completion, queue while the reply for the current query
  is pending. They replay in order against that reply. A text change discards queued selection moves but keeps a later
  Return. Every path that hides the palette clears the queue. So Return acts on the entry the user highlighted for the
  query they typed, as UTERM-002 requires.
- The field shows a pending state only once a reply is overdue by a fixed delay, per ADR-08's Consequences. The state is
  a small spinner at the field's trailing edge with an accessibility value, and the old rows stay. Amended 2026-12-09;
  see Decision Log.

Rationale: a fuzzy subsequence match cannot be made sublinear in general. A one-letter query matches nearly every tab.
Only moving the per-tab listing, the match, and the sort off the main thread bounds the main thread's work per
keystroke. That is the request and later reply that ADR-08 prescribes. Every tab stays reachable by name, so
UTERM-002's "one keyboard path to every tab" holds. Amended 2026-12-09; see Decision Log.

The index is a second copy of each tab's derived text, kept by the window. UTERM-002's live query rejected a second
copy because it drifts. Here the change report and a per-applet contract test keep it current, and the count check
heals a wrong report that changes the count. See "A change report that an applet gets wrong leaves the palette stale" under Risks.

A kept set that still ranked on the main thread was rejected. Its per-keystroke scan grows with a tab count that no cap
or rate bound limits, per UTERM-039. UTERM-053's declared linear parts all run once per event, never per keystroke.
Time-sliced ranking on the main thread was rejected. It needs the same key queue and pending state, and still spends
main-thread time per keystroke in proportion to the tab count. Not re-ranking on a background change was rejected as the
only measure, since a keystroke would still walk every tab. The decision keeps it for a background change, which updates
the rows in place. Amended 2026-12-09; see Decision Log. "No rule" and "measure first" were rejected, since with no
cap a threshold met at one count bounds nothing at a larger one. M1 still records the cost. A bound on the candidates
was rejected, since it breaks UTERM-002's reach to every tab and UTERM-053 M1's working-directory check. A per-pane tab
cap was rejected. It reopens UTERM-039 and UTERM-053's "No tab cap", and a stored pane over the cap loses tabs.

### The tab report names what changed by ID, and the window reads the values back

Original question: how the palette learns which tab changed. Today an applet reports that its tabs changed, not which
tab. Candidates included a per-tab change report in the host contract that every tab-publishing applet implements, and a
revision per tab that the palette compares. Either is a new host contract.

Decision: `appletTabsDidChange` takes a change value. The call has no form that omits the change, so a call site that
forgets fails to compile.

- The change is one value that carries any of these parts together: a set of tab IDs whose title or details changed;
  inserts of contiguous ranges at positions; a remove of a set of tab IDs; a selection move; and the whole list. A
  consumer applies removes first, then inserts read by position, then changes read by ID. Several parts are needed in
  one value, since the questions applet's first open removes the placeholder and inserts the question in one report, and
  a terminal open inserts a tab and moves the selection. Removes name IDs, never positions, since the index is keyed by
  ID and a positional remove would delete the wrong entry after one missed message. A change that names nothing is
  never sent to the host. Amended 2026-12-09; see Decision Log.
- The whole-list form is for applets with one tab, where it costs one tab. It is also for a report that may change a
  multi-tab applet's list anywhere, such as the browser's reorder in `reconcile` and a terminal's pane-level event.
  There it reads the pane again in full, as ADR Deviations declares. A terminal's start reports the tabs it dropped by
  ID, so it is not such an event. A multi-tab applet reports a change to some of its tabs by ID. Amended 2026-12-09; see
  Decision Log.
- The host's change value is an AppletKit type that UTERM-053's refresh declares. An applet's tab store journals its own
  writes, and the applet drains the journal into the value it reports. The browser's refresh still declares what it
  means to publish, and the journal is what the host hears. So one fact has one vocabulary. Every multi-tab applet's
  contract test replays its reports with `TabReportReplayer`. A forgotten `markChanged` reports nothing, so only that
  test catches it. A multi-tab applet that reports `.all` is correct, and costs a whole-pane read per report. Amended
  2026-12-09; see Decision Log.
- The window reads each named tab's title and details from the published list by ID, then sends them to the index. The
  published list stays the only source of each tab's text.
- A lookup by ID in an applet with no tab cap must not scan. An applet with a cap, such as the questions applet, may
  scan, since its cap bounds the scan. The browser's goes through its map after UTERM-053 M1. The terminal's scans
  today, and its every report rebuilt its store. Amended 2026-12-09; see Decision Log. The
  bug `20261122-terminal-tab-changes-walk-every-tab` has no owner. So M2 gives the terminal a map from ID to tab, which
  that bug calls no design call. The bug keeps its other walks.
- The read-through view returns a tab's details by ID. UTERM-053's published entry holds no details, and the terminal's
  working directory is a detail the palette searches. This amends UTERM-053's view. See Impacts.
- The window also drops each removed tab's identity when a report names the remove. Scripting gives a tab an opaque
  identity the first time a script sees it, and the window kept the entry until the tab's pane left. A pane that opens
  and closes tabs all day grew the entries without bound. A dropped identity is never issued again, since each is a
  fresh random draw that the table checks against the ones it holds. A whole-list report drops the identities of tabs
  the pane no longer lists, through a per-pane index. See bug `20261123-script-tab-numbers-keep-closed-tabs`. Amended
  2026-11-24 and 2026-12-09; see Decision Log.

Rationale: one source for each tab's text keeps UTERM-053's "no second copy to drift" rule. A report that carried the
values was rejected. Each applet would state a tab's text twice, once in its published list and once in the report, and
a fallback title built differently on one path would leave the palette showing text the bar does not. A revision per tab
was rejected, since finding the changed tabs visits every tab per report. Re-reading the changed pane was rejected for
the same cost, which is the retitle loop in the Motivation. Observing each published entry's setter with a callback was
rejected. It needs a second mechanism for inserts, removes, and the selection, and its callbacks would fire partway
through the browser's position pass. A journal in the tab store, drained by the applet, is not that. The store is the
one writer of inserts, removes, and the selection too. It has no callbacks, so nothing fires mid-pass. Amended
2026-12-09; see Decision Log.

## Design Decisions (Open)

None.

## Risks

- **A change report that an applet gets wrong leaves the palette stale** — likelihood: medium, impact: medium. The
  compile check forces some form, but an applet can name the wrong form or the wrong tab. A missed insert leaves a tab
  out of the palette. Mitigation: M2's per-applet contract test checks that the reports match the published list after
  each kind of change. The count check reads a pane again when the index disagrees with it, so a missed insert or
  remove heals at that pane's next report. A wrong report that keeps the count, such as a remove naming the wrong tab
  or a retitle the applet failed to name, stays wrong until that pane is read again. A later report that names a tab
  the index lacks reads the pane again.
- **A queued key replays against the wrong list and opens the wrong tab** — likelihood: low, impact: medium.
  Mitigation: M3's tests cover Return before the reply, a text change between an arrow and Return, and Escape.
- **UTERM-053 M1's view lands in a different shape** — likelihood: low, impact: medium. M2 and M3 read details by ID
  and share its change type. Mitigation: M1 here waits for UTERM-053 M1. UTERM-053 is amended to record this
  proposal's changes to its view and its change type.
- **Ranking at very large counts makes results arrive late** — likelihood: medium, impact: low. The main thread stays
  responsive, but results lag the typing. Mitigation: the pending state shows once a reply is overdue, a burst of
  keystrokes ranks only the newest query, and M3 records the reply time at 1,000 and 10,000 tabs.
- **The work waits on a long chain** — likelihood: medium, impact: low. M1 and M2 wait on UTERM-053 M1, which waits on
  UTERM-041 M1 and UTERM-052 M2. Accepted: nothing here can start sooner without building against a list shape that
  UTERM-053 replaces. The terminal's map from ID to tab moved into M2, so the chain holds no unowned bug.
- **The index keeps every tab's text for the window's life** — likelihood: high, impact: low. It costs memory whether
  or not the palette is used. Accepted: it holds a short cleaned title and detail per tab, and a build at each show
  would put a linear read on the main thread at every open.

## Milestones

### M1: Measure the palette's tab work

**Status:** DONE

The baseline that M3's numbers are compared against, taken after UTERM-053 M1 so it measures the read-through view.

- The cost of one palette rebuild, including ranking, is recorded for 1,000 and 10,000 tabs in one browser pane, in an
  optimized test build with the injected palette wake, in the As built block. Amended 2026-12-09; see Decision Log.
- The cost of one keystroke, as rebuild plus rank plus the view's update, is recorded for the same counts
- The main-thread cost per second is recorded while a background page changes its title on a timer and the palette
  shows

**As built:**

Measured with `make palette-cost`, which runs the gated `PaletteCostTests` in an `-O` package test build in its own
scratch path, which it shares with `map-cost` and `page-draw-cost`. Two of these targets cannot run at once. The build is the debug configuration with optimization on, so asserts stay.
Machine: Apple silicon arm64, 14 cores, 36 GiB, macOS 26.7.3 (25G342). Command:
`caffeinate -dimsu make palette-cost`, run three times in separate processes on 2026-12-09. Each process takes 7 samples
of each row and reports its median. Below, each figure is min / median / max of the three processes' medians, in ms.
The new numbers in M3 compare against these. M3's rows time the main thread's send and apply only, and the worker's ranking is its own row.

- One rebuild at an empty query, which lists every tab and command, ranks, and hands the rows to the view. 1,000 tabs:
  3.72 / 3.81 / 3.86. 10,000 tabs: 35.3 / 36.0 / 37.7. At a one-letter query that matches nearly every tab, 1,000 tabs:
  4.47 / 4.52 / 4.67. 10,000 tabs: 43.5 / 43.9 / 46.3.
- One keystroke, through the field's own delegate call, so rebuild plus rank plus the view's update. 1,000 tabs:
  4.88 / 5.00 / 5.65. 10,000 tabs: 46.1 / 47.1 / 48.8. The view's own update is 0.003 to 0.004 at both counts, because
  the selected entry sits first and the view shows only its top rows. Its cost would grow with the selection's position.
- A background retitle, by pieces. The applet's report to the window costs 0.11 / 0.12 / 0.15 at 1,000 tabs and
  1.02 / 1.03 / 1.14 at 10,000. It is linear in the tabs, since the window's report handler walks every tab. The wake
  that follows runs the in-place update, which lists every tab and ranks none. It costs 3.94 / 4.03 / 4.33 at 1,000 and
  39.1 / 39.9 / 42.1 at 10,000.
- Main-thread cost per second under a background title change, derived and not timed. Each change costs one report. The
  wake runs at most once per 100 ms. So the cost per second is rate times report plus min(rate, 10) times wake, from the
  medians. At 10 changes a second: 1,000 tabs, 40.5 / 41.5 / 44.8 ms a second. 10,000 tabs, 401 / 409 / 433 ms a second,
  which is about 40 percent of the main thread. At 1 change a second: about 4.0 to 4.5 ms at 1,000 tabs, and 40 to 43 ms
  at 10,000.

No real timer runs. The test drives the title change through the applet's own refresh after moving the tab's entry off
its title, since a restored background tab has no page to retitle, and a page's title change takes the same refresh. The
window and the injected wake are real. No product code changed. The window fixture gained an optional first applet, so
the test can put a real browser pane in the first pane.

Nothing in M1 can cancel M2 or M3.

### M2: The tab report names what changed

**Status:** DONE

- Every applet that calls `appletTabsDidChange` passes a change value, and a call without one fails to compile
- A test shows that a title change, a directory change, an open, a close, and a selection change in one tab of a large
  pane are each reported by ID, not as the whole list
- A test shows that a bulk open is reported as one range insert, and that the terminal's start-time drop of failed
  tabs is reported as one remove of their IDs. A terminal's multi-close reports one remove for each tab, so the
  window's cost per report stays constant. Amended 2026-12-09; see Decision Log.
- A per-applet contract test shows that after each kind of change, the tabs the reports describe match the published
  list
- A test shows that the window reads a named tab's title and details by ID with no scan, for the browser and the
  terminal
- The terminal finds a tab by ID through a map, and `selectTab(id:)` and the published list's `contains` no longer scan
- A test shows that a removed browser tab reaches the window by ID, including a Close Other Tabs over many tabs
- The shared change type is the union of UTERM-053's forms and this proposal's, with UTERM-053's pane-level change and
  the whole-list form as one form. A test shows that a change that names no tab touches no tab in the index
- "Applets with one tab" means applet types that only ever hold one tab. A test shows that the questions applet reports
  by ID, both for adds and removes among several open questions and for the swap from its empty placeholder to the
  first question, which changes the tab's ID while the count stays one
- The terminal's ID map has one owner: UTERM-053 M1's close-by-ID work does not build a second one
- A random sequence of opens, runs of opens, closes, multi-closes, and the start-time drop of failed tabs leaves the
  terminal's ID map matching its tabs, as UTERM-053 M1 tests the browser's. Amended 2026-12-09; see Decision Log.
- `chooseTab` no longer checks `contains` before `selectTab(id:)`, and choosing a closed tab still takes the tab-gone
  path
- A test shows that a reported remove drops the removed tabs' identities, in a pane that stays open, including a Close
  Other Tabs over many tabs. A closed tab's identity resolves to nothing, and the table holds no entry for it in either
  direction. The pane's identity count equals its surviving listed tabs and does not grow over repeated open, list, and
  close cycles. Surviving tabs keep their identities, and a later tab's identity is a fresh draw equal to none seen. A
  report naming one tab at a large count reads no other tab. Amended 2026-11-24 and 2026-12-09; see Decision Log.

**As built:**

Every applet reports an `AppletTabChange` and a call without one fails to compile. The value is a struct in AppletKit
that carries any of: the whole list, a set of removed IDs, inserted position ranges, a set of changed IDs, and a
selection move. It is built only through the factories or the tab store, so no caller writes the parts by hand.
A consumer applies removes, then inserts by position, then changes by ID. The empty value never reaches the host.

`AppletTabStore` journals its own writes, and the applet drains the journal with `takeChange()` into what it reports.
An insert then an update reports as an insert only. An insert then a remove names neither. A returning ID is in both
the removes and the inserts. A reorder in `reconcile` reports the whole list. The browser's `refresh` still takes a
declared change, which says which entries to publish. The value the host hears is the drained journal. A debug check
confirms the drain is not wider than the declaration. The check allows a nested refresh to drain inserts and removes
first. The store counts its entry fetches in a probe, `entryReads`, which tests read.

The terminal keeps its tabs and its ID map in one value, `TerminalTabTable`, with one splice that every open, close, and
start-time drop goes through. Each tab owns its published entry, so the store's `syncTabStore` walk is gone. A title
event publishes one entry. A directory event marks one tab changed, only when the directory really differs. A start that
drops failed tabs reports one remove of their IDs. A start that drops none reports nothing. `contains`,
`selectTab(id:)`, and the applet's own lookups read no tab but the one they name. A multi-close reports one remove for
each tab.

The questions applet reports its drained journal after each `reconcile`. The first open reports the placeholder's
remove and the question's insert in one value. The viewers and the Repl report the whole list. The window drops the
identities of removed tabs by key. A whole-list report drops the identities of tabs the pane no longer lists, through a
per-pane index in `PlaceIdentities`, so no other pane is asked. `chooseTab` no longer checks `contains`. A pure reader,
`PaneTabUpdate`, turns a report into the removed IDs, inserted tabs read by position, and changed tabs read by ID. In
production nothing reads it until M3, so the window's `paneTabUpdateSink` stays unset. Tests set it.

The shared `TabReportReplayer` in `AppletTestSupport` keeps a copy of a pane's list from the reports alone, and says
where the copy and the published list differ, selection included. It is for any applet's tests. Every multi-tab
applet's contract test uses it, since a forgotten `markChanged` reports nothing and only that test catches it. An
applet that reports `.all` is correct, and costs a whole-pane read per report.

Cost, from `make palette-cost` on 2026-12-09, one run, same machine as M1. The applet's report to the window, at 10,000
tabs, `report_ms` min / median / max: 0.098 / 0.120 / 0.218, against M1's 1.03 median. At 1,000 tabs: 0.014 / 0.015 /
0.133, against M1's 0.12. That was one run, and its 0.120 at 10,000 tabs is noise against 0.015 at 1,000. It does not show the report stops growing. M3's rows are the evidence, 0.016 at both counts over three processes. The wake's in-place update still lists every
tab and is M3's work.

Not built: the plan's bound that collapses a journal larger than the tab count to the whole list. The journal's size is
bounded by the tab count at the last drain plus the current count. The changed and inserted sets hold only IDs the store
holds. The removed set holds IDs held at the last drain. So 9,999 closes with no report between give one report of 9,999
removed IDs, and a reader's cost follows the removed count. The by-ID scans in `WindowScripting` and the goto and
control handlers stay as they were. They are scripting's own lookups and not the report's.

The browser's declared change still names inserted and removed parts that only a debug check reads. The call sites name
the real event, and the check confirms the declaration against the drain. Shrinking the declaration to the changed IDs
would make those sites say `.none` and lose the check.

### M3: The palette ranks tabs off the main thread

**Status:** DONE

- A test shows that retitling one background tab in a 10,000-tab pane while the palette shows reads one tab on the main
  thread, not every tab
- A test shows that typing one character walks no tabs on the main thread
- A test shows that a focus change, a layout change, and a divider step walk no tabs
- A test shows that a pane whose applet is replaced drops the old applet's tabs and lists the new one's
- A test shows that the window's first panes are in the index before the palette first shows, and that a report that
  arrives before a pane's ingest is not lost
- A test shows that a report whose count disagrees with the index's own count reads that pane again, and that a missed
  insert then shows in the list. The check compares against the index, not a tally of what was sent, so a remove that
  names an ID the pane never published also reads the pane again
- A test shows that a report naming a tab the index lacks reads that pane again
- A test shows that messages apply in the order sent, including an insert followed at once by its retitle
- A test shows that after a split, a move, or an undo, tied entries follow the new tree order
- A test shows that a removed tab leaves the recency list, so a live tab keeps its recency boost
- A test shows that Return pressed before the reply for the current query arrives acts on the entry highlighted for
  that query, and that a text change discards queued arrow presses but keeps a later Return
- A test shows that each way of hiding the palette clears the queued keys: Escape, a click outside, closing, the
  hotkey, and a change of placement
- A test shows that the highlight stays on its entry across a background update in place, including when that entry
  sits below the rows the view holds. Amended 2026-12-09; see Decision Log.
- A test shows that an arrow press between an update's request and its reply keeps the arrowed entry, and Return opens
  it. Amended 2026-12-09; see Decision Log.
- A test shows that Down past the held rows fetches more rows and moves onto the next one
- A test shows that the rows fetched as the user scrolls join into exactly the full ranking, with commands interleaved,
  including when an update in place lands between two fetches. Amended 2026-12-09; see Decision Log.
- A test shows that a tab that closes under an idle palette keeps its row, and that choosing the row says the tab has
  closed. Amended 2026-12-09; see Decision Log.
- A test shows that a hidden palette runs no ranking while a background page retitles in a loop
- A test shows that a burst of keystrokes ranks only the newest query
- A test shows that a pane closing under the palette updates which commands can run, with no keystroke
- A test shows that a tab change in the target pane while the palette shows re-sends command availability and the
  selected tab, so Next Tab disables when the pane drops to one tab, with no keystroke
- A test shows that one wrong report costs one full re-read of its pane, even with other reports for that pane in
  flight
- A test shows that Return pressed while a fetch for more rows is pending acts on the row Down reached, which is the row
  after the highlighted entry in the ranking the fetch answers from, even when a background update in place lands
  first. Amended 2026-12-09; see Decision Log.
- A test with an injected clock shows that the pending state appears only once a reply is overdue
- A test shows that neutralizing a long title stops reading at its cap, and neutralizing runs on the worker
- A test shows that a terminal tab is still found by its working directory
- UTERM-002's palette checks still pass
- The costs M1 recorded are recorded again for the same counts, in the As built block. A rebuild's cost is now the
  main thread's send and apply, with the worker's time as its own rows. Amended 2026-12-09; see Decision Log.

**As built:**

The window keeps a tab index for its life, owned by a worker on one serial queue. `PaletteTabIndex` is a value type
keyed by pane and tab ID. It stores each tab's neutralized entry, built when the tab arrives or changes. It applies a
report in the order M2 fixed: removes, inserts by position, then changes by ID. It answers `applied` or `needsReread`.
It takes any applet's reports, including the whole-list form, so the viewer applets that report that form need no new
path. `PaletteRankWorker` owns the index and the frozen listing of the query on show. `PaletteWorkExecutor` is the one
seam. Production runs the worker on a serial queue and answers on the main queue. Tests inject an inline executor, or a
stepped one that holds each hop until the test runs it.

The main thread sends. A pane's first ingest reads its tabs once with `list.all`, at bind and at an applet swap. The
window diffs each pane's applet identity at a tree change, so a replaced applet is a swap. Each report sends an update
read by ID, with the pane's live count. A count that disagrees with the index, or a report that names a tab the index
lacks, makes the worker ask for one re-read of that pane and skip the pane's later reports until it arrives. A report
that reaches a pane the index has not ingested ingests it. A tree change sends the pane order, so tied entries follow
the tree.

Each keystroke sends a query with a generation. The worker skips a query a newer one has passed, ranks the rest, and
freezes the listing. It replies with the first 200 rows, extended to reach the first choice, the total, and the first
choice's ID. The view holds that prefix and fetches pages as the selection nears the end. Down on the last row and Up
on the first wrap over the whole ranking. Keys that read the list queue while a query reply or a fetch is pending, and
replay in order. A text change clears the queue, and `reset`, which every hide path calls, clears it too. One wake
shows the pending state, armed once per burst. When it fires for an older query it arms again for the newer one. The
state is a small spinner at the field's trailing edge with an accessibility value, and the old rows stay.

The list holds still, per UTERM-061. A background change sends the worker a refresh, which updates the frozen rows where
they stand through an ID-to-position map. It adds, removes, and reorders no row. A closed tab's row stays and choosing
it says it has closed. A new tab waits for the next keystroke. The one row that leaves is a controller command whose
controller ended. A controller-only refresh drops those rows and returns nothing else. A hidden palette has no listing,
so the worker ranks nothing for it.

When a controller ends under a listing longer than one page, its row leaves. The first row past the held window slides
into view at the tail. That is the one allowed row removal.

Walks the window still makes, each once per event: the ingest, a re-read, and the go-to links. The links are cached
from show, from an explicit update, and from a target-pane report that may change the target tab, so a keystroke and a
wake build none. The one walk left at show, for a controller's tab, is declared under ADR Deviations and filed as bug
`20261209-palette-go-tos-walk-every-tab-of-controlled-panes`. The by-ID fixes landed too. Go-to's `authorityOwners` and
`targetInfo`, the control handler's source-tab check, scripting's title for a session root's tab, and the tab menu's selected-tab and availability checks read one
tab by ID, or the count, instead of copying every tab. `PaletteText.neutralized` stops reading at its cap, and a lazy
join does the same for details, so neutralizing a 100,000-scalar title reads about 2,000 scalars. It runs on the worker.
`FakeApplet` now reports its changes as a real applet does, and holds a multi-step change to one report.

The question left open after M2 is answered here. Two reports cost 13 entry reads at 10 tabs and 17 at 100 and 1,000.
The step belongs to the browser applet's own refresh, which reads 12 entries at 10 tabs and 16 at 100 and after. The
window's share is 1 entry at 10, 100, and 1,000 tabs, and `PaletteMainThreadReadTests` pins it at 1. So the step is not
a palette read. An audit of `publishedTabs.all` and `snapshot()` in the sources found walks only on user
actions: the tab menu, find, scripting, capture, and the inspector's snapshot. None runs on a keystroke, a wake, or a
focus, layout, or divider change.

Cost changed meaning. M1's rows timed a synchronous rebuild on the main thread. It listed, ranked, and handed the rows
to the view. Now the main thread sends and later applies, and the worker's time is its own row. So `rebuild_send` plus
`rebuild_apply` replace M1's rebuild, and `worker_rank` is the ranking M1 included. `make palette-cost` ran on
2026-12-09 on the same machine as M1, three times in separate processes. Each figure is min / median / max of the
three processes' medians, in ms.

- 1,000 tabs, main thread. `rebuild_send` 0.031 / 0.031 / 0.036. `rebuild_send_one_letter` 0.029 / 0.031 / 0.034.
  `rebuild_apply` 0.009 / 0.009 / 0.011. `keystroke_send` 0.185 / 0.191 / 0.205. `keystroke_apply` 0.009 / 0.009 /
  0.013. `in_place_send` 0.024 / 0.024 / 0.024. `in_place_apply` 0.006 / 0.006 / 0.006. `report` 0.015 / 0.016 / 0.016.
  `wake_send` 0.024 / 0.024 / 0.025. `view_update` 0.031 / 0.034 / 0.041.
- 1,000 tabs, worker. `worker_rank` 0.445 / 0.481 / 0.482. `worker_refresh` 0.018 / 0.018 / 0.018. `worker_update`
  0.004 / 0.004 / 0.004.
- 10,000 tabs, main thread. `rebuild_send` 0.043 / 0.044 / 0.045. `rebuild_send_one_letter` 0.037 / 0.042 / 0.053.
  `rebuild_apply` 0.012 / 0.013 / 0.017. `keystroke_send` 0.258 / 0.263 / 0.288. `keystroke_apply` 0.020 / 0.020 /
  0.025. `in_place_send` 0.024 / 0.024 / 0.024. `in_place_apply` 0.006 / 0.006 / 0.006. `report` 0.015 / 0.016 / 0.020.
  `wake_send` 0.024 / 0.024 / 0.024. `view_update` 0.032 / 0.033 / 0.033.
- 10,000 tabs, worker. `worker_rank` 4.51 / 4.52 / 4.64. `worker_refresh` 0.018 / 0.018 / 0.018. `worker_update` 0.004 /
  0.004 / 0.004.

Against M1 at 10,000 tabs: a rebuild went from 36.0 to 0.057 on the main thread, a keystroke from 47.1 to 0.28, the
wake's in-place update from 39.9 to 0.030, and a report from 1.03 to 0.016. At 10 title changes a second the derived
main-thread cost is about 0.46 ms a second, against M1's 409. The formula is rate times `report`, plus min(rate, 10)
times the wake's `wake_send` and `in_place_apply`, from the medians. At either count that is 10 times 0.016, plus 10
times 0.024 plus 0.006. The test's own derived line left out the wake's apply until this correction. The send rows barely move between 1,000 and 10,000 tabs.
The worker's rank is the only row that grows, near linearly, and it runs off the main thread. `worker_rank` is timed at
the empty query. The worker's rank at a one-letter query is not timed apart. The gated test also asserts that one
retitle reads one tab and a keystroke reads at most 16 entries at 10,000 tabs.

Not built: a spinner screenshot. No UI test seam can stall the worker, and the production worker answers in well under a
frame. The UI classes would need a launch hook that delays the worker, which is product code for a test. The look of
the spinner is left to a hand check. The go-to links for a controller still walk the controlled panes once per show,
and the fuller fix is the bug above.

## Decision Log

- 2026-11-23: Filed as a draft from bug `20261122-palette-rebuild-walks-every-tab`. The user asked for a proposal at
  its triage. The bug's two fix options became candidates under "How the palette's tab work is bounded", and "No rule"
  was added as the plain behavior. The change report became a follow-up question, and scripting's lookups a third. M1
  measures the cost first, since no one has measured it.
- 2026-11-23: Review start: 1 milestone, 0 settled decisions, 2 risks, no `Live after` lines or row gates, no
  out-of-scope statements; proposal at commit "Draft UTERM-058 for the palette's tab work on the main thread". The user
  asked for an autonomous review of every open question.
- 2026-11-23: Motivation corrected against the code: each keystroke and each tree change runs a full rebuild, not only
  a filter, and the per-read list copies go away with UTERM-053 M1.
- 2026-11-23: Scripting's tab lookups need no new contract. The browser's lookups by ID fall under UTERM-053's settled
  bound, `chooseTab` drops its redundant `contains` guard, and the terminal's lookups join its walk bug. (autonomous)
  Converged in 1 pass.
- 2026-11-23: The palette ranks tabs off the main thread, from an index kept for the window's life, and replies with
  the top rows. (autonomous, judge) Judge after 3 passes, on budget. A kept set that ranked on the main thread was
  rejected, since its per-keystroke scan grows with a tab count no cap or rate bound limits. The first ingest is
  declared under ADR Deviations.
- 2026-11-23: The scripting decision's rationale amended. It said "The palette keeps nothing while it is hidden, so
  scripting would read state that does not exist, or the palette would pay its cost while hidden." The index now lives
  for the window's life, so that reason no longer holds. The decision stands on the settled per-ID bound, and on
  scripting not depending on palette state behind a queue. (autonomous)
- 2026-11-23: The tab report names what changed by ID, and the window reads the values back by ID. Removes name IDs,
  a range insert covers bulk opens, and the change value shares UTERM-053's type. The wiring depends on the terminal's
  lookup-by-ID fix, and the read-through view returns details by ID. (autonomous) Converged in 1 pass. A report that
  carried the values was the first pick before the critique. It was dropped because each applet would state a tab's
  text twice.
- 2026-11-23: Coherence review fixes. (autonomous) The shared change type had said "or a projection of it". UTERM-053's
  refresh change removes by position, which this proposal forbids, so UTERM-053's remove is amended to name IDs and the
  projection is gone. The amendments to UTERM-053 were claimed in Impacts but not recorded there, so they go to the
  review gate before UTERM-053 is edited. A wrong report now heals through a count check per report. The whole-list
  form is limited to one-tab applets and pane-level events, and the full re-read is declared under ADR Deviations.
  Messages apply in send order on one serial queue. A hidden palette runs no ranking. Every hide path clears queued
  keys. A tree change re-sends command availability. The window's first panes get an explicit ingest.
- 2026-11-23: The terminal's map from ID to tab moved into M2. (autonomous, addition) The scripting decision had said
  the terminal's lookups "join bug `20261122-terminal-tab-changes-walk-every-tab`, which owns those walks". That bug
  has no owner, and M2 blocked on it. The bug calls the map no design call, and M2 already edits the terminal's call
  sites.
- 2026-11-23: Re-check fixes. (autonomous) The count check had said a wrong report "never leaves a tab out of reach
  for good". A wrong report that keeps the count does not heal, so the claim is narrowed, and no further healing
  mechanism is added. "A lookup by ID must not scan" now exempts applets with a tab cap, such as the questions applet.
  The scripting rationale had said a no-scan requirement "would bring in an ID map for the terminal and the questions
  applet", and now rests on the questions applet's cap alone.
- 2026-11-23: Review gate: kept all. The user kept the off-main index, the terminal's map from ID to tab in M2, and the
  amendments to UTERM-053, which are now applied there.
- 2026-11-23: No decision earns an ADR. Ranking off the main thread applies ADR-08's request-and-reply principle, and
  the tab report shapes one host protocol inside one binary.
- 2026-11-23: Accepted by the user after the review.
- 2026-11-23: Risks reviewed. (autonomous) The stale-report risk is raised to medium impact, since a missed insert
  leaves a tab out of the palette until the count check heals it. Added: the long dependency chain, accepted, and the
  index's memory for the window's life, accepted. Both are low impact.
- 2026-11-24: Scheduled as M1-M3 in queue.md.
- 2026-11-24: M2's tab report also drops a removed tab's script tab number. (addition) The user chose it at the triage
  of bug `20261123-script-tab-numbers-keep-closed-tabs`. Before this, "The tab report names what changed by ID" served
  only the palette, and M2 had no check for scripting's numbers. The window has no per-tab close signal until M2's
  remove report, so the bug's tab-level half cannot be fixed sooner. Diffing a pane's tabs at every report was rejected,
  since it is the per-report walk this proposal removes. A separate close callback was rejected, since it gives one fact
  two vocabularies. The bug's pane-level half landed at that triage: a pane that leaves the window drops its tabs'
  numbers.  Amended 2026-12-09; see Decision Log.

- 2026-12-09: (run best guess) M1's measurement build amended from "a release build" to "an optimized test build". The
  package's gated cost targets, `map-cost` and `page-draw-cost`, build the tests with `-O` in the debug configuration,
  since the test fixtures need it. `palette-cost` follows them, and a release test build of the window fixtures is not
  supported here. Optimization is on, and asserts stay on. A later run that compares against these numbers must use the
  same target. Two other guesses: "a rebuild" is `refreshCommandPalette`, and a background retitle is driven through
  the applet's refresh with the entry moved off its title, since a restored background tab has no page to retitle. The
  current code already updates a background change in place without ranking, per UTERM-061, so the retitle's wake costs
  a rebuild's listing and no rank.
- 2026-12-09: The rationale of "The palette ranks tabs off the main thread" is amended. (run best guess) It said "Only
  moving the match and the sort off the main thread bounds the main thread's work per keystroke". M1's figures show the
  per-tab listing dominates: at 10,000 tabs a rebuild costs about 36 ms and a keystroke about 47 ms, and the retitle's
  wake lists every tab and ranks none, at about 40 ms. So the sentence now names the per-tab listing with the match and
  the sort. The decision stands, since the index already moves the listing off the main thread. The passage carries no
  `**Decided by:** user` line.
- 2026-12-09: "The tab report names what changed by ID" amended after M2. (run best guess) Six changes. First, the
  forms. The list said one form per report. M2 needs several in one value, since the questions applet's first open
  removes a tab and inserts one, and a terminal open inserts a tab and moves the selection. The value now carries any of
  its parts, applied removes first, then inserts by position, then changes by ID. Second, a change that names nothing is
  never sent, so the host has no empty-change case. Third, the shared type. The old text said the host's type was "the
  same type as UTERM-053's refresh change, amended to name removed tabs by ID". Now UTERM-053's refresh declares what to
  publish, and the host hears the drained journal of the tab store, which is exact. Fourth, the setter-observer
  rejection did not cover a journal in the tab store. Its two reasons were a second mechanism for inserts, removes, and
  the selection, and callbacks that fire mid-pass. The store is the one writer of all of them, and it has no callbacks,
  so neither reason applies. Fifth, a terminal multi-close. The old text implied one remove of a set of IDs for a Close
  Other Tabs. The browser does that. The terminal closes its tabs one at a time, so it reports one remove for each tab,
  and the window's cost per report stays constant. Sixth, the terminal's start reports the tabs it dropped by ID, so the
  pane-level re-read in ADR Deviations no longer names it. The journal bound in the plan was not built. The journal
  holds at most the tab count at the last drain plus the current count, so a report can name every tab that closed since
  the last one. If the journal guess is wrong, applets would declare each change by hand, and the browser's debug check
  would be the only guard.
- 2026-12-09: The terminal's lookup claim corrected. (run best guess) The decision said the terminal's `contains` and
  `selectTab(id:)` were the scans. The walk that cost every report was the terminal's rebuild of its published store,
  which every title and directory event ran. M2 removes that walk and gives the terminal one owner for its tabs and its
  ID map. The terminal's "bulk opens" in the random-sequence check became runs of opens and multi-closes, since the
  terminal has no single bulk open.
- 2026-12-09: Script tab numbers are now identities. (run best guess) `ScriptTabNumbers` was replaced by
  `PlaceIdentities`, which draws an opaque identity of 128 random bits for each place. So "numbers still only grow" no
  longer holds. The table checks a new draw against the identities it holds, and it no longer holds a dropped one. A
  dropped identity is therefore not reissued in practice, because a repeat is as unlikely as any 128-bit collision. A
  whole-list report prunes the identities of tabs the pane no longer lists, bounded by the reporting pane through a
  per-pane index. A reported remove drops identities by key and skips an ID the list still holds, since a returning ID
  is in both the removes and the inserts. If the pruning guess is wrong, a whole-list report leaves stale identities
  until the pane closes.
- 2026-12-09: The Motivation's "up to 10 full rebuilds a second" amended. (run best guess) Since UTERM-061 the wake
  updates the rows in place, which lists every tab and ranks none. The cost is that listing.
- 2026-12-09: M2 leaves the optional by-ID scans in scripting and the goto and control handlers as they are. (run best
  guess) They are scripting's own lookups, and no M2 check needs them.
- 2026-12-09: UTERM-053's text is left alone. (run best guess) It says the refresh change has "an insert at a position"
  and "one tab, a set of tabs", and that the window's tab report shares the type. UTERM-053 is implemented and frozen.
  Its decision text is not an As built block or a claim about what shipped, so a correction needs the user to say which
  side is wrong. This entry records the difference for that decision.

- 2026-12-09: M3's background re-rank and closed-tab checks amended to match UTERM-061. (run best guess) The decision
  and the checks said a background change re-runs the query and posts fresh rows, so a tab that closes leaves the list.
  UTERM-061 (the user, 2026-11-26) says the list holds still. A change the user did not cause updates a row where it
  stands. A closed tab's row stays, and choosing it says it has closed. A new tab waits for the next keystroke. The
  later decision wins, so the text now says update in place, and the checks name an update where they named a re-rank.
  The run's approved plan for this row lists this as a best guess, and the amendment rests on UTERM-061's own text.
  One exception stays: a controller command whose
  controller ended leaves, since nothing can run it. The worker keeps a frozen listing and an ID-to-position map, so an
  update costs the rows held, not the ranking.
- 2026-12-09: The query's payload and the reply amended. (run best guess) The decision said the query carries the
  selected entry's ID and the reply carries the selected entry's position. The view keeps its selection as an ID and
  looks it up in the rows it holds, so neither is needed. The reply carries the first choice's ID, and the rows reach at
  least as far as that entry. The query carries the page size. If a later change needs the selection's position from the
  worker, the reply would add it.
- 2026-12-09: The page is 200 rows. (run best guess) The proposal said the view fetches more rows as the user scrolls
  and gave no size. 200 holds all of uniterm's commands with room to spare, so only a long list of tabs pages. A smaller
  page would fetch during ordinary use. Down on the last held row fetches the next page and moves onto its first row. Up
  on the first row fetches the whole ranking and wraps to its last row, keeping the wrap over the whole ranking.
- 2026-12-09: The pending state is a spinner. (run best guess) The decision said a pending state shows once a reply is
  overdue. It is now a small spinner at the field's trailing edge with an accessibility value, and the old rows stay.
  One wake is armed for a burst of keystrokes. When it fires for an older query it arms again, so a query is overdue
  only after its own full delay. It uses its own injected seam, apart from the refresh wake, so a test fires each alone.
  A text-only state would be less visible. If the spinner reads wrong in use, the state is one view and one string.
- 2026-12-09: M3's cost rows changed meaning. (run best guess) M1's rows timed a synchronous rebuild. Now the main
  thread sends a query and later applies the answer, and the worker's ranking is off the main thread. The rows are
  `rebuild_send`, `rebuild_apply`, the keystroke pair, the in-place pair, `report`, and `wake_send`, plus the worker's
  `worker_rank`, `worker_refresh`, and `worker_update`. A comparison with M1 adds the send and the apply to match a
  rebuild. The check was amended to say so.
- 2026-12-09: (run best guess) ADR candidate "A list that holds still while a worker ranks": Declined. ADR-08 already covers the request
  and the reply, and UTERM-061 already states the list's behavior.
- 2026-12-09: Deviation 2 under ADR Deviations extended to any whole-list report. (run best guess) The window reads a
  whole-list report's pane in full on the main thread, so the deviation named only a pane-level event and a count
  mismatch before. A browser reorder in `reconcile` is a whole-list report too. The bound is one read of the pane's
  tabs for each report. If a large pane's applet sent whole-list reports often, the cost would be a walk each time, and
  the fix would be a finer report from that applet.
- 2026-12-09: A go-to rebuild follows markers, not titles. (run best guess) A report that names the selected tab used to
  mark the go-to links stale. A title cannot change a link, since a link names its target tab's title and the origin
  tab is not shown. Only a different marker set on the selected tab can, so the report is compared with the markers the
  links were found with. A controller's own tab that retitles often no longer reruns the walk. If a link also followed
  something else on the origin tab, a change to that would show at the next show.
- 2026-12-09: The go-to links are cached, and the walk left at show is declared. (run best guess) The go-to links read
  every tab of each pane a controller reaches, on every rebuild. They are now built at show, at an explicit update, and
  at a target-pane report that may change the target tab, and kept between them, so a keystroke and a wake build none.
  The walk that remains runs only when the target tab carries a controller's chip. A new ADR Deviations entry gives its
  bound. Bug `20261209-palette-go-tos-walk-every-tab-of-controlled-panes` files the fuller fix, which derives the links
  from an index across windows. The fuller fix was not built, since it needs an owner for a cross-window index. If a
  link must follow a marker change that no report names, the cache would go stale until the next event.
- 2026-12-09: A report before a pane's ingest ingests the pane. (run best guess) The checks said such a report is not
  lost. The window reads the applet whole and sends the ingest, so the report's own content is in it. The alternative,
  holding the report until the ingest, would keep a second queue.
- 2026-12-09: A controller-only refresh drops stale controller rows and returns nothing else. (run best guess) A control
  mark refresh used to leave rows alone, per the existing test. Dropping a controller row needs a reply, but the reply
  would carry every retitle the worker has already folded in. So the worker answers only when a controller row left. If
  that is wrong, a retitle shows a step early in the same moment a controller row leaves.
- 2026-12-09: The fake applet reports honestly. (run best guess) `FakeApplet` changed its tabs without telling the
  host, and tests leaned on a rebuild at show. The fake now reports a title, a detail, a count, a selection, and an
  owner change, and holds a multi-step change to one report. The window does not rebuild the index at show to cover a
  fake. The fixture's executor is inline by default, so a synchronous test sees the finished ranking. Every test of
  order, pending, queued keys, or generations steps instead. The tests whose counts shifted: none shifted in value. The
  tests that built a window without the inline executor, in `ExecPaneTests` and `WindowScriptingTests`, now pass it.
- 2026-12-09: A question left open after M2 is answered in M3's As built. (run best guess) Two reports cost 13 entry
  reads at 10 tabs and 17 at 100 and 1,000. The step belongs to the browser applet's own refresh, at 12 and 16, plus the
  window's 1. The applet reads more near a small count. M3's checks count the window's share, which is 1 at 10, 100, and
  1,000 tabs. An earlier wording said M2's As built held the question. It was in the session report.
- 2026-12-09: The spinner's screenshot is left to a hand check. (run best guess) The brief asked a UI test to attach a
  light and dark screenshot of the pending state if a deterministic seam exists. The UI classes have none. The
  production worker answers in well under a frame, and a stall needs a launch hook in product code. No shared helper
  changed.

- 2026-12-09: The rejection of "not re-ranking on a background change" is reworded. (run best guess) It said "It
  supersedes part of UTERM-002 and still rebuilds per keystroke". The row ships in-place updates on a background change,
  per UTERM-061, so the option is kept for that case. It was rejected as the only measure, since a keystroke would still
  walk every tab. If the user reads the old sentence as a rule against in-place updates, UTERM-061 already settles it.
- 2026-12-09: The first-ingest deviation names what runs. (run best guess) It said an ingest "runs once per restore,
  bulk open, or applet swap". In the code a bulk open is an update that reads the tabs it inserts. The ingest runs at a
  pane's first bind, at an applet swap, and at a re-read. The bound holds, since each read is linear in the tabs the
  event brings.
- 2026-12-09: The whole-list form's scope and deviation 2's triggers are aligned with the code. (run best guess) The
  decision said the whole-list form is for one-tab applets and pane-level events. A reorder in a multi-tab applet's
  `reconcile` sends it too, so the text now names a report that may change the list anywhere. Deviation 2 listed a count
  mismatch but not a report that names a tab the index lacks, which also reads the pane again. It names both.
- 2026-12-09: Every multi-tab applet's contract test uses `TabReportReplayer`. (run best guess) The journal reports
  what the store was told. A forgotten `markChanged` reports nothing, and only the replayer test sees the drift. An
  applet that reports `.all` stays correct and costs a whole-pane read per report. If a multi-tab applet has no such
  test, a forgotten mark would leave the palette stale until the pane is read again.
- 2026-12-09: M3's derived main-thread cost per second is corrected. (run best guess) It said about 0.40 ms a second at
  10 changes. That was 10 times the report plus 10 times the wake's send, and left out the wake's apply. With the apply
  it is 10 times 0.016 plus 10 times 0.030, which is about 0.46. The test's derived line now includes the apply.
- 2026-12-09: M2's "the report no longer grows" is qualified. (run best guess) It rested on one run, 0.015 ms at 1,000
  tabs and 0.120 at 10,000, and the 10,000 figure is noise. M3's three-process rows, 0.016 at both counts, are the
  evidence.
- 2026-12-09: `AppletTabChange.merging` is removed. (run best guess) It had no product caller, only its tests. M2's As
  built and the type's doc comment named it. A later change can add it back with a caller.
- 2026-12-09: A restored program tab's start reports its directory. (run best guess) The review doubted that
  `runPendingProgram` could change a tab's directory with no report after it. A test restores a program tab whose saved
  path is gone, runs it, and finds the report the fallback needs. That report comes from the directory check's reply,
  which already drains. The `.ready` start in `runPendingProgram` cannot occur, since only a restore sets the flag and
  every restored tab waits for a check. The call now drains after that batch too, since a drain after every write batch
  is the contract and it reports nothing when nothing changed.
- 2026-12-12: The go-to walk is gone, and its ADR deviation ends. (bug triage) Bug
  `20261209-palette-go-tos-walk-every-tab-of-controlled-panes` asked for one index across windows, which needed an
  owner. Each pane's tab store now keeps an index of its tabs by grant, since the store is already the one writer of
  its entries. `controlledTargets(of:)` reads it. A test reads 3 entries for a controller's 3 tabs at 10, 100, and
  1,000 tabs. The cache of links stays. "As built" above still describes the walk as it stood on 2026-12-09.

## References

- ADR-08: UI responsiveness
- [UTERM-053](UTERM-053-browser-tab-work-never-grows-with-the-tab-count-on-the-main-thread.md): the browser's per-tab
  work, which ruled the palette out of scope
- [UTERM-052](UTERM-052-browser-description-never-encodes-tabs-on-the-main-thread.md): the saved-state revision
- Bug [20261122-palette-rebuild-walks-every-tab](../bugs/20261122-palette-rebuild-walks-every-tab.md)
