# UTERM-077: Reopen a Closed Pane When the Window Fits It

**Status:** implemented
**Created:** 2026-12-10
**Updated:** 2026-12-20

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
on the unclamped layout, then the tree's minimum. A change to `fits` does not reach it. A probe showed it refuses splits
the window has room for. At 400 by 600, with a 100 by 50 minimum and no divider, a row at 0.9 and 0.1 shows its second
pane 100 wide. A split of that pane across the other axis is refused, since the unclamped layout gives it 40.

The bug is filed as `spec/bugs/20261205-reopen-refused-in-a-window-that-fits-the-pane.md`. A design critic and two
sweeps disputed whether the weights choice is trivial. This proposal settles it.

## Design Decisions (Settled)

### Is the refusal a bug at all?

Candidates were to keep the refusal and reword the message, or to make the reopen work.

Make the reopen work. The window would show every pane at its minimum, so the refusal turns down a layout the window
already displays. No message a user can act on explains it, and the only workaround is to widen the window. The same
refusal reaches `layOut`, a column split, and the new-window check. A window opened with prepared panes has no
widen-first workaround, since it throws `noRoom` before it shows.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### Which weights does the reopened tree take?

Applies when neither tried weight set fits and the tree's minimum does. Candidates were to keep the recorded weights and
judge the clamped layout, to rewrite every split's weights from the clamped frames, to rewrite only the split the pane
goes into, or to give the affected split an equal share.

Keep every recorded weight, the reopened pane's included, and judge the fit on the clamped layout. `allocate` pins each
child below its minimum at that minimum and shares the rest by weight. So the clamped layout keeps every pane at its
minimum whenever the tree's minimum fits. The check reduces to `candidate.minimumSize` fitting the size, which `fits`
already makes last. The per-pane loop over the unclamped layout goes.

The equal-share fallback can then never succeed where the recorded weight failed, so it goes too, with its part of the
`insert` doc comment. `testAWeightThatDoesNotFitFallsBackToAnEqualShare` changes to expect 0.95 and 0.05. At 1000 wide
with a 100 minimum, the reopened pane then shows 100 wide beside 900, where today it gets 500. That is where it sat when
it closed, and what ADR-05 P5 asks of undo: the same place.

The window already shows the clamped layout for any tree whose minimum fits, since `layout(in:)` clamps. So kept weights
bring in no new kind of state. Rewriting every split loses the user's proportions on a later widening. Rewriting only
the affected split, or an equal share, still fails on an uneven split elsewhere.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### Do `layOut` and the new-window check change too?

Candidates were to change the shared `fits` and give `split` a check on the target's shown frame, to change `fits` and
make `split` use it, to change `fits` and leave `split` alone, or to add a check for `insert` alone.

Change the shared `fits`, so `insert`, `layOut`, and the public `fits(in:)` behind `paneAreaHoldsItsPanes` all judge
the clamped layout. Give `split` its own check on the target's shown, clamped frame. Along the split axis, each half is
the shown length less one divider, halved, and must hold the minimum. Across the axis, the shown extent must hold it.
The tree's minimum is still checked after, for a window smaller than the tree's minimum, such as one `open(restoring:)`
opened. There the frames overflow, and the check needs a comment that names that case.

That keeps split's documented contract. The new pane takes half of the target's space, and every other sibling keeps
its length. A split along the target's own axis sets that split's weights from its clamped lengths, as the next decision
says, so the result is exact beside a pinned sibling and with a nonzero divider. A split across the axis wraps the
target in a new even split and leaves the ancestors' weights alone. Amended 2026-12-15; see Decision Log.

Making `split` use the clamped `fits` would let a split shrink panes the user did not touch. Leaving `split` alone keeps
the probe's refused column split. A check for `insert` alone leaves `layOut` and the new window refusing the same tree.

