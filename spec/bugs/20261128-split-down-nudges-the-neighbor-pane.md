# Splitting a pane moves its untouched neighbor by a few points

**Status:** open, not confirmed outside one UI test
**Estimate:** small. The cause is not traced.

## Observed

`DockedPaletteUITests/testADockedPaletteOverASplitResizesNothingAndHandsClicksToThePaneUnderIt` plants a window with
a left pane and a right column of two panes. It runs Split Down on the lower-right pane. On 2026-11-28 the
upper-right pane's frame changed from `(603, 349, 497, 305)` to `(603, 349, 497, 302)`: 3 points shorter. Only the
lower-right pane was split, so its neighbor should keep its frame. The test holds the check in `XCTExpectFailure`.

## Not known

Whether the 3 points come from rounding the column's weights when a divider is added, from the new pane's minimum
height, or from the planted layout's weights. Whether it happens without a docked palette open. A package test on
`PaneTree` that splits one child of a column and compares the sibling's frame before and after would settle it.
