# UTERM-075: Bound How Often a Controller Takes Your Keyboard or Screen

**Status:** draft
**Created:** 2026-11-29
**Updated:** 2026-11-29

## Dependencies

- [UTERM-019](UTERM-019-browser-automation.md): the browser input, open, and select commands this budget counts
- [UTERM-047](UTERM-047-rate-limit-status-per-source.md): the turn-bucket pattern this budget follows, and its rule
  that uniterm's own limit notice comes from the `uniterm` source and is never budgeted

## Impacts

- [UTERM-019](UTERM-019-browser-automation.md): "ADR Deviations". UTERM-019 is implemented, so its ADR-14 P15 entry
  gets a "Superseded in part by UTERM-075; see Decision Log" marker once this proposal is built.
- [UTERM-062](UTERM-062-viewer-tabs.md): a viewer command that selects a tab or takes the keyboard joins a budget kind
  here. UTERM-062 already settles "a rate bound on a run's tab opens", keyed on the run's grant and refused as busy
  (UTERM-062 M1). See the open question "UTERM-062's rate bound on tab opens".
- [UTERM-018](UTERM-018-open-in-nearest-capable-pane.md): a program's open into the nearest pane counts against the
  kind for opening panes and tabs. Its routed opens that add a tab already follow UTERM-062's rate bound, keyed on the
  source pane for `uniterm open` and on the sending app for a Launch Services sender.
- [UTERM-039](UTERM-039-controller-browser-tabs-are-not-capped.md): "ADR Deviations" and "Defer a rate bound
  on a controller's opens". The kind for opening a tab is the per-controller rate that decision's revisit hook asks
  for, so its ADR-14 P15 deviation closes here too.
- [UTERM-049](UTERM-049-save-and-open-browser-tab-sets.md) M3, and UTERM-018 M3 to M5: each adds a path where a
  program opens or focuses something, which joins a kind here.

## ADR Deviations

None. This proposal closes the ADR-14 P15 deviations that UTERM-019 and UTERM-039 record.

## Summary

Each source of program commands, such as one terminal session, gets a budget for the commands that take the user's
keyboard or change what is in front of the user. Every program run from that session shares it. A command past its budget is refused at once, and nothing runs. The budget refills over time, so a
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
- The browser's `navigate` makes the page the first responder whenever it targets the selected tab
  (`BrowserApplet.swift:538`), whether or not the pane held the keyboard.
- `uniterm open`, once the user allows opens for a terminal session, opens with no question
  (`ScriptOpen.swift:125`), brings the window forward, and activates the app (`WindowSet.swift:274-279`), which takes
  the keyboard from whatever app the user is in.
- The browser's `select` takes the keyboard when the tab has never loaded, even when the pane did not have focus
  (`BrowserApplet.swift:776`).
- A program's terminal `open-tab` selects the new tab and takes the keyboard (`TerminalApplet.swift:648-658`).
- A program's `open-pane` focuses the new pane (`MainWindowController.swift:917`). A layout focuses its last new pane.
  A form focuses the Questions pane it opens in.

The bounds that exist count how many things a program holds at once: 16 browser tabs per grant, which UTERM-039 drops,
one open form per requester, a capped dispatch queue. The dispatcher delivers a bounded number of commands per main-thread turn, which
bounds a burst but not a standing loop. A script that loops `click` takes the keyboard back on every call, for as long
as its grant stands. The user's only recourse is to find the program and revoke it.

UTERM-019 records this as a deviation from ADR-14 P15, and
[20261129-controller-commands-have-no-bound-across-calls](../bugs/20261129-controller-commands-have-no-bound-across-calls.md)
lays out the options.

## Design Decisions (Settled)

### A budget per source bounds how often a program acts

Decision: a program's commands that take the keyboard or change what is in front of the user spend a budget kept for
its source. A command past the budget is refused. The source is the one UTERM-047 keys status posts by: the terminal
session a run is bound to, its root and generation, and the requester otherwise. A loop of runs in one terminal
session spends one budget, so restarting a program never refills it.