A program's `layOut` with uneven weights in a tight window now succeeds where it threw `noRoom`. The change only relaxes
refusals, no doc promises that weights are realized, and the external API is at version 0.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### Does a divider drag follow the shown layout?

`moveDivider` says space moves between the two adjacent children and no other child changes. `close` says every other
sibling keeps its length, and a same-axis split says the same. Each one's weight math assumes lengths follow weights,
which pinning breaks. A row of 0.45, 0.05, 0.5 at 1000 wide, with a 100 minimum and no divider, shows 426.3, 100, and
473.7. Dragging the first divider 100 points left gives 310, 190, and 500, not 326.3, 200, and 473.7, and the call
reports a move of 100 where the divider moved 116.3. Closing the first pane gives 500 and 500, not 526.3 and 473.7. A
split beside a pinned sibling with a 5 point divider drifts by a fraction of a point. Kept weights make a pinned pane
after a reopen common.

Candidates were to file the drift as its own bug, to rewrite the dragged split's weights only, to rewrite only the free
children, to withdraw the length contracts in the docs, or to give all three mutators one rewrite.

All three mutators use one helper. It runs after normalization, on every split whose children changed. That includes
a split that took the children of a collapsed split merged into it. It sets each child's weight from the length the
operation means, over the sum of those lengths. That length is the child's shown length before the operation, with the
move, the close, or the split applied, never the length today's weight math would give. A child at its minimum gets
its minimum over the sum, so `allocate` gives back every length. The divider lands where `moveDivider` reports, and no
other child of a changed split moves. Every other split keeps its weights. `insert` keeps recorded weights, as
decided above.

A close can collapse a split and merge the survivor into a same-axis grandparent. Normalization scales the merged
weights by the collapsed split's weight, which assumes lengths follow weights. At 1000 wide with a 100 minimum and no
divider, a row of 0.01, 0.59, and a column holding a pane above a 0.9, 0.1 row shows its second pane 536.4 wide.
Closing the pane in the column merges the inner row into the outer one, and the second pane moves to 496.8. The helper
runs on the merged split, so it stays at 536.4. It also removes the divider shift that the merge's doc comment bounds.

Dividing by the sum, not by the available length, keeps the weights summing to 1 when the layout overflows. A move of
zero changes no weight. The doc already says nothing changes then.

Keeping the other children's weights cannot work in general. A child that leaves its pin needs a weight that matches
its length, and so do the rest. Rewriting only the free children needs a check that the pinned weights stay pinned,
and a fallback when they do not.

This leaves one thing. In the split the user changed, a pinned child's smaller recorded weight gives way to its shown
length over the sum. A later widening grows it with that split's other children, in proportion to what it showed.
Other splits keep their recorded weights. The plain behavior applies in a window smaller than the tree's minimum too.
A close there sets the split's weights from the minimums.

A close can still move a pane in an ancestor split. Closing a pane can lower a split's minimum, which un-pins it in
its parent. At 1000 wide with a 100 minimum, a row holds P at 0.9 beside a column at 0.1. The column holds Q above a row
of R and S, so its minimum is 200, and P shows 800. Closing R drops the column's minimum to 100, and P grows to 900.
The helper does not visit the outer row, since its children did not change. Today's code does the same.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

## Design Decisions (Open)

None.

## Risks

- **A clamped `fits` accepts a weight the old check refused** — likelihood: medium, impact: medium. Mitigation: a test
  above the minimum pins which weights are kept, since a test at exactly 610 points cannot tell the candidates apart.
- **A program's uneven weights show clamped, with no signal** — likelihood: low, impact: low. A `layOut` plan in a tight
  window now succeeds and shows panes at their minimums where it threw `noRoom`. Accepted: the window already shows a
  clamped layout whenever it shrinks, no doc promises that weights are realized, and the API is at version 0.
- **A close in a window smaller than the tree's minimum resets that split's weights** — likelihood: low, impact: low.
  The shown lengths there are the minimums, so the split's weights become their ratios. Accepted: such a window comes
  only from a restore onto a smaller screen, the panes stay at their minimums either way, and one drag sets the
  proportions again.

