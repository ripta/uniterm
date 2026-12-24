# The data viewer's filter row overlaps itself in a narrow pane

**Status:** open
**Observed:** 2026-12-24

## Observed

In a 400-point window split in two, the "FILTER" caption is cut to "FILT", and the filter field runs into the "Open..."
button. It looks the same in light and dark.

## Repro

Open a data file in one of two side-by-side panes of a 400-point window. Expected: every part of the row that shows is
whole, and no part covers another. The File Explorer's UI test takes screenshots that show it.

The cause is not traced. The row is `fileRow` in `Packages/UnitermKit/Sources/DataViewerApplet/DataViewerView.swift`.

## Fix

Let one part of the row give way when the pane is narrow. That needs a choice of what goes first: the caption, the
file's name, or the button's title. The field has its own placeholder, "Filter rows", so hiding the caption loses the
least.