Rationale: the user chose this on 2026-11-29, over a rule that a program's input never takes focus back from a pane
the user focused, and over amending ADR-14 P15 to count the user's Revoke as the bound. The focus rule would weaken a
permitted action, which ADR-15 rules out: "Once a program may act, its action is not weakened, delayed, or hidden." A
budget is a bound on authority, so it fits both ADR-14 and ADR-15. Keyed by grant, a loop of runs would get a full
budget each run, and a run the user trusted before is admitted with no question (`ScriptControllers.swift:348`).
UTERM-047 keyed status posts by terminal session for the same reason. Amended 2026-11-29; see Decision Log.

**Decided by:** user, 2026-11-29
**Pending override:** key a controller run with no terminal session by its controller, not by its requester. The
requester of such a run is its connection, `run:<connection id>` (`ScriptQuestions.swift:542`), and a run covered by a
remembered policy is admitted with no review (`ScriptControllers.swift:338-347`). So a launchd job or another app that
loops `uniterm run` on a trusted controller outside any terminal gets a full budget on every run, with no pending
request shown. Keying by the controller closes that refill the same way terminal-session keying closes it inside a
terminal. Recommended by new-proposal's critique (autonomous).

### The budget covers the user's screen, input, and attention, and no resource

Decision: the budget counts only commands that take the user's keyboard or change what is in front of the user. It
sets no limit on a program's use of CPU, memory, network, or disk. A command that acts only inside the program's own
tab or pane and moves neither the keyboard nor the selection is not counted. Examples are sending content into its own
pane, reading a result, capture, PDF output, find, and cookies. Amended 2026-11-29; see Decision Log.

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
budget for opening a tab. Amended 2026-11-29; see Decision Log.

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

Rationale: ADR-11 says a failure means nothing ran. ADR-15 rules out delaying a permitted action. A refusal decides
whether the program may act. An allowed command behaves exactly as the
user's own action would, focus move included.

**Decided by:** new-proposal (autonomous), 2026-11-29

### Budgets live in memory with their source

Decision: a budget lives as long as its source, the way UTERM-047's status sources do. For a run bound to a terminal
session it outlives the runs and connections that spend it. A run with no session is keyed by its requester, which is
its connection, so its budget ends with the connection. See the Pending override on "A budget per source bounds how
often a program acts". Its state is bounded in memory, and only a full budget may be forgotten to keep that bound,
since forgetting one that is not full would refill it. A budget is never saved, and it never reaches the trust store or the layout. A
relaunch starts every budget full. Amended 2026-11-29; see Decision Log.

Rationale: a budget that ended with each run would let a loop of runs refill it. ADR-18 keeps stored data an older
build cannot read from being acted on, and nothing stored avoids the question. A relaunch is the user's own act.

**Decided by:** new-proposal (autonomous), 2026-11-29

## Design Decisions (Open)

### Which kinds, and each kind's size and refill

Candidates for the kinds:

- Input: `click`, `scroll`, `press-key`, `type-text`
- Navigating: the browser's `navigate`, when it moves the keyboard to the page
- Opening a tab: the browser's `open`, `open-tab`
- Selecting a tab: the browser's `select`, and a viewer's once UTERM-062 gives viewers tabs
- Opening a pane: `open-pane`, `request-layout`, an exec driver's layout, and `uniterm open` under a session's open
  allowance
- Forms: `open-form` and the `ask-*` helpers

Open sub-questions:

- Whether a command counts only when it moves the keyboard or the selection, or every time. Input and `navigate` move
  the keyboard only when the tab does not hold it already.
- How `uniterm open` is keyed. Its authority is a session's open allowance, its terminal session's root and
  generation (`ScriptOpen.swift:25-28`), not a controller grant. Once UTERM-018 M3 lands, an open that adds a tab
  follows UTERM-062's rate bound, keyed on the source pane. An open that makes a new pane has no bound today. An open
  the user allowed from another app through Launch Services takes the same path, and no script host sees it. Bounding
  its new-pane opens is an addition, since that sender is not a controller. Leaves undone without it: ADR-14 P15 stays
  unmet for its new-pane opens.
