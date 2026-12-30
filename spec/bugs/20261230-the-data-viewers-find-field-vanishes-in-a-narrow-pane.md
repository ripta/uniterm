# The data viewer's find field vanishes in a narrow pane

**Status:** open
**Observed:** 2026-12-30
**Purpose:** find takes a query and steps through its matches, per
`spec/proposals/UTERM-009-data-viewer-applet.md:415`. A field with no width cannot show the query.
**Reach:** anyone who presses Cmd-F in a data viewer in a narrow split pane. A pane may be 200 points wide.

## Observed

The find field shrinks to nothing, and the bar runs past the pane's trailing edge. The filter row above it is stretched
past the edge too.

## Cause

The find field has no width of its own, and everything else in `FindStrip` keeps its full width. `FindStrip` is in
`Packages/UnitermKit/Sources/DataViewerApplet/FilterFindChrome.swift`.

## Repro

Measured in a temporary package test, since removed, with the count "1 of 1 match". The app itself was not run.

| Pane width | Find field | Find bar | Room for the bar |
|---|---|---|---|
| 400 | 163.5 | 384 | 384 |
| 350 | 113.5 | 334 | 334 |
| 260 | 23.5 | 244 | 244 |
| 200 | 0 | 220.5 | 184 |

A longer count, such as "1 of 2 matches in 2 of 3 rows", leaves less. Expected: the field keeps room to type, and the
bar stays inside the pane.

## Fix

One design call: what gives way. The options are a second line for the count and buttons, as the filter row does, or
hiding the caption or the count. A second line hides nothing.

[One shared find bar](20261224-the-text-and-data-viewers-each-build-a-find-bar.md) is already chosen for both viewers,
so settle this with it.
