# A controller's commands have no bound across calls

**Status:** fixed 2026-12-05
**Estimate:** large, and already designed. UTERM-075 (accepted, scheduled as M1 and M2 in `spec/proposals/queue.md`)
covers this bug. It settles the direction, the four kinds, the sizes, and the refusal. The work adds a new wire failure
kind, a host gate in `WindowSet`, and changes across several proposals. Fixing it here would bypass that plan.
Traced in code, not seen on screen.

**Proposal:** [UTERM-075](../proposals/UTERM-075-bound-how-often-a-controller-takes-your-keyboard-or-screen.md).
UTERM-075 M1 and M2 built the budget: a host gate in `WindowSet`, four kinds, and the `rate-limited` refusal on every
wire. Every command that moves the keyboard, changes the selection, opens something, or asks passes the gate. Fixed
when M2 landed, which closes this file.

## Observed

ADR-14 P15 says "no program may hold any part of the user's screen, input, or attention without limit", and that a
standing grant is not a bound. Each controller command is bounded per call, in what it targets and how large it is.
Nothing bounds how often a controller repeats a call while its grant stands.

Browser input is the most direct case. Every `click`, `scroll`, `press-key`, and `type-text` call moves first
responder to the controller's tab, as the user's own input would. A script that loops one of them takes the keyboard
back from the user's pane in that window on every call, for the whole run. The other commands that claim the user's
attention, such as opening tabs and posting status lines, have the same gap. UTERM-047 gives status posts a per-source
budget, but not the rest.

## Cause

- Input targets only tabs the controller opened (`ownedTab` in `BrowserApplet+Remote.swift`).
- Authority is checked again at delivery, and the queue delivers a bounded number of commands per turn
  (`AppletKit/ControlDispatcher.swift:49-51`). That bounds a burst, not a standing loop.
- The pane's control badge offers Revoke (`PaneFrameView.swift`, `ControllersWindowController.swift`). That is a
  standing grant the user must end by hand.

## Fix

The user chose the first option on 2026-11-29. The options were:

- A per-grant budget on commands that move focus or claim attention, like UTERM-047's status budget, with a named
  refusal once it is spent.
- A rule that a controller's input never takes focus back from a pane the user focused after the controller's last
  call, until the user returns to the controller's tab.
  This weakens the program's action, which ADR-15, still proposed, rules out: "Once a program may act, its action is
  not weakened, delayed, or hidden." The budget above is a bound on authority, so it fits both ADRs.
- Accept the gap, and amend ADR-14 P15 to count the user's Revoke as the bound. Only the user decides that.

Found during UTERM-019 M6, whose input commands make the gap reachable by the keyboard.
