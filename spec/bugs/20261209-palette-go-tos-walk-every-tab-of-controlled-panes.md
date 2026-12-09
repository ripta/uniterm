# Showing the palette on a controller's tab walks every tab of each pane the controller can act on

**Status:** open
**Estimate:** medium; one design decision, where the go-to links read their tabs from when the index holds them in no
single window.
**Found:** 2026-12-09, in the work for UTERM-058 M3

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