## Milestones

### M1: Room checks and weights follow the shown layout

**Status:** DONE

- Closing the middle of a 0.4, 0.3, 0.3 row and reopening it at 610 by 400 succeeds, and every pane is 200 points wide.
- The 0.3333, 0.3333, 0.3334 row succeeds too.
- At 1000 wide with a 100 minimum, reopening a pane recorded at 0.05 keeps 0.95 and 0.05, and shows 900 and 100.
- A `layOut` plan with uneven weights succeeds in a window that holds the tree's minimum, and
  `testALayoutThatDoesNotFitChangesNothingAndUsesNoID` still refuses with `noRoom`.
- The new-window check accepts a prepared layout with uneven weights at the tree's minimum.
- At 400 by 600 with a 100 by 50 minimum, a 0.9, 0.1 row splits its second pane across the other axis. A split of that
  pane along the row is still refused, since its halves would be 50 wide.
- A split with a nonzero divider beside a pinned sibling leaves every other pane's frame unchanged.
- `testSplitBelowTheMinimumIsRefusedAndChangesNothing` passes unchanged.
- In a window narrower than the tree's minimum, a column split whose shown height holds two panes is still refused, and
  the tree is unchanged.
- Reopening a pane inside a group at the tree's minimum, with uneven weights, succeeds.
- Dragging the first divider of a 0.45, 0.05, 0.5 row 100 points left at 1000 wide shows 326.3, 200, and 473.7, and
  reports a move of 100.
- Closing the first pane of that row shows 526.3 and 473.7.
- In that merge scenario, closing the pane in the column leaves the outer row's second pane 536.4 wide, and the inner
  panes 263.6 and 100. `testMergeShiftsPanesByTheDividerArithmetic` changes to expect no shift.
- `testDraggingStopsAtTheMinimum` and the close tests that assert exact weights still pass. Expected values that
  change are recomputed from lengths, never loosened.
- The merge check fails when the helper reads lengths from the weights normalization scaled.
- Checks on the helper assert the shown lengths, not the weights, since a length at its minimum can come back a hair
  under it.
- A drag against a minimum, or in a window smaller than the tree's minimum, that moves nothing changes no weight.
- Every rewritten split's weights sum to 1, the overflowing case included.
- `PlaceholderPaneReviewUITests` reopens without widening its window first.

**As built:**

- The bug's regression tests were written first and run on the unfixed code in the `uniterm-ui` VM. They failed for
  the reasons the Motivation gives: the 0.4, 0.3, 0.3 reopen at 610 by 400 threw `belowMinimumSize`, the 0.05 reopen
  came back at 0.5 and 0.5 and showed 500 and 500, and the probe's column split at 400 by 600 threw
  `belowMinimumSize`. The drag and close checks showed the drift the fourth decision describes, and a blocked or zero
  drag rewrote the pinned pane's weight.
- The helper treats a split as changed when it is the dragged one, or when it holds a different number of children than
  before the operation. A collapsed split whose lone child takes its place in the parent leaves that parent's weights
  alone, since no length there changed.
- `PlaceholderPaneReviewUITests` now reopens at the window's minimum. It and `PaneTreeUITests` pass in the VM.

## Decision Log

- 2026-12-10: Drafted from the bug file after a triage run. The user chose to open a proposal over fixing it now.
- 2026-12-15 (discovery run): Facts checked against the code before design review. Correction of fact: the first
  weights option said the fallback test "keeps a 0.05 weight today in a window where its minimum does not fit, and the
  new check would keep it in a window where it does." The test runs at 1000 points and discards 0.05 today. The Summary
  said "The refusal message says the window is too small", and now quotes the message. Added: `split` makes its own
  unclamped check outside `fits`, and a clamped `fits` makes the equal-share fallback dead. No decision was made.
