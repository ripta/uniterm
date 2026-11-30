# UTERM-075: Bound How Often a Controller Takes Your Keyboard or Screen

**Status:** draft
**Created:** 2026-11-29
**Updated:** 2026-11-29

## Dependencies

- [UTERM-019](UTERM-019-browser-automation.md): the browser input, open, and select commands this budget counts
- [UTERM-047](UTERM-047-rate-limit-status-per-source.md): the status budget the limit notice spends, and the
  turn-bucket pattern this budget follows

## Impacts

- [UTERM-019](UTERM-019-browser-automation.md): "ADR Deviations". Its ADR-14 P15 entry is removed once this proposal
  is built.
- [UTERM-062](UTERM-062-viewer-tabs.md): a viewer command that selects a tab or takes the keyboard joins a budget kind
  here.
- [UTERM-018](UTERM-018-open-in-nearest-capable-pane.md): a program's open into the nearest pane counts against the
  kind for opening panes and tabs.

## ADR Deviations

None. This proposal closes UTERM-019's ADR-14 P15 deviation.

## Summary

Each program that controls uniterm gets a budget for the commands that take the user's keyboard or change what is in
front of the user. A command past its budget is refused at once, and nothing runs. The budget refills over time, so a
program may act in a burst, then at a slower pace. Each kind of command has its own budget. The user sees one status
line when a program reaches its limit.

The budget bounds only the user's screen, input, and attention, which is ADR-14 P15's stated goal. It does not bound a
program's use of CPU, memory, network, or disk.

## Motivation

ADR-14 P15 says: "Every power and effect a program can use carries a bound on its targets, on how long or how often it
acts, or on how much of the user's attention it claims. One-use consent is one such bound. A standing grant is not. No
program may hold any part of the user's screen, input, or attention without limit, whether or not it holds a grant."

Several controller commands move the user's keyboard focus or change what the user sees, and nothing bounds how often
a program repeats them:

- The browser's `click`, `scroll`, `press-key`, and `type-text` make the tab's web view the window's first responder
  when it is not already (`BrowserApplet+Input.swift:182-190`). The first responder is window-wide, so each call takes
  the keyboard from whichever pane the user is typing in.
- The browser's `open` selects the new tab and puts the keyboard in its address field every time
  (`BrowserApplet.swift:702-708`).
- The browser's `select` takes the keyboard when the tab has never loaded, even when the pane did not have focus
  (`BrowserApplet.swift:776`).
- A program's terminal `open-tab` selects the new tab and takes the keyboard (`TerminalApplet.swift:648-658`).
- A program's `open-pane` focuses the new pane (`MainWindowController.swift:917`). A layout focuses its last new pane.
  A form focuses the Questions pane it opens in.

The bounds that exist count how many things a program holds at once: 16 browser tabs per grant, one open form per
requester, a capped dispatch queue. The dispatcher delivers a bounded number of commands per main-thread turn, which
bounds a burst but not a standing loop. A script that loops `click` takes the keyboard back on every call, for as long
as its grant stands. The user's only recourse is to find the program and revoke it.

UTERM-019 records this as a deviation from ADR-14 P15, and
[20261129-controller-commands-have-no-bound-across-calls](../bugs/20261129-controller-commands-have-no-bound-across-calls.md)
lays out the options.

## Design Decisions (Settled)

### A per-grant budget bounds how often a program acts

Decision: a program's commands that take the keyboard or change what is in front of the user spend a budget kept for
its grant. A command past the budget is refused.

Rationale: the user chose this on 2026-11-29, over a rule that a program's input never takes focus back from a pane
the user focused, and over amending ADR-14 P15 to count the user's Revoke as the bound. The focus rule would weaken a
permitted action, which ADR-15 rules out: "Once a program may act, its action is not weakened, delayed, or hidden." A
budget is a bound on authority, so it fits both ADR-14 and ADR-15.

**Decided by:** user, 2026-11-29

### The budget covers the user's screen, input, and attention, and no resource

Decision: the budget counts only commands that take the user's keyboard or change what is in front of the user. It
sets no limit on a program's use of CPU, memory, network, or disk. A command that acts only inside the program's own
tab or pane and moves neither the keyboard nor the selection is not counted. Examples are navigating its own tab,
sending content into its own pane, reading a result, capture, PDF output, find, and cookies.

