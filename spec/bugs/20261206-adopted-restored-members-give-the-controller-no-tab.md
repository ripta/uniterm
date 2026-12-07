# A restored terminal or browser pane that a controller adopts gives it no tab to command

**Status:** open
**Estimate:** small to medium; one design call on which tabs a hand-over gives the controller.
**Observed:** 2026-12-06, traced in code while building the adopt call for restored groups
**Validation:** traced in code. Not run in the app, since the adopt call is new and Give Group has no test that
commands a restored terminal or browser tab afterward.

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
