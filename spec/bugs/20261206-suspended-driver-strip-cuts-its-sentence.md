# A suspended driver's strip cuts the sentence about page code in a narrow pane

**Status:** fixed 2026-12-06
**Fixed:** 2026-12-06, by "Wrap a pane's banner and exec strip instead of cutting their text". The strip wraps and
grows as the REPL's does, and `PaneStripWrapTests` failed on the unfixed code.
**Estimate:** small; no decision if the strip may grow to two lines as the REPL's does.
**Observed:** 2026-12-06, traced in code while writing a screenshot review
**Validation:** confirmed on screen on 2026-12-06. The narrow screenshots of the review
`uterm-043-m1-suspended-driver-look` show the strip reading `Driver perl is susp…`.

## Observed

A suspended driver's pane shows `Driver <program> is suspended. Page code it loaded keeps running. Closing the tab
stops it.` in the strip at the pane's bottom. The label is one line, 16 points high, and truncates at its tail:
`execLabel.lineBreakMode = .byTruncatingTail` in `PaneFrameView.swift` near line 546, with its frame set near line
800. In a narrow pane the sentence about page code is cut, and only the tooltip holds it.

The proposal for suspending controllers says every place a suspension shows says page code keeps running, and that
closing the tab stops it. The suspended REPL's strip wraps for that reason.

## Fix

Let the driver's strip wrap as the REPL's does, or shorten what it says so the whole of it fits the narrowest pane.

## Repro

Run `ExecPaneUITests/testASuspendedDriversStripForReview`. Its `light-narrow` capture shows the cut strip.