A limit on resource use is out of scope. A separate proposal can add one if the user decides uniterm should bound it.

Rationale: ADR-14 P15 states its goal as the user's screen, input, and attention. It accepts a bound on targets as a
bound, so a command confined to tabs the program opened, which moves nothing of the user's, already meets P15.
Counting those commands would slow high-volume work, such as reading a 16 MiB result in 48 KiB chunks or loading many
pages in a program's own tab, and would protect nothing P15 names.

**Decided by:** user, 2026-11-29

### Each budget refills over time

Decision: a budget allows a burst, then refills at a steady pace, as UTERM-047's status budget does. A program that
waits gets its budget back. A long-running controller keeps working at the refill pace.

Rationale: the user chose this on 2026-11-29, over a fixed count per run, which would stop a long-running controller
for the rest of its run.

**Decided by:** user, 2026-11-29

### One budget per kind of command

Decision: each kind of command has its own budget. Spending one kind never refuses another.

Rationale: the user chose this on 2026-11-29, over one shared budget. A program that types a lot does not lose its
budget for opening a tab. ADR-14 P8 keeps powers separate, and one shared count would let the use of one refuse another.

**Decided by:** user, 2026-11-29

### One status line when a program reaches its limit

Decision: the first refusal in a stretch posts one status line that names the program and the kind it ran out of. The
program also gets the refusal. A stretch ends when the kind's budget is whole again.

Rationale: the user chose this on 2026-11-29, over showing nothing. Without the line, the user cannot tell why a
program stalled.

**Decided by:** user, 2026-11-29

### A refusal is immediate, and nothing runs

Decision: the budget is checked before the command has any effect. A refused command answers at once with a named
refusal, and nothing it would have done happens. A command is never held until its budget refills, and never runs in
part.

Rationale: ADR-11 says a failure means nothing ran. ADR-15 rules out delaying a permitted action, and ADR-08 rules out
waiting on the main thread. A refusal decides whether the program may act. An allowed command behaves exactly as the
user's own action would, focus move included.

**Decided by:** new-proposal (autonomous), 2026-11-29

### Budgets live only as long as the grant

Decision: a budget belongs to the live grant. Revocation, run end, and a closed connection free it. A budget is never
saved, and it never reaches the trust store or the layout.

Rationale: ADR-14 P11 and P12 tie authority to the live binding. ADR-18 keeps stored data an older build cannot read
from being acted on, and nothing stored avoids the question.

**Decided by:** new-proposal (autonomous), 2026-11-29

## Design Decisions (Open)

### Which kinds, and each kind's size and refill

Candidates for the kinds:

- Input: `click`, `scroll`, `press-key`, `type-text`
- Opening a tab: the browser's `open`, `open-tab`
- Selecting a tab: the browser's `select`, and a viewer's once UTERM-062 gives viewers tabs
- Opening a pane: `open-pane`, `request-layout`, an exec driver's layout
- Forms: `open-form` and the `ask-*` helpers

Open sub-questions:

- Whether a scroll that never moves the keyboard, because the tab already holds it, counts.
- Whether `select` counts only when it takes the keyboard, or every time it changes the selection.
- The burst and refill for each kind. UTERM-047's status budget is 6 turns refilled one per 10 seconds. Input likely
  needs a larger burst, since typing a short word is several calls.

### How the refusal reads on each wire

Candidates:

- ScriptWire's existing `busy` kind, whose text already says nothing ran and the call may be sent again later, with a
  reason prefix in the message, as capture's reasons are carried.
- A new failure kind, such as `limited`, which lands in place while ScriptWire is at version 0, under ADR-13 C1. An
  older program reads an unknown kind as a failure, never as success.

The exec wire carries the applet error code as a string, so the same choice applies there.

The Janet module raises a structured failure a script can match only for some calls. `open-pane` and `open-tab` raise
plain text today (`uniterm_janet.c:1078, 1091` through `invoke`), so a script cannot tell a refusal apart from other
failures on them. Whether this proposal moves those calls to structured failures is open.

### Where the check lives

No single point sees every caller kind today:

- `ControlDispatcher` sees applet commands from scripts and drivers, but is one per window and does not see
  `open-pane`, `open-tab`, layouts, or forms.
