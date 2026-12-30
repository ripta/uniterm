# The data viewer's filter row overlaps itself in a narrow pane

**Status:** fixed 2026-12-30
**Fixed:** 2026-12-30
**Observed:** 2026-12-24
**Estimate:** small; one open design decision, what gives way in the filter row when the pane is narrow
**Purpose:** the filter field hides rows that do not match, per
`spec/proposals/UTERM-009-data-viewer-applet.md:296`. The field is the control, so a field with no width defeats it.
**Reach:** anyone who opens a data file in a split pane. A 41-character file name leaves the field no width in a pane of
350 points or less, and a pane may be 200 points wide.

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

## Verified 2026-12-28

Reproduced with a temporary package test in the VM. It hosted the data viewer's view at pane widths from 600 down to
197 points, printed each control's frame, and drew PNGs. The test was removed. The app itself was not run.

- With `sales.csv`, the field is 78 points wide at a 260-point pane and its placeholder is cut to "Filte". At 197
  points it is 15 points wide. It draws over the caption, which shows "FIL", and over "Open...".
- With a 43-character name, it is worse than first filed. The field is 30 points wide at 400 and has zero width at 350
  and below. There is nowhere to see typed filter text or to click.
- The caption's own frame stays whole. It looks cut because the field draws over it.
- The cause: the search field has no intrinsic width, so nothing holds it open. It gives way before the name does,
  although the name is set to truncate in the middle.

## Is it a bug?

Yes. The filter field can vanish, and the pane loses a control it offers. A pane may be 200 points wide, per
`minimumPaneSize` in `Packages/UnitermKit/Sources/PaneModel/Geometry.swift:39`. A long file name brings it on in a
350-point pane. The case for harmless is that such panes are rare. It fails because an ordinary split with a long name
reaches it. No doc states a narrow-pane rule for this row.

## Open decision

Holding the field at a usable width, so that the name truncates first, is clear. It is not enough near 200 points, where
"Open...", the caption, and the margins take about 135 points before the name. What goes next is a visible choice: hide
the caption, shorten the button to an icon, drop the name, or put the field on a row of its own.

Settled 2026-12-30 by the user: the filter moves to a line of its own.

## Fixed 2026-12-30

A long name shortens first. When the filter field would still have less than 190 points, the caption and the field move
to a second line, and the name and "Open..." keep the first. The field is 145 points wide in a 200-point pane. The row
is `FilterRow` in `Packages/UnitermKit/Sources/DataViewerApplet/FilterFindChrome.swift`, which `DataViewerView.swift`
uses. `testTheFilterFieldKeepsItsRoomInANarrowPane` covers it.

Two faults beside it have their own files:
[the find bar](20261230-the-data-viewers-find-field-vanishes-in-a-narrow-pane.md) and
[the row count](20261230-the-filters-row-count-hides-typed-text-in-a-narrow-pane.md).
