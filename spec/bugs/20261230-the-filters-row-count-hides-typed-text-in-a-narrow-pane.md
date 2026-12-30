# The filter's row count hides the typed text in a narrow pane

**Status:** open
**Observed:** 2026-12-30
**Purpose:** the filter field hides rows that do not match, per
`spec/proposals/UTERM-009-data-viewer-applet.md:296`. The user needs to see what they typed.
**Reach:** anyone who filters a data file in a pane near 200 points wide, the smallest allowed. A count with more digits
reaches it in wider panes.

## Observed

While a filter is on, the field shows a count such as "5 of 250 rows" inside it. In a narrow pane the count takes nearly
all the room, so little or none of the typed text shows.

## Cause

`FilterFieldCell.searchTextRect` in `Packages/UnitermKit/Sources/DataViewerApplet/FilterFindChrome.swift` takes the
count's width and 6 points from the text, however little is left.

## Repro

In a 200-point pane the field has 87 points for text and count together. These are worked out from measured widths:

| Count | Count's width | Left for the typed text |
|---|---|---|
| 2 of 3 rows | 63 | 18 |
| 5 of 250 rows | 77 | 4 |
| 1,234 of 250,000 rows | 126 | 0 |

Expected: a short word shows whole.

## Fix

One design call: where the count goes when it does not fit. It can hide, and stay available to VoiceOver. It can shorten
to "5 of 250". Or it can move out of the field, such as beside the file's name, which keeps both readable.
