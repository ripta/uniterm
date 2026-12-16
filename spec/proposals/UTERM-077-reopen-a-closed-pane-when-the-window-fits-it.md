# UTERM-077: Reopen a Closed Pane When the Window Fits It

**Status:** draft
**Created:** 2026-12-10
**Updated:** 2026-12-15

## Dependencies

- UTERM-013, whose Cmd-Shift-T reopen asks the pane tree to take a closed pane back

## Impacts

None known.

## ADR Deviations

None.

## Summary

Cmd-Shift-T reopens a closed pane whenever the window has room for it. Today a window that is exactly as wide as its
panes' minimums refuses the reopen when the sibling panes have uneven weights. The refusal says the pane "does not fit
in the window. Make the window larger, then try again." The window is as large as it was before the pane closed.

## Motivation

`PaneTree.insert(at:in:)` tries two weight sets. The first gives the reopened pane the weight it was closed with. The
second gives it an equal share. Both go through the private `fits`, which lays the candidate out by weight alone, with
no clamping. It refuses any candidate that leaves a pane under its minimum.

In a window with no spare width, every pane must get exactly its minimum. Any uneven pair of siblings puts one of them
under it. The tree's own minimum size says the panes fit, and `insert` never tries the layout that proves it.

A probe at 610 by 400, with a 200 point minimum and a 5 point divider, closed the middle of three panes and asked
`canInsert` for its placement.

| Weights | `canInsert` |
|---|---|
| 1/3, 1/3, 1/3 | true |
| 0.3333, 0.3333, 0.3334 | false |
| 0.4, 0.3, 0.3 | false |

The app's own commands produce uneven weights. `PanePlacementTests` splits, closes, and reopens panes and ends with
0.46875, 0.25, and 0.28125.

`layOut` calls the same `fits` and throws `noRoom` for the same reason. So does the new-window check
`paneAreaHoldsItsPanes`. A fix limited to `insert` leaves those paths refused.

`split(_:axis:in:)` makes its own unclamped check inline, without calling `fits`. It checks the target and the new pane
on the unclamped layout, then the tree's minimum. A change to `fits` does not reach it. Whether it refuses a split that
the clamped layout would fit, when weights are uneven, was not probed.

The bug is filed as `spec/bugs/20261205-reopen-refused-in-a-window-that-fits-the-pane.md`. A design critic and two
sweeps disputed whether the weights choice is trivial. This proposal settles it.

## Design Decisions (Settled)

None yet.

## Design Decisions (Open)

### Is the refusal a bug at all?

Candidates, with "no change" first:

- Keep the refusal and reword the message, since the window does fit the pane. The reopen stays unavailable until the
  user widens the window. This is the plain behavior, with no new weights logic.
- Make the reopen work, by one of the options in the next question.

### Which weights does the reopened tree take?

Applies when neither tried weight set fits and the tree's minimum does.

- Keep the recorded weights, and judge `fits` on the clamped layout. The window shows the clamped layout anyway, and no
  weight is lost. `fits` is shared, so `layOut` and the new-window check change too. The test
  `testAWeightThatDoesNotFitFallsBackToAnEqualShare` pins the equal-share fallback and would change. It runs at 1000
  points wide, far above the tree's 200 point minimum. A 0.05 weight gives the new pane 50 points by weight, so today's
  check refuses it and the equal share follows. A clamped check would accept 0.05, since the clamped layout gives the
  pane its 100 point minimum. The test would then see 0.95 and 0.05.
- Checked 2026-12-15: `allocate` in `PaneLayout.swift` pins each child below its minimum at that minimum and shares the
  rest by weight. So the clamped layout keeps every minimum whenever the tree's minimum fits. A clamped `fits` reduces
  to the check `fits` already makes last, that `candidate.minimumSize` fits the size. That check does not depend on
  weights, so under the first option the equal-share fallback could never succeed where the recorded weight failed.
- Rewrite every split's weights from the clamped frames. Each pane keeps the width it shows now. A later widening no
  longer restores the user's proportions. Rewriting only the split the pane goes into is not enough, since an uneven
  split elsewhere still fails.
- Give every child of the affected split an equal share. This loses the siblings' weights. It moves dividers more than
  the first option does in a window wider than the minimum. An unequal nested layout can still fail.

### Do `layOut` and the new-window check change too?

- Change the shared `fits`, so all three callers agree.
- Add a helper for `insert` alone. `layOut` keeps throwing `noRoom` for the same window, so the layout and the reopen
  disagree.

Checked 2026-12-15: the private `fits` has two callers, `insert` and `layOut`. The public `fits(in:)` has one app
caller, `paneAreaHoldsItsPanes`, which `WindowSet` calls. `split(_:axis:in:)` makes its own unclamped check inline and
calls neither. "All three callers" leaves it out, so either option should say whether `split` changes too.

## Risks

- **A clamped `fits` accepts a weight the old check refused** — likelihood: medium, impact: medium. Mitigation: a test
  above the minimum pins which weights are kept, since a test at exactly 610 points cannot tell the candidates apart.

## Milestones

### M1: Reopen in a window that fits the tree

**Status:** NOT STARTED

Milestones wait for the open questions above.

- Closing the middle of a 0.4, 0.3, 0.3 row and reopening it at 610 by 400 succeeds, and every pane is 200 points wide.
- The 0.3333, 0.3333, 0.3334 row succeeds too.
- A test above the minimum pins which weights the tree keeps.
- `PlaceholderPaneReviewUITests` reopens without widening its window first.

## Decision Log

- 2026-12-10: Drafted from the bug file after a triage run. The user chose to open a proposal over fixing it now.
- 2026-12-15 (discovery run): Facts checked against the code before design review. Correction of fact: the first
  weights option said the fallback test "keeps a 0.05 weight today in a window where its minimum does not fit, and the
  new check would keep it in a window where it does." The test runs at 1000 points and discards 0.05 today. The Summary
  said "The refusal message says the window is too small", and now quotes the message. Added: `split` makes its own
  unclamped check outside `fits`, and a clamped `fits` makes the equal-share fallback dead. No decision was made.

## References

- `spec/bugs/20261205-reopen-refused-in-a-window-that-fits-the-pane.md`
- UTERM-013: Cmd-Shift-T reopen