- 2026-12-15: Review start: 1 milestone, 0 settled decisions, 1 risk, no `**Live after:**` lines or row gates, no
  out-of-scope statements; at commit "Record what discovery found for the six draft proposals". The user asked for an
  autonomous review of the three open questions.
- 2026-12-15: Probe, in a temporary package test that was removed after: at 400 by 600, with a 100 by 50 minimum and no
  divider, a row of two panes at 0.9 and 0.1 shows the second pane 100 wide. `canSplit` across the other axis refuses
  it, and `fits(in:)` returns false for that tree. `split` keeps the ancestors' weights and checks the unclamped
  layout, so it refuses splits the window has room for.
- 2026-12-15 (autonomous): Make the reopen work, since the refusal turns down a layout the window already shows.
  Converged in 1 pass.
- 2026-12-15 (autonomous): Keep every recorded weight and judge the fit on the clamped layout, and drop the equal-share
  fallback it makes dead, since no weight is lost and the pane returns where it was. Converged in 1 pass.
- 2026-12-15 (autonomous, addition): Change the shared `fits` for `insert`, `layOut`, and `fits(in:)`, and give
  `split` a check on the target's shown frame, since that ends every refusal of a shown layout and keeps split's
  contract. Converged in 1 pass. M1 got checks for the 0.05 reopen, `layOut`, the new window, the column split, a pinned
  sibling with a divider, and the unchanged split test. The split check brings in the split path, beyond the reopen the
  Summary names.
- 2026-12-15: The Motivation said whether `split` refuses a split the clamped layout would fit "was not probed." The
  probe above settles it, and the Motivation now says so.
- 2026-12-15 (autonomous, addition): Give `moveDivider`, `close`, and a same-axis split one helper that sets the
  changed split's weights from its clamped lengths, since each breaks its own length contract beside a pinned pane, and
  kept weights make that common. Brings in the drag and close paths. Converged in 1 pass on the option the critic
  added.
- 2026-12-15: Amended "Do `layOut` and the new-window check change too?". It said "Halving the target's weight leaves
  the free weight unchanged, so each half gets half the shown length. Already-pinned siblings stay pinned." That is
  false with a nonzero divider, since `insertingSibling` rescales with unclamped math. A same-axis split now uses the
  helper above.
- 2026-12-15 (autonomous): Coherence review routed four checks to M1: the overflowing column split, a group reopen,
  the zero move, and weights summing to 1. Added two accepted risks: a program's uneven weights shown clamped, and a
  close in an overflowing window.
- 2026-12-15: M1 renamed from "Reopen in a window that fits the tree" to cover the split, drag, and close checks. No
  queue row names it.
- 2026-12-15 (autonomous): Re-check found a close that collapses a split and merges it into its parent still moves
  panes in another split. The helper's decision now runs after normalization on every split whose children changed,
  from the lengths the operation means. M1 got the merge check and a check that exact-weight tests are recomputed, not
  loosened.
- 2026-12-15 (autonomous): The third proposal-loop pass found that a close can un-pin an ancestor split and move a pane
  there. The second pass had found the merge case. Both serve the length requirement that the divider-drag decision
  added, so the growth check stopped adding cases. The decision's claim that no untouched child moves was narrowed to
  the children of a changed split, and the ancestor case is written down as left. The question goes to the gate.
- 2026-12-15: Growth question: should the length rule also rewrite ancestor splits on a close? The user chose changed
  splits only. The ancestor case stays as recorded under the divider-drag decision.
- 2026-12-15: Review gate: kept all four decisions.
- 2026-12-15: ADR candidates: none. Each decision is local pane-tree layout policy and fails the Architecture test.
- 2026-12-15: Accepted.
- 2026-12-17: Scheduled as UTERM-077 M1 in queue.md.

## References

- `spec/bugs/20261205-reopen-refused-in-a-window-that-fits-the-pane.md`
- UTERM-013: Cmd-Shift-T reopen
