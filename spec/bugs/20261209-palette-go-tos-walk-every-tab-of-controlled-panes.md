# Showing the palette on a controller's tab walks every tab of each pane the controller can act on

**Status:** fixed 2026-12-12
**Fixed:** 2026-12-12. Each pane's tab store now keeps an index of its tabs by the grant that can act on them. The
go-to links read that index, so they read a controller's own tabs and walk no others. See "Fix note (2026-12-12)".
**Estimate:** medium; no open design decisions. The earlier estimate was large, with two decisions that both assumed
one index across windows. An index in each pane's store needs neither. See the fix note.
**Found:** 2026-12-09, in the work for UTERM-058 M3

**Re-estimated:** 2026-12-12 (unattended triage; still large, needs design). The code matches this report.
`controlledTargets(of:)` still walks `publishedTabs.all` per reachable pane, and `goToLinks(target:)` in
`MainWindowController+Palette.swift` caches the result. UTERM-058 files the walk as this bug, so it is not a contract
that makes the walk intended. Non-trivial decisions: who owns a cross-window index, and how an authority-marker change
reaches it. Not run: the 10,000-tab repro.

## Observed

When the tab the palette opens on carries a controller's chip, showing the palette lists a go-to row for each tab the
controller can act on. `MainWindowController.controlledTargets(of:)` in
`Packages/UnitermKit/Sources/WindowKit/MainWindowController+GoTo.swift` builds that list. It reads
`applet.publishedTabs.all` for each pane the controller reaches, in every window the controller reaches, on the main
thread. A copy of every tab is made, so the cost grows with the controller's reach.

The walk now runs once per show, once per explicit palette update, and once per report from the target pane that may
change the target tab. It no longer runs per keystroke or per background wake. UTERM-058 M3 caches the links between
those events.

## Cause

The go-to rows need the tabs that carry the controller's authority marker. The palette's index lives in one window and
holds neutralized rows, not markers. The controller's reach spans windows, so the window cannot read the answer from its
own index.

## Repro

Not run. By inspection: attach a controller to a pane, give a browser pane in its reach 10,000 tabs, and show the
palette on the controller's tab. The show reads 10,000 tab values on the main thread.

## Fix

UTERM-058 declares the walk under ADR Deviations, bounded by the tabs the controller reaches and by those events. A
fuller fix derives the links from an index that spans windows. Each window's index would keep the authority marker
beside each tab's entry, and the window set would join the answers. That needs a decision on who owns a shared index,
and on how a marker change reaches it.

## Fix note (2026-12-12)

Confirmed with a test through the window. `testFindingAControllersTabsReadsOnlyThoseTabsWhateverTheTabCount` in
`PaletteMainThreadReadTests` gives a controller three tabs of a browser pane. On the unfixed code, finding them read
10, 100, and 1,000 entries at those tab counts. It now reads 3 at each. The 10,000-tab repro was not run.

The two decisions in the earlier estimate went away, and nothing was decided in their place:

- Who owns the index: no index spans windows. Each pane's tab store already owns its entries and is their one writer,
  so it keeps the index. The window still loops over the panes a controller reaches, which is bounded by panes.
- How a marker change reaches it: a marker changes only through an entry's update, which already tells its store.
  The store also indexes at an insert and a reconcile, and drops a tab at a remove.

The links keep their order: tab order within a pane, panes in tree order, windows in menu order.

Files changed:

- `AppletKit/AppletTab.swift`: the store's index by grant, and `ids(withAuthorityOf:)` on the list.
- `WindowKit/MainWindowController+GoTo.swift`: `controlledTargets(of:)` reads the index.
- `AppletKitTests/AppletTabAuthorityIndexTests.swift`: the index against a walk of every tab, over random writes.

What stays as it was: the links are still cached between the events UTERM-058 names. A test applet that builds a
new list at every read still pays for that list. No shipped applet with many tabs does.
