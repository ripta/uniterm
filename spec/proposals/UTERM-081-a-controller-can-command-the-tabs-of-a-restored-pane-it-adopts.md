# UTERM-081: A Controller Can Command the Tabs of a Restored Pane It Adopts

**Status:** draft
**Created:** 2026-12-11
**Updated:** 2026-12-15

## Dependencies

- UTERM-062, which hands a viewer's tabs to a controller that adopts the pane
- UTERM-054, which leaves a terminal or browser pane's existing tabs with no owner

## Impacts

None known.

## ADR Deviations

None.

## Summary

A controller that adopts a restored terminal or browser pane can command the tabs the user chose to give it. Today it can place the pane and cannot drive any tab in it.

## Motivation

A controller that adopts a restored group, by the adopt call or by the badge's Give Group, owns its panes and may place them. A call that names a tab of a restored terminal or browser member fails as not found.

`MainWindowController.tabScope(of:in:for:)` scopes a terminal or browser tab to the tabs the caller's grant owns, through `TabScoping`. A terminal adds the caller's own source tab. A browser does not. A restored applet starts with `tabOwners` empty in both `TerminalApplet` and `BrowserApplet`, since a grant is never saved. `completeAdoption` and `adoptGroup` call `handOverTabs(ofMembers:to:)`, which reaches only applets that conform to `ViewerTabOwning`. The text, image, data, and map viewers conform. `TerminalApplet` and `BrowserApplet` are `CallerOwning` and do not. A pane the controller opens itself does not have the gap, since `openPane` and a layout call `adoptFirstTab`.

UTERM-062 gives viewers "every tab the pane holds at that moment" on Give Group. It says UTERM-054 gives a terminal or browser pane's existing tabs to no one, and calls aligning the two a separate addition. This proposal is that addition.

`CallerOwning` clears every owner on any change of control. `TabOpening.swift` documents it and sets `ownersSurviveControlChange` to false. The clearing itself is in each applet's `controlDidChange`: `TerminalApplet` empties `tabOwners`, and `BrowserApplet` calls `releaseOwnedTabs()`. A hand-over to a terminal or browser has to survive the change of control that Enable causes, or happen after it.

### Facts checked on 2026-12-15

- `completeAdoption` runs, in order: `paneArea.adopt`, `restoredGroups.remove`, `handOverTabs`, then
  `enableRemoteControl` for each member that can take it, then `refreshControlMarks`. `enableRemoteControl` sets the
  control table, which bumps the generation, and then calls `controlDidChange`. So a hand-over to a terminal or browser
  at the current call site would be cleared right after it is made.
- `adoptionBlock` lets a request through only for members already remote-controlled, or with a saved remote-controlled
  intent. So a disconnected member is enabled right after the hand-over.
- `adoptGroup`, which Give Group uses, calls `adopt` and then `handOverTabs`, and enables nothing. A later Enable,
  Disconnect, or Revoke by the user changes control, and that clears the owners.
- A pane the controller opens itself sets control first, then calls `adoptFirstTab`. `adoptFirstTab` skips a terminal or
  browser pane unless the pane is controlled.
- No saved state marks which run opened a tab. A saved terminal tab holds its working directory, its start directory,
  and its scrollback. A saved browser tab holds its URL and title. A saved group holds a controller record for the
  whole group. A tab an earlier run opened cannot be told from one the user opened.
- The consent text names panes and never tabs. The request row says "Asks to adopt the restored group in window
  <window>." and "Allow gives it these panes and sets each one to the mode shown. It opens nothing and starts no
  program." It lists each pane as "<kind>: <title>. Becomes Remote-controlled". The badge's menu item is "Give Group to
  <name>".

A restored terminal tab can hold a live shell. A restored browser tab can hold a logged-in session. ADR-14 P1 keeps what the user made out of reach unless handed over. P3 lets the user widen a run's targets explicitly.

The workaround is `open-tab`, which the controller owns.

The bug is filed as `spec/bugs/20261206-adopted-restored-members-give-the-controller-no-tab.md`.

## Design Decisions (Settled)

None yet.

## Design Decisions (Open)

### Does adoption give a controller any restored terminal or browser tab?

Candidates, with "no change" first:

- Give none. Adoption places panes the controller cannot drive. The request's row and Give Group's menu say so, since both are consent text the user reads.
- Give some or all, under the next question.

### Which restored tabs does a hand-over give?

- The first tab of each adopted pane, as a pane the controller made gets. It misses a tab the earlier run opened after the first, and a restored pane's first tab is not marked as the one the earlier run opened.
- Every tab of each adopted member. This matches viewers. It hands over live shells and logged-in sessions the user may have opened by hand.
- The tabs the user picks in the request's row.

Whichever is chosen applies to the adopt call and to Give Group, and the row names the tabs it gives.

### How do the owners survive the change of control?

- Give the tabs after Enable's change of control, so the clearing never sees them.
- Make the clearing keep owners a hand-over made. This extends the owner-clearing rule UTERM-062 declined to extend to these two applets.

## Risks

- **A controller drives a tab the user did not mean to hand over** — likelihood: medium, impact: high. Mitigation: the request's row names the tabs it gives.

## Milestones

### M1: Settle the decisions, then hand over

**Status:** NOT STARTED

Milestones wait for the open questions above.

- A test in `AdoptGroupTests` fails today, since neither applet receives a hand-over.
- A controller that adopts a restored terminal or browser pane commands the tabs the decision names, and no others.

## Decision Log

- 2026-12-11: Drafted from the bug file after a triage run. The user chose to open a proposal.
- 2026-12-15 (discovery run): Facts checked against the code before design review, under "Facts checked on
  2026-12-15". Corrections of fact: Motivation said `tabScope` adds "plus its own source tab", which holds for a
  terminal only. It cited the clearing at "`TabOpening.swift` lines 71 to 81", which hold the doc comment; the clearing
  is in the two applets. No decision was made.

## References

- `spec/bugs/20261206-adopted-restored-members-give-the-controller-no-tab.md`
- UTERM-062, UTERM-054
- ADR-14: a controller controls what it opened
