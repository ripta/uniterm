# The palette rebuilds and filters every tab of every pane while it shows

**Status:** fixed 2026-12-09. [UTERM-058](../proposals/UTERM-058-palette-tab-work-on-the-main-thread.md) M3 fixed
it, in the commit "Rank the palette's tabs off the main thread". The tab report that feeds it came with the commit
"Name what changed in every tab report". The cost was measured in "Measure what the palette's tab work costs at 1,000
and 10,000 tabs".
**Fixed:** 2026-12-09
**Estimate:** large; two non-trivial design decisions. See "Estimate notes".

## Observed

The command palette shows while a background page in a large browser pane changes its title in a loop. Each change
schedules a palette rebuild. Each rebuild walks every tab of every pane on the main thread. Each keystroke in the
palette runs that same full rebuild, with no coalescing.

## Cause

- `schedulePaletteRefresh` (`Packages/UnitermKit/Sources/WindowKit/MainWindowController+Palette.swift`, about lines
  166-176) coalesces rebuilds to at most one per 100 ms while the palette shows.
- Each rebuild (about lines 132-162) walks every tab of every pane. It neutralizes each title and detail, and looks the
  tab up in the recency list.
- Each keystroke calls `refreshCommandPalette` through `onQueryChange` (about line 17). That runs the full rebuild, not
  just a filter, and nothing coalesces it.
- A pane tree change also calls `refreshCommandPalette` directly from `onTreeChange` (`MainWindowController.swift`,
  about line 299), again with no coalescing. The same change then fires `onLayoutChange`, which schedules a second
  rebuild 100 ms later (about lines 302-305).
- A focus change and each divider step fire `onLayoutChange` too (`PaneAreaView.swift`, about lines 19-22, 383, and
  395), so each schedules a full rebuild while the palette shows.
- One pane's tab change rebuilds every pane of the window (`appletTabsDidChange`, about lines 1455-1461). UTERM-002's
  live-query decision says the palette re-reads that pane's list.
- `chooseTab` (about line 204) and scripting's tab lookups (`WindowScripting.swift`, about lines 546 and 795) scan the
  published list once per call.
- ADR-08 allows only local work whose duration uniterm bounds on the main thread. A pane has no tab cap.

## Repro

None run. Suggested: open a browser pane of 10,000 tabs, show the palette, and have a background page set its title on
a timer. Time each rebuild and each keystroke's filter. Expected: a cost that does not grow with the tab count.
Suspected actual: up to 10 full rebuilds a second, and one more full rebuild per keystroke.

## Fix

UTERM-053 keeps this out of its scope. A fix needs a design call: an incremental palette index fed by per-tab change
reports from every applet, which adds a host contract, or a bound on how many candidates a rebuild and a filter visit.

## Estimate notes

Traced on 2026-11-23 against the current code. `tabCandidates(target:)` loops over every pane and every tab of
`publishedTabs.all`. It neutralizes each title and detail and builds a `PaletteEntry` for each. It then builds a `Set`
of keys and runs `firstIndex` on the recency list for each tab. `schedulePaletteRefresh` bounds the rebuilds to one per
interval, not the work in each. The cost was not measured.

No accepted proposal owns the fix. The browser tab-count proposal rules the palette out of its scope and points at this
bug.

Decisions that are not trivial:

- Whether to bound the candidates a rebuild and a filter visit, which changes what the palette lists for a pane with
  many tabs, or to keep every tab listed and add an incremental index.
- For an incremental index, the per-tab change report is a new host contract that every applet must implement.

The fix would touch `MainWindowController+Palette.swift`, `PaletteListing`, the applet tab-list contract, and every
applet that publishes tabs.

## Fixed

Each cause was checked against the tree on 2026-12-09.

- A rebuild no longer walks every tab. A worker owns an index of every tab's neutralized text, and the window sends it
  one update for each change. A background change updates the rows on show in place, coalesced.
- A keystroke sends the query to the worker, which ranks off the main thread. It walks no tab on the main thread.
- A tree change, a focus change, and a divider step send the worker a refresh or the pane order. None reads a tab.
- A pane's tab change reads the tabs it names, by ID, and not every pane of the window.
- `chooseTab` no longer checks `contains` before `selectTab(id:)`. The lookups in `WindowScripting.swift` go through
  the applets' maps from ID to tab. The one leftover scan, the tab title in `tabFacts`, now reads by ID.

The palette still walks every tab of the panes a controller reaches once per show, once per explicit update, and once
per report that can change the target tab. That walk is declared in UTERM-058 and filed as
[20261209-palette-go-tos-walk-every-tab-of-controlled-panes](20261209-palette-go-tos-walk-every-tab-of-controlled-panes.md).
It is a different cost from the one this bug names.
