# Reopen Closed Pane is refused in a window that has room for the pane

**Status:** fixed 2026-12-20, by [UTERM-077](../proposals/UTERM-077-reopen-a-closed-pane-when-the-window-fits-it.md)
**Estimate:** small to medium; one non-trivial decision: keep the stored weights and accept the clamped layout, or rewrite every split's weights from the clamped frames (see "Sweep critique" and "Sweep triage 2026-12-10"). Triage judged the weights call trivial, and the 2026-12-07 sweep's critic disputed it. The 2026-12-10 sweep agrees with the critic. Needs design.
**Observed:** 2026-12-05, in `PlaceholderPaneReviewUITests`, while adding a reopen step to it

## Observed

A window holds three panes side by side and is exactly as wide as three minimum panes need. Close one pane, then
press Cmd-Shift-T. Nothing reopens. `MainWindowController.reopenClosed()` posts one message for a refused pane: it
"does not fit in the window. Make the window larger, then try again."

The window is as wide as it was when it held all three, so the pane fits. The reopen works when the three panes had
exactly equal weights, and fails when they did not.

## Cause

`PaneTree.insert(at:in:)` in `Packages/UnitermKit/Sources/PaneModel/PaneTree.swift` tries two sets of weights. The
first gives the reopened pane the weight it was closed with. The second gives it an equal share. In both, its siblings
keep their own proportions.

`fits` then lays the candidate out by weight alone, with no clamping. It refuses the candidate when any pane falls
more than 0.0001 points under the minimum. In a window with no spare width, every pane must get exactly its minimum,
so any uneven pair of siblings puts one of them under it.

The tree's own minimum size says the three panes fit. `insert` never tries the layout that proves it.

## Repro

A temporary test in `PaneModelTests` restored a row of three panes with a 200 point minimum and a 5 point divider. It
closed the middle pane and asked `canInsert` for its placement at 610 by 400.

| Weights | `canInsert` |
|---|---|
| 1/3, 1/3, 1/3 | true |
| 0.3333, 0.3333, 0.3334 | false |
| 0.4, 0.3, 0.3 | false |

Expected: true for all three, since three panes of 200 points and two dividers of 5 need 610.

The app's own commands make uneven weights. `PanePlacementTests` splits, closes, and reopens panes and ends with
0.46875, 0.25, and 0.28125. Whether a window resize rewrites weights was not checked, so the last row stands for any
uneven row, not for one traced gesture.

The UI test plants a layout with the middle row's weights and narrows the window to its minimum. Its reopen brought
nothing back there, and worked once the window was widened first. The test did not read the status bar's message, so
the match with the middle row is inferred.

## Fix

One design call: which weights the panes take when neither tried set fits and the tree's minimum does.

- Take the weights of the clamped layout, so each pane gets the width it would show at that window size. The uneven
  weights the siblings had are lost.
- Give every child of that split an equal share. This also loses the siblings' weights, and it moves dividers more
  than the first option does in a window that is wider than the minimum.
- Keep the refusal and reword the message, since the window does fit the pane. This leaves the reopen unavailable
  until the user widens the window.

## Workarounds

Widen the window, then reopen. `PlaceholderPaneReviewUITests` widens its window before its reopen step for this
reason. That resize can go once this is fixed.

## Triage notes

Triaged 2026-12-07 by code trace. `insert(at:in:)` in `PaneTree.swift` tries only the recorded weight and an equal share. Each candidate goes through `fits`, which lays out unclamped. The code has no third attempt. The earlier probe table still stands. No source file was changed and the probe was not rerun.

The weights call is trivial. Keeping the refusal breaks the contract that a window which fits the tree can reopen the pane. The equal share is not guaranteed to fit, since an unequal nested layout can still put a pane under its minimum. Only weights read from the clamped layout fit whenever `minimumSize` fits, and they keep every pane at the width it shows now. So the fix adds a third candidate after the two tried sets. It sets each affected split's weights from the clamped layout frames, then runs `fits` on it. The refusal stays only when the tree's own minimum does not fit.

Files the fix would touch: `Packages/UnitermKit/Sources/PaneModel/PaneTree.swift`, and the new test in `Packages/UnitermKit/Tests/PaneModelTests/PanePlacementTests.swift`. The doc comment on `insert(at:in:)` also changes.

Regression test: a row of three panes with a 200 point minimum and a 5 point divider, weights 0.4, 0.3, 0.3. Close the middle pane, then `insert` at 610 by 400. Assert it succeeds and every pane is 200 points wide. Add the 0.3333, 0.3333, 0.3334 row. It fails on the current code with `belowMinimumSize`.

## Sweep critique

A design critic checked the triage estimate on 2026-12-07 and disputed it.

- The third candidate in "Triage notes" rewrites only the split the pane goes into. `fits` checks every pane of the
  tree unclamped, so an uneven split elsewhere still fails. Example: a row `[A, B, column(C, D)]` with C/D at 0.6/0.4,
  shrunk to the minimum height. Close B and reopen it. D lays out at 80 points against a 100 point minimum.
- Weights read from the clamped frames fit only when every split is rewritten. That changes C/D to 0.5/0.5, so a later
  widening no longer restores the user's proportions. That is behavior beyond the bug.
- A second sound option was missing: accept the recorded-weight candidate when its `minimumSize` fits. The window
  shows the clamped layout anyway, and no weight is lost.
- The same unclamped `fits` refuses `layOut` with `noRoom` (`PaneTree.swift` near line 607), from `stageLayout` and
  `PaneAreaView`. The new-window check `paneAreaHoldsItsPanes` calls `tree.fits(in:)` too. Covering those means
  changing the shared `fits` or adding a shared helper. That makes the fix medium, still inside PaneModel.
- Changing `fits` to judge the clamped layout breaks `testAWeightThatDoesNotFitFallsBackToAnEqualShare` in
  `PanePlacementTests.swift`, which pins the equal-share fallback.
- A regression test at exactly 610 points cannot tell the candidates apart. A test above the minimum should pin the
  choice.

## Sweep triage 2026-12-10

Re-checked by code trace. No test was run and no source changed.

- Still a bug. `insert(at:in:)` in `PaneTree.swift` (line 325) tries the recorded weight, then an equal share. Each goes
  through the private `fits` (line 357), which lays out with `clamped: false`. It has no third attempt.
- `layOut` calls the same `fits` at line 607. It throws `noRoom` for the same reason. A fix limited to `insert` leaves
  that path refused.
- The critic's reasons hold. A third candidate that rewrites only the affected split can still fail on another uneven
  split. Rewriting every split changes the user's proportions beyond the bug.
- The critic's alternative needs `fits` to judge the clamped layout. That makes `testAWeightThatDoesNotFitFallsBackToAnEqualShare`
  fail, since a 0.05 weight would then be kept in a window where its minimum fits.
- So the choice is not trivial. The options differ in what the user sees: kept weights, every split rewritten, or
  an equal share. The first needs a change to the shared `fits` and to the test that pins the equal-share fallback.
- A regression test is possible. A package test in `PanePlacementTests.swift` can close the middle of a 0.4, 0.3, 0.3
  row and insert at 610 by 400. It fails today with `belowMinimumSize`.

## Triage 2026-12-10

Re-checked by code trace. `PaneTree.swift` has not changed since the bug was filed, and `insert(at:in:)` still has only the two weight sets. No test was run. The user chose to open a proposal. UTERM-077 carries the weights decision as an open question.
