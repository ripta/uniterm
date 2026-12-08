# A restored terminal or browser pane that a controller adopts gives it no tab to command

**Status:** open
**Estimate:** small to medium; one non-trivial design decision: which restored tabs a hand-over gives the controller.
**Observed:** 2026-12-06, traced in code while building the adopt call for restored groups

## Observed

A controller that adopts a restored group, by the adopt call or by the badge's Give Group, owns its panes and may place
them. It cannot command a tab of a restored terminal or browser member. A call that names such a tab fails as not found,
with the answer every place the caller may not reach gets.

A pane the controller opens itself does not have this. `openPane` and a layout call `adoptFirstTab` on the new pane, so
its first tab belongs to the controller's grant.

## Cause

`MainWindowController.tabScope(of:in:for:)` in `MainWindowController+Find.swift` scopes a terminal or browser tab to the
tabs the caller's grant owns, plus its own source tab. Both applets keep that in `tabOwners`. A restored pane has no
owner for any tab, since a grant is never saved. Neither the adopt call nor Give Group calls `adoptFirstTab` for the
members, so no tab of an adopted terminal or browser pane is in the controller's scope.

Panes whose applets are not tab-owning, such as the text viewer, are commanded through the group and are not affected.

## Fix

Decide which restored tabs a hand-over gives the controller, then give them to its grant when the group changes owner.
The options:

- Give the first tab of each adopted pane, as a new pane gets. This matches a pane the controller made. It misses a
  tab the earlier run opened after the first.
- Give every tab of each adopted member. This is the broadest, and hands over tabs the user may have opened by hand.
- Give none, and say so in the request's row and in Give Group's menu, so the user knows the controller can place the
  pane and cannot drive it.

Whichever is chosen applies to both the adopt call and Give Group, and the request's row names the tabs it gives.

## Workarounds

The controller can open a new tab in the adopted pane with `open-tab`, which it owns.

## Triage notes

Triaged by trace on 2026-12-07. The bug is real. It was not run in the app.

- `completeAdoption` and `adoptGroup` in `MainWindowController+Adoption.swift` and `MainWindowController+Layout.swift`
  call `paneArea.adopt`, enable the members, and refresh the marks. Neither calls `adoptFirstTab`.
- The only callers of `adoptFirstTab` are the three new-pane paths in `MainWindowController.swift`: open pane, claim
  only pane, and layout controls. All three build a pane the controller made.
- A restored applet starts with `tabOwners` empty in both `TerminalApplet` and `BrowserApplet`. For both,
  `tabScope(of:in:for:)` keeps only tabs where `tabOwner(of:) == finder.grant`. So an adopted pane yields an empty scope.

The fix is small. It adds a loop over the adopted members at the end of both paths, plus the row text. The decision is
not trivial, for these reasons.

- Each option grants a different reach. ADR-14 P3 lets the user widen a run's targets explicitly. P1 keeps what the user
  made out of reach unless handed over. A restored terminal tab can hold a live shell. A restored browser tab can hold a
  logged-in session. Giving every tab lets the controller read and drive all of them.
- First tab only is not neutral either. A restored pane's first tab is not marked as the one the earlier run opened.
- Give none is the only option that leaves today's behavior. It makes adoption place panes it cannot drive.
- Every option changes what the request's row and Give Group's menu must say, which is consent text the user reads.
- The options are not equal on correctness and robustness, but no option is clearly the complete one. "Every tab" and
  "none" trade usefulness against the user's data. The user decides that trade.

No other bug found.