- Whether a program's new window counts once, under the kind that made it. `open-pane` with its own window and a form
  with no room each open a window that takes the keyboard while the app is active (`WindowScripting.swift:144, 503`).
- Whether UTERM-049 M3's save-tabs panel, which takes the keyboard, spends a kind, or is left out and why.
- Whether a command on a pane the user granted the program, not one it opened, counts. `send` there replaces the
  pane's content. The plain behavior: it is bounded by its target, the user's explicit grant, and is not counted.
- The burst and refill for each kind. UTERM-047's status budget is 6 turns refilled one per 10 seconds. Input likely
  needs a larger burst, since typing a short word is several calls. With about six kinds, a program that rotates kinds
  takes the keyboard about six times as often as one kind allows, so each size is set with the sum in mind.

### UTERM-062's rate bound on tab opens

UTERM-062 settles a rate bound on a run's tab opens, which the user kept on 2026-11-26. It is keyed on the run's grant,
and an open past it is refused as busy (UTERM-062 M1). UTERM-018's routed opens follow it, keyed on the source pane for
`uniterm open` and on the sending app for a Launch Services sender. This proposal's opening kind bounds the same
effect, keyed by source and refused as this proposal's refusal settles. Left alone, one open would meet two bounds with
different keys, and possibly two refusal shapes.

Candidates:

- Both bounds apply, the plain behavior. A viewer tab open spends UTERM-062's bound and this proposal's opening kind,
  and whichever runs out first refuses it. Leaves undone: two keys and possibly two refusal shapes for one effect.
- This proposal's opening kind replaces UTERM-062's rate bound. UTERM-062 and UTERM-018 are accepted, so their
  decision and checks are amended in place. Changing UTERM-062's decision needs the user's answer, since the user kept
  it. UTERM-062's new viewer `open` command joins the opening kind. Leaves undone: UTERM-018 M3 keys a Launch Services
  sender's tab opens on the sending app, and this proposal's source has no key for a sending app, so those opens lose
  their bound unless this proposal bounds that sender, which is an addition.
- UTERM-062's rate bound stays for viewer tab opens, and this proposal's opening kind covers the rest: the terminal's
  `open-tab`, the browser's `open`, and opens that make a new pane or window. Leaves undone: UTERM-062's bound is keyed
  on the run's grant, so a loop of trusted runs refills it, which the source decision ruled out for this proposal's
  budgets.

### How the refusal reads on each wire

Candidates:

- ScriptWire's existing `busy` kind, with a reason prefix in the message, as capture's reasons are carried. `busy`
  says "another call of the same kind from this caller" is in flight, and the call "may be sent again once the other one
  is answered" (`ScriptProtocol.swift:738-740`). A budget refusal is retried after time passes, so reusing `busy`
  changes what it tells a program.
- A new failure kind, such as `limited`, which lands in place while ScriptWire is at version 0, under ADR-13 C1.

The exec wire carries the applet error code as a string, so the same choice applies there.

Either way, the skew analysis is a constraint on the answer. An older program or driver against a new app sees a new
failure on a call that used to succeed, and must read an unknown kind or code as a failure, never as success, per
ADR-13. A new program against an older app never sees the refusal, which is harmless. The two candidates differ here.
An older program reads `busy` as a failure it can catch. It cannot decode an unknown kind such as `limited`:
`ScriptFailureKind(rawValue:)` throws `notRecognized` (`ScriptProtocol.swift:1413`). In ScriptWire's own client, that
decode error ends the whole run with "the connection to uniterm failed" (`ScriptRuntime/ScriptWatchdog.swift:100`),
not just the one call. That is still never success, but an older script loses its run to a single refusal.

The Janet module raises a structured failure a script can match only for some calls. `open-pane` and `open-tab` raise
plain text today (`uniterm_janet.c:1078, 1091` through `invoke`), so a script cannot tell a refusal apart from other
failures on them. Candidates: no addition, so a script reads the refusal from the text on those two calls; or move
them to structured failures, which is an addition, since it changes their failure contract beyond the budget.