- `ScriptHost` sees every ScriptWire call, but nothing from exec drivers.
- A driver's host requests reach its window's `driverAsked`.

Candidates: one budget store owned by `WindowSet`, keyed by grant and checked at each effect site; or two checks, in
`ScriptHost` and in the driver path, sharing one store. A grant can act in several windows, so a per-window store would
give it a budget in each.

### Whether a restarted run starts full

A program that is refused can end its run and start again. A new run is a new grant, so its budgets start full. Whether
that is acceptable, or whether a budget should follow the program across runs within a short window, is open. Following
across runs needs an identity for "the same program" that outlives a connection.

### How effects that need no grant are keyed

ADR-14 C1 lets a form or a program's own new pane open with no grant, and says P15 bounds it. Such an effect has an
authenticated requester but no grant. Candidates: key its budget by the requester's transport identity, as UTERM-047
keys status sources; or by connection.

## Risks

- **Sizes that refuse ordinary work** — likelihood: medium, impact: medium. A budget set too small refuses a
  legitimate script, such as one that types a form's fields. Mitigation: sizes are measured against the bundled example
  controllers and the UI tests that drive programs before the proposal is accepted. Each kind's size is one constant
  with a test.
- **A program that restarts to refill** — likelihood: low, impact: low. A program can end and restart its run to get a
  full budget. Accepted for now: each run is still bounded, a restart is visible to the user as a new run, and the
  open question above decides whether to close it.
- **A refusal an older program misreads** — likelihood: low, impact: medium. A program written before this lands sees
  a new refusal on a call that used to succeed. Mitigation: the refusal uses a kind an older program reads as a failure,
  per ADR-13 C1 at version 0.

## Milestones

### M1: The budget, with input

**Status:** NOT STARTED

- A budget store keyed by grant is freed on revocation, run end, and connection close, and is never saved
- `click`, `scroll`, `press-key`, and `type-text` past the input budget are refused at once with the named refusal, and
  the tab's page sees no event and the keyboard does not move
- A command within budget behaves exactly as before, focus move included
- The budget refills at its rate, tested with an injected clock and no real timer
- The first refusal in a stretch posts one status line naming the program and the kind, and spends the program's
  status budget
- Script and exec driver callers are both counted
- The refusal reads the same in the Janet result, the exec wire reply, the status line, and `docs/scripting.md`

### M2: Opening, selecting, and forms

**Status:** NOT STARTED

- Opening a tab, selecting a tab, opening a pane or layout, and opening a form each spend their own kind's budget
- Spending one kind never refuses another
- A grant acting in two windows spends one budget for each kind
- An effect that needs no grant is bounded by the key the open question settles
- UTERM-019's ADR-14 P15 deviation entry is removed, and the bug file is closed

## Decision Log

- 2026-11-29: Drafted from the bug "A controller's commands have no bound across calls". The user chose a per-grant
  budget over a no-refocus rule and over amending ADR-14 P15. The user scoped it to ADR-14 P15's stated goal, the
  user's screen, input, and attention, and ruled out a resource limit for now. A separate proposal can add one. The
  user chose a refill over time, one budget per kind, and one status line at the limit.
- 2026-11-29 (autonomous): Two decisions follow from the ADRs, not from a choice between designs. A refusal is
  immediate and means nothing ran, per ADR-11, ADR-15, and ADR-08. A budget lives with the live grant and is never
  saved, per ADR-14 P11 and P12 and ADR-18.

## References

- [ADR-14](../adr/ADR-14-a-controller-controls-what-it-opened.md): P8, separate powers; P11 and P12, authority tied to
  the live binding; P15, a program's reach is always bounded; C1, show and ask effects need no grant
- [ADR-15](../adr/ADR-15-a-programs-operation-is-the-users.md) (proposed): a permitted action is not weakened,
  delayed, or hidden
- [ADR-11](../adr/ADR-11-deferred-applet-replies-never-hide-effects.md): a failure means nothing ran
- [ADR-13](../adr/ADR-13-outside-wires-stay-compatible-across-versions.md): C1, a change at version 0 lands in place
- [ADR-08](../adr/ADR-08-ui-responsiveness.md): the main thread never waits
- [ADR-18](../adr/ADR-18-unreadable-stored-data-is-kept-and-never-acted-on.md): stored data an older build cannot read
