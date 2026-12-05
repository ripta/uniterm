# Splitting a pane moves its untouched neighbor by a few points

**Status:** fixed
**Fixed:** 2026-12-04
**Estimate:** medium; one non-trivial decision and one scope question, named by the 2026-11-28 sweep's design check.
The cause below holds. Keeping pixel lengths on split alone moves the nudge to close. Today, Split Down and then closing
the new pane is exact, because the two errors cancel. With the split fixed, that close grows the neighbor by 2.5
points. `close` takes no size, so keeping lengths there too means `close(_:in:)`. That is a public signature change,
with one app caller and about 27 test call sites. The decision is to fix split only, to fix split and close, or to make
weights count dividers model-wide, which `Node.swift`'s normalization note now accepts as a small drift. The scope
question is whether `insert(at:in:)` changes too. It has the same shape, and its doc says siblings share the rest of
the placement's weight. `split` already receives the area's size and the divider thickness, and the saved layout
format does not change.

## Observed

`DockedPaletteUITests/testADockedPaletteOverASplitResizesNothingAndHandsClicksToThePaneUnderIt` plants a window with
a left pane and a right column of two panes. It runs Split Down on the lower-right pane. On 2026-11-28 the
upper-right pane's frame changed from `(603, 349, 497, 305)` to `(603, 349, 497, 302)`: 3 points shorter. Only the
lower-right pane was split, so its neighbor should keep its frame. The test holds the check in `XCTExpectFailure`.

## Not known

Whether the 3 points come from rounding the column's weights when a divider is added, from the new pane's minimum
height, or from the planted layout's weights. Whether it happens without a docked palette open. A package test on
`PaneTree` that splits one child of a column and compares the sibling's frame before and after would settle it.

## Confirmed 2026-11-28

A package test reproduces it with no docked palette. A tree with dividers 5 points thick, a column of two panes in a 1000 by 605 area, then Split Down on the lower pane. The upper pane's frame goes from `(0, 0, 1000, 300)` to `(0, 0, 1000, 297.5)`. The UI test's 3 points is that 2.5 after rounding.

## Cause

`Node.splitting` in `Packages/UnitermKit/Sources/PaneModel/PaneTree.swift` halves the target's weight and inserts the new pane when the target's parent split runs along the same axis. Siblings keep their weights.

`Split.place` in `PaneLayout.swift` computes each length as `available * weight`, where `available` is the split's length minus one divider per gap. A new child adds a divider, so `available` shrinks by 5. Every sibling shrinks by `weight * 5`. Here the upper pane's weight is 0.5, so it loses 2.5.

The weights are not rounded, and the new pane's minimum height plays no part. A split of a pane whose parent runs along the other axis wraps the pane in a new split. That path moves no sibling.

## Fix

Keep the weights summing to 1, and choose them so every sibling keeps its length. Let `A` be the parent's `available` before the split and `g` the divider thickness. After the split, `A' = A - g`.

- A sibling's weight becomes `w * A / A'`.
- The target's two halves each get `(w * A - g) / 2 / A'`.

The parent's rect comes from the layout of the tree before the split, which `PaneTree.split` already has the size for. Files: `PaneTree.swift`, and `Node.swift` if the weight rewrite lives there. The regression test goes in `PaneTreeTests.swift`. It uses the setup above and asserts that the upper pane's frame is unchanged. It fails on the current code with 297.5 against 300. The wrapper in `DockedPaletteUITests/testADockedPaletteOverASplitResizesNothingAndHandsClicksToThePaneUnderIt` goes once the fix lands.

Not checked: `insert(at:in:)` adds a same-axis sibling too, and may shift neighbors the same way. A fix pass should look.

## Decided 2026-12-04

The user chose to fix split and close. Both keep an untouched neighbor's length to the point. Close takes the area's
size, as `close(_:in:)`, so it can give the removed pane's length and its divider to the neighbors without shifting
the rest. The fix updates the app caller in `PaneAreaView` and the test call sites.

`insert(at:in:)` does not change. Its doc says the inserted pane takes its weight and its siblings share the rest, so
its siblings are meant to resize.

## Fix

"Keep untouched neighbors exact when a pane splits or closes". A split along its parent's axis takes the new divider's room from the two halves alone, and rewrites the other weights to keep their lengths. Close, now `close(_:in:)`, gives the removed pane's length and its divider to its neighbors, and every other sibling keeps its length. `PaneTreeTests` pins the split, a middle close, an end close, and a nested column. The split and close tests failed before the fix.

Split followed by close returns the starting layout only when the new pane is the last child of its parent. A new pane in the middle has two neighbors, and close gives each half of its space, as its doc has always said. So the pane that was split gets back only half. Exactness also assumes no pane sits at its minimum size, since the lengths come from the clamped layout.