### Where the check lives

No single point sees every caller kind today:

- `ControlDispatcher` sees applet commands from scripts and drivers, but is one per window and does not see
  `open-pane`, `open-tab`, layouts, or forms.
- `ScriptHost` sees every ScriptWire call, but nothing from exec drivers.
- A driver's host requests reach its window's `driverAsked`.

Candidates: one budget store owned by `WindowSet`, keyed by source and checked at each effect site; or two checks, in
`ScriptHost` and in the driver path, sharing one store. A source can act in several windows, so a per-window store
would give it a budget in each.

An exec driver has no ScriptHost connection or requester (`MainWindowController+Exec.swift:304-341`), so its source
needs a key. UTERM-062 keys a driver's rate bound on the driver's run, and only the user's Run or Restart starts one.

## Risks

- **Sizes that refuse ordinary work** — likelihood: medium, impact: medium. A budget set too small refuses a
  legitimate script, such as one that types a form's fields. Mitigation: sizes are measured against the bundled example
  controllers and the UI tests that drive programs before the proposal is accepted. Each kind's size is one constant
  with a test.
- **A program that restarts outside a terminal session** — likelihood: medium, impact: medium. A run with no terminal
  session is keyed by its connection, so a loop that reconnects gets a fresh budget each time. A run the user trusted
  before is admitted with no review, so no pending request shows. Mitigation: the Pending override on "A budget per
  source bounds how often a program acts" keys such runs by their controller. Until the user answers, this stays open.
- **New focus paths that join no kind** — likelihood: medium, impact: medium. UTERM-062, UTERM-018 M3 to M5, and
  UTERM-049 M3 each add a path where a program opens or focuses something. Mitigation: each is named under Impacts.
  M2 adds a check to each of those proposals, by amendment, that its new path spends a kind here, or counts it here if
  that path has already landed. Editing those proposals is an addition.
- **A refusal an older program misreads** — likelihood: low, impact: medium. A program written before this lands sees
  a new refusal on a call that used to succeed. Under a new failure kind, an older ScriptWire client ends its whole run.
  Mitigation: the refusal uses a kind an older program reads as a failure, per ADR-13 C1 at version 0, and the
  question "How the refusal reads on each wire" weighs the cost of a new kind.

## Milestones

### M1: The budget, with input

**Status:** NOT STARTED

- A budget store keyed by source is bounded in memory and never saved
- A loop of runs in one terminal session spends one budget, and a restarted run does not refill it
- The store stays within its memory bound without forgetting a budget that is not full. UTERM-047's status store
  forgets its least recently used source whether or not it is full (`StatusCenter.swift:205-213`), so that eviction
  is not reused
- If runs outside a terminal are keyed by their controller, the key is the identity a trust selector pins. An unsigned
  file has no controller ID (`ControllerPolicy.swift:22-23`), so its key is its file hash
- `click`, `scroll`, `press-key`, and `type-text` past the input budget are refused at once with the named refusal, and
  the tab's page sees no event and the keyboard does not move
- A command within budget behaves exactly as before, focus move included
- A command refused before any effect spends nothing: a bad argument, a tab the program does not own, a tab that is not
  selected, and a focus move AppKit refuses. The budget is checked first, then the focus moves, and the budget is spent
  only once the move succeeds
- The budget refills at its rate, tested with an injected clock and no real timer
- The first refusal in a stretch posts one status line from the `uniterm` source, naming the program and the kind. A
  second refusal in the same stretch posts nothing. A refusal after the budget is whole again posts a new line
- The refusal reads the same in the Janet result, the status line, and `docs/scripting.md`

### M2: Opening, selecting, and forms

**Status:** NOT STARTED

- Navigating, opening a tab, selecting a tab, opening a pane or layout, and opening a form each spend their own kind's
  budget, by the rule the open question settles
- A browser `open` with an address spends the opening kind once, not also the navigating kind
- A program's new window spends its pane or form kind exactly once
- `uniterm open` under a session's open allowance spends the pane kind, if the kinds question includes it, keyed as
  the open question settles
- An open that UTERM-062's rate bound also covers follows what the open question "UTERM-062's rate bound on tab
  opens" settles
- Spending one kind never refuses another
- A source acting in two windows spends one budget for each kind
- An exec driver's layout and `open-tab` are counted, as a script's are, under the driver's key that "Where the check
  lives" settles
- An effect that needs no grant, such as a form or a program's own new pane, is bounded by its source, keyed as UTERM-047
  keys it: the terminal session, a REPL's own key, or the requester otherwise
- The refusal reads the same in the exec wire reply as in the Janet result
- `docs/scripting.md` names each kind and its refusal
- UTERM-019, which is implemented and frozen, gets a "Superseded in part by UTERM-075; see Decision Log" marker on its
  ADR-14 P15 deviation and a Decision Log entry that records it. `proposals.py freeze` accepts the marker there
- UTERM-039's ADR-14 P15 deviation, its "Defer a rate bound on a controller's opens" decision text, and its revisit
  hook are closed with a Decision Log entry. While UTERM-039 is accepted, the deviation is amended in place. If it is implemented first, it
  gets a "Superseded in part" marker instead
- UTERM-062, UTERM-018, and UTERM-049 each carry a check that their new open or focus paths spend a kind here, or a
  kind here counts the path that has landed. Accepted proposals are amended in place, with an "Amended" marker
- If this proposal's opening kind replaces UTERM-062's rate bound, UTERM-062's accepted risk "Program-opened text and
  map tabs have no memory bound" still rests on a bound that covers the viewer `open`
- The bug file is closed

## Decision Log

- 2026-11-29: Drafted from the bug "A controller's commands have no bound across calls". The user chose a per-grant
  budget over a no-refocus rule and over amending ADR-14 P15. The user scoped it to ADR-14 P15's stated goal, the
  user's screen, input, and attention, and ruled out a resource limit for now. A separate proposal can add one. The
  user chose a refill over time, one budget per kind, and one status line at the limit.
- 2026-11-29 (autonomous): Two decisions follow from the ADRs, not from a choice between designs. A refusal is
  immediate and means nothing ran, per ADR-11, ADR-15, and ADR-08. A budget lives with the live grant and is never
  saved, per ADR-14 P11 and P12 and ADR-18.
- 2026-11-29 (autonomous, override pending): The draft's critique traced the code, and each finding below was checked
  against it before it was kept.
  - Three Pending override lines record recommendations against the user's decisions. Budgets would be keyed by
    terminal session, so a loop of trusted runs cannot refill them. "Navigating its own tab" would be dropped from the
    examples of commands that are not counted, since `navigate` takes the keyboard. The ADR-14 P8 clause would be
    dropped from the rationale for one budget per kind. The decisions' text stands until the user answers.
  - Added to the open questions: `navigate`, `uniterm open` under a session's open allowance, a program's new window,
    commands on a pane the user granted, the sum across kinds, the meaning `busy` already carries, the skew analysis,
    and "no addition" for the Janet failure shape.
  - UTERM-039 joins Impacts. Its deferred rate bound on a controller's opens is the opening kind here.
  - The limit line now comes from the `uniterm` source, as UTERM-047's own notice does. Posted from the program's
    status budget, a program's next status post could replace it before the user saw it.
  - The restart risk is rated medium, since a trusted run starts with no question. A risk is added for later focus
    paths that join no kind. The ADR-08 clause is dropped from "A refusal is immediate", which ADR-15 alone carries.
- 2026-11-29: The user accepted all three Pending overrides, and their lines are removed.
  - "A per-grant budget bounds how often a program acts" becomes "A budget per source bounds how often a program
    acts". It said a command spends "a budget kept for its grant". It now spends one kept for its source, the terminal
    session for a bound run and the requester otherwise, as UTERM-047 keys status posts. The open question "Whether a
    restarted run starts full" is answered by it and removed.
  - "The budget covers the user's screen, input, and attention, and no resource" listed "navigating its own tab" among
    the commands not counted. That example is dropped, since `navigate` takes the keyboard.
  - "One budget per kind of command" said in its rationale: "ADR-14 P8 keeps powers separate, and one shared count
    would let the use of one refuse another." That sentence is dropped. P8 says one granted power never grants another.
  - "Budgets live only as long as the grant" follows from the first answer and becomes "Budgets live in memory with
    their source". A budget now outlives its runs and ends with its source. It is still never saved. (autonomous)
  - The restart risk is replaced by a narrower one, for a program with no terminal session. (autonomous)
- 2026-11-29 (autonomous): The draft's second critique, checked against UTERM-062 and UTERM-018 before it was kept.
  - UTERM-062 already settles a rate bound on a run's tab opens, which the user kept, and UTERM-018's routed opens
    follow it. A new open question asks whether this proposal's opening kind replaces it or leaves it for tab opens.
    The `uniterm open` sub-question and its addition label now cover only opens that make a new pane.
  - Impacts and M2 now say that UTERM-019, being frozen, gets a "Superseded in part" marker, and that UTERM-039 is
    amended as usual and its revisit hook closed. M2 adds checks to UTERM-062, UTERM-018, and UTERM-049.
  - Routed checks: a focus move is spent only once it succeeds, and the `uniterm open` check depends on the kinds
    question. Added: the skew difference between `busy` and a new kind, and the save-tabs panel.
  - The critique's other two findings were already settled by the user's answers to the three Pending overrides:
    budgets now outlive runs, and the limit notice is bounded across runs by the same source.
- 2026-11-29 (autonomous, addition): M2's checks edit UTERM-062, UTERM-018, and UTERM-049, which brings their open and
  focus paths into this proposal's kinds.
- 2026-11-29 (autonomous, override pending): The draft's third critique, each claim checked against the code first.
  - A Pending override under "A budget per source bounds how often a program acts" recommends keying a controller run
    with no terminal session by its controller. Such a run's requester is its connection, and a trusted run is
    admitted with no review, so a loop of runs outside a terminal refills the budget unseen.
  - "Budgets live in memory with their source" now says a budget outlives its runs only for a session-bound run, and
    that only a full budget may be forgotten. The restart risk is restated truthfully and rated medium.
  - "UTERM-062's rate bound on tab opens" gains the plain behavior, both bounds, as a candidate, and each candidate
    names what it leaves undone. Four sub-questions that an earlier edit had placed under it moved back to "Which
    kinds".
  - "Where the check lives" is keyed by source and names the driver's key as open. "How effects that need no grant
    are keyed" is removed, since the source decision answers it.
  - The skew note now says an older ScriptWire client ends its whole run on an unknown failure kind.
  - Routed checks: UTERM-039 is amended in place or marked, depending on its status. UTERM-062's memory risk keeps a
    bound under the replacing candidate. The Summary says a session's runs share one budget.
  - The critique loop used its three passes. A closing re-check covers these fixes only.
- 2026-11-29 (autonomous): The closing re-check confirmed the third critique's fixes and found no design-level defect.
  Five implementation-level findings became milestone checks, and the older-client risk names the cost of a new kind.
  The draft converged.

## References

- [ADR-14](../adr/ADR-14-a-controller-controls-what-it-opened.md): P8, separate powers; P11 and P12, authority tied to
  the live binding; P15, a program's reach is always bounded; C1, show and ask effects need no grant
- [ADR-15](../adr/ADR-15-a-programs-operation-is-the-users.md) (proposed): a permitted action is not weakened,
  delayed, or hidden
- [ADR-11](../adr/ADR-11-deferred-applet-replies-never-hide-effects.md): a failure means nothing ran
- [ADR-13](../adr/ADR-13-outside-wires-stay-compatible-across-versions.md): C1, a change at version 0 lands in place
- [ADR-08](../adr/ADR-08-ui-responsiveness.md): the main thread never waits
- [ADR-18](../adr/ADR-18-unreadable-stored-data-is-kept-and-never-acted-on.md): stored data an older build cannot read
