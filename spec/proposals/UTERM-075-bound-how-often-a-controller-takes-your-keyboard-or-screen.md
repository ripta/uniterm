# UTERM-075: Bound How Often a Controller Takes Your Keyboard or Screen

**Status:** implemented
**Created:** 2026-11-29
**Updated:** 2026-12-05

## Dependencies

- [UTERM-019](UTERM-019-browser-automation.md): the browser input, open, and select commands this budget counts
- [UTERM-047](UTERM-047-rate-limit-status-per-source.md): the turn-bucket pattern this budget follows, and its rule
  that uniterm's own limit notice comes from the `uniterm` source and is never budgeted

## Impacts

- [UTERM-019](UTERM-019-browser-automation.md): "ADR Deviations". UTERM-019 is implemented, so its ADR-14 P15 entry
  gets a "Superseded in part by UTERM-075; see Decision Log" marker once this proposal is built.
- [UTERM-062](UTERM-062-viewer-tabs.md): a viewer command that selects a tab or takes the keyboard joins a budget kind
  here. Its "rate bound on a run's tab opens" is replaced by this proposal's opening kind, per "The opening budget
  replaces UTERM-062's rate bound on tab opens", and UTERM-062 is amended in place.
- [UTERM-018](UTERM-018-open-in-nearest-capable-pane.md): a program's open into the nearest pane counts against the
  kind for opening panes and tabs. Its routed opens that add a tab spend the opening kind in place of UTERM-062's rate
  bound, and a Launch Services sender stays keyed on the sending app. UTERM-018 M3 and M5 are amended in place.
- [UTERM-039](UTERM-039-controller-browser-tabs-are-not-capped.md): "ADR Deviations" and "Defer a rate bound
  on a controller's opens". The kind for opening a tab is the per-controller rate that decision's revisit hook asks
  for. Its ADR-14 P15 deviation closes when the user rules on the Pending override under that decision.
- [UTERM-049](UTERM-049-save-and-open-browser-tab-sets.md) M3, and UTERM-018 M3 to M5: each adds a path where a
  program opens or focuses something, which joins a kind here.

## ADR Deviations

None. This proposal closes the ADR-14 P15 deviation that UTERM-019 records. UTERM-039's deviation is the user's
decision. It closes when the user rules on the Pending override under it, and this proposal's Opening kind is the rate
that decision asks for.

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
- A program's `open-pane` focuses the new pane (`MainWindowController.swift:921`). A layout focuses its last new pane.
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
session a run is bound to, its root and generation, or a REPL's own key. A controller run with no terminal session is
keyed by its controller, the identity a trust selector pins: its controller ID, or its file's hash when it has none.
Any other program is keyed by its requester. A loop of runs in one terminal session, or of one controller outside a
terminal, spends one budget, so restarting never refills it. Amended 2026-11-29; see Decision Log.

Rationale: the user chose this on 2026-11-29, over a rule that a program's input never takes focus back from a pane
the user focused, and over amending ADR-14 P15 to count the user's Revoke as the bound. The focus rule would weaken a
permitted action, which ADR-15 rules out: "Once a program may act, its action is not weakened, delayed, or hidden." A
budget is a bound on authority, so it fits both ADR-14 and ADR-15. Keyed by grant, a loop of runs would get a full
budget each run, and a run the user trusted before is admitted with no question (`ScriptControllers.swift:348`).
UTERM-047 keyed status posts by terminal session for the same reason. Outside a terminal, a run's requester is its
connection (`ScriptQuestions.swift:542`), so a launchd job looping a trusted controller would refill a budget keyed by
requester on every run.

**Decided by:** user, 2026-11-29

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
session, or of a controller keyed by its controller, it outlives the runs and connections that spend it. Another
program keyed by its requester has a budget that ends with its connection. Its state is bounded in memory, and only a full budget may be forgotten to keep that bound,
since forgetting one that is not full would refill it. A budget is never saved, and it never reaches the trust store or the layout. A
relaunch starts every budget full. Amended 2026-11-29; see Decision Log.

Rationale: a budget that ended with each run would let a loop of runs refill it. ADR-18 keeps stored data an older
build cannot read from being acted on, and nothing stored avoids the question. A relaunch is the user's own act.

**Decided by:** new-proposal (autonomous), 2026-11-29

### The opening budget replaces UTERM-062's rate bound on tab opens

Decision: this proposal's opening kind is the one bound on a program's tab opens. It replaces UTERM-062's rate bound on
a run's tab opens. A viewer tab open, the viewer `open` command UTERM-062 adds, and a routed open UTERM-018 adds each
spend the opening kind, keyed by source. An open the user allowed from another app through Launch Services is keyed
by the sending app, as UTERM-018 keys it today, so those opens keep a bound.

Rationale: the user chose this on 2026-11-29, over keeping both bounds and over splitting them by what an open makes.
One open meets one bound, with one refusal. UTERM-062's bound is keyed on the run's grant, so a loop of trusted runs
would refill it. This changes the user's UTERM-062 decision of 2026-11-26 by the user's own answer.

**Decided by:** user, 2026-11-29

### A refused command reports `rate-limited`

Decision: a command refused by its budget fails with a new failure kind, `rate-limited`, on ScriptWire and as the exec
wire's error code. Its message names the kind of command and says the budget refills over time. It lands in place
while both wires are at version 0, under ADR-13 C1.

Rationale: the user chose this on 2026-11-29, over reusing `busy`, which means "another call of the same kind from
this caller" is in flight (`ScriptProtocol.swift:738-740`). The budget is a rate limit, so the name says that. An older
ScriptWire client cannot decode an unknown kind and ends its whole run on it
(`ScriptRuntime/ScriptWatchdog.swift:100`). That is never success, and scripts the app runs ship with the app.

**Decided by:** user, 2026-11-29

### A command counts only when it takes the keyboard or changes the selection

Decision: a command spends its kind's budget only when it moves the keyboard or the selection, or opens something. An
input or `navigate` sent to a tab that already holds the keyboard spends nothing.

Rationale: the user chose this on 2026-11-29, over counting every call. It matches ADR-14 P15's goal, and a script
typing into its own focused tab takes nothing from the user.

**Decided by:** user, 2026-11-29

### Four kinds, named by what a command takes from the user

Original question: which kinds, and each kind's size and refill. The sub-questions on a program's new window, on
UTERM-049 M3's save-tabs panel, and on a pane the user granted are answered here and in the next decision. The sizes
stay open.

Decision: there are four kinds, each named by what a command takes from the user.

- Keyboard: a command that moves the keyboard within a pane, such as `click`, `scroll`, `press-key`, `type-text`, and
  `navigate`, when it moves the keyboard
- Selection: a command that changes which tab a pane shows, such as the browser's `select` and a viewer's tab select,
  or which panes a window shows, such as `zoom-pane` and `unzoom-pane`. Amended 2026-12-05; see Decision Log.
- Opening: a command that adds a tab, a pane, a layout, or a window, or moves the program's own window. That covers the
  browser's `open`, `open-tab`, a viewer's `open`, `open-pane`, `request-layout`, `open-window`, `place-window`, an
  exec driver's layout, routed opens, and `uniterm open` under a session's open allowance. Amended 2026-12-05; see
  Decision Log.
- Questions: a command that asks the user something, such as `open-form`, the `ask-*` helpers, and UTERM-049's
  `save-tabs` panel

A path added later takes the kind of its effect. One command spends one kind, the kind of its main effect. A program's
new window is spent once, under the kind of the command that made it: `open-pane` in its own window spends Opening, and
a form with no room spends Questions.

Rationale: the kinds follow what the user loses, so a later path has an obvious home. That answers the risk "New focus
paths that join no kind". Opening stays one kind, as "The opening budget replaces UTERM-062's rate bound on tab opens"
and Impacts already say. Six kinds by command family would split that kind by what an open makes, and would let a
program that rotates kinds take the keyboard six kinds' worth of times. Input and `navigate` each take the keyboard
once per move, so splitting them protects no program. Three kinds would tie tab selection to the keyboard, so a
program that changes tabs often would lose its budget for typing. Two kinds would tie questions to opening, so a
program that opens many tabs could no longer ask.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### Commands on a pane a program adopted count like its own

Decision: no change. A program reaches a pane it did not open only through a group the user gives it from pane
chrome (`MainWindowController+Layout.swift:125-136`). The group's members then are the program's own panes, and every
authority check treats them that way. A command on them is counted by the same rule as on any pane the program holds.

Rationale: the sub-question named "the user's explicit grant", a path UTERM-069 removed. A program's own source pane
is a terminal or REPL tab, and `send` refuses both (`WindowScripting.swift:615`). A content replace that moves neither
the keyboard nor the selection is bounded by its targets, the panes the program holds, as ADR-14 P15 accepts. Keeping
apart adopted panes from opened ones would need new state that no authority check reads.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### One focus gate checks, moves, and spends

Decision: one budget store, owned by `WindowSet`, holds every source's budgets for the whole app. A program caller's
source key travels with the call, beside its grant, to the place where the effect happens. Applets do not move the
keyboard, change the selection, or open something for a program caller on their own. They ask the host's gate to do it
for the caller under a kind. The gate checks the budget, performs the move, and spends only once the move succeeded,
in one main-thread turn. A command that would not move anything, such as input to a tab that already holds the
keyboard, never reaches the gate's spend.

An open whose effect lands after its reply is spent at admission instead. That covers `uniterm open` under a
session's open allowance and a multi-file open from an app the user allowed. The gate checks and spends in the turn
that queues the request, and the queued request carries the paid turn and its source key. The drain's later window
forward step and placement pass through the gate as already paid, so they neither check nor spend again. Every such
request takes the keyboard when the drain brings the window forward, whatever routing then does with its files
(`LaunchOpenCoordinator.swift:284-292`). The spend happens only on the paths where a standing allowance admits the
open with no question, after their own guards. An open the user allowed by answering a question is bounded by that
answer and spends nothing. A `uniterm open` refused by its budget gets the `rate-limited` answer on the open wire, which
today answers a refusal only as text (`ScriptWire/ScriptProtocol.swift:1266`). That answer lands in place at version 0,
and an older command treats it as a failure.

An exec driver's source is its run, keyed by the run's owner ID. A new ID comes only with the user's Run or Restart
(`MainWindowController+Exec.swift:20-31, 110`), so a refill on restart is the user's own act, like a relaunch.

Rationale: only the effect site knows whether the keyboard will move (`BrowserApplet+Input.swift:182-190`). A check
upstream in `ScriptHost` or `driverAsked` would spend on moves that never happen, or predict them from focus that can
change before the queued command runs. It would also miss a driver's commands to its own pane, which go straight to
the dispatcher (`ExecDriverChannel.swift:382-392`). A store per window would give a source fresh budgets in each new
window it opens, and would end with the window while the source lives on. A gate owned by the host turns a forgotten
path into a test failure, where checks scattered across about 44 focus sites would each need remembering. Keyed by
pane, a driver's spent budget would pass to a different driver declared later in that pane. Spending a deferred open
at admission keeps its refusal immediate and in the reply. Spending at the drain would reply success and then drop the
files. Holding the reply would break `uniterm open`'s contract that its reply never depends on a file, and would let
held connections fill the listener. Giving the turn back when routing opens nothing would leave a loop of
`uniterm open` on a missing file free to pull the window forward. Amended 2026-11-30; see Decision Log.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### `open-pane` and `open-tab` raise structured failures in Janet

Decision: `open-pane` and `open-tab` raise `{:kind ... :message ...}` failures, as `send-command`, `request-layout`,
and forms already do. Every Janet call the budget can refuse then lets a script match `:rate-limited`. The change
covers every failure on those two calls, not only the budget's. It lands in place while the Janet API version is 0,
under ADR-13 C1. The other plain-text calls keep their shape.

Rationale: a refusal refills, so a script's natural answer is to wait and retry. That needs a kind it can match. Text
alone would make a script parse English that no contract fixes. Changing every plain-text call would reach calls the
budget never refuses. No tracked Janet file outside the tests calls either function. A script that expected a string
gets a struct, which is never read as success.

**Decided by:** user, 2026-11-30

### One command spends one turn, however much it opens

Decision: a command spends one turn of its kind, however many tabs, panes, or windows it makes. A `uniterm open` of
many paths, a layout of many panes, and a multi-file open from an app the user allowed each spend one Opening turn.
The size of one command is bounded by its wire limits: 256 paths for `uniterm open`
(`ScriptWire/ScriptProtocol.swift:831`) and 16 panes for a layout (`WindowKit/LayoutRequest.swift:60`).

Rationale: this is the plain behavior, and it matches the user's own multi-file open. A turn per thing opened would
refuse any command larger than the burst forever, however long the program waited, which breaks "Each budget refills
over time". Its count is also unknown when the refusal must be sent: `uniterm open` replies before any path is routed
(`ScriptOpen.swift:259-262`), and routing later refuses, asks about, or places each file. A cap on one command's size
would bring back a count cap only programs have, which UTERM-039 removed.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### Each kind holds a small burst, refilled one turn per 10 seconds

Original question: the burst and refill for each kind.

Decision: each kind holds 6 turns and refills one turn every 10 seconds, as UTERM-047's status budget does. The
four bursts sum to 24, and the steady rate sums to 24 takings a minute. Each pair is one named constant, and a test
pins the sum.

Each ask opens a form, so each ask spends a Questions turn, with one exception. The first ask after the user
submitted that requester's last form spends nothing. A cancel, a dismissal, an end the program caused, and a discard
of an open form give no such credit. The credit does not accumulate, so free asks never outnumber the user's
submissions. Amended 2026-11-30; see Decision Log.

Rationale: each size is the smallest burst that admits every program the repository runs. UI tests make 1 to 3
counted calls per kind, and the `open-pane` fixture makes 4. A Keyboard spend happens once per move, so filling a web
form after one click spends one. No bundled script exists that would justify a larger burst. A wizard paced by the
user's own submissions is never refused, however long, so `ask-all.janet`'s eight questions fit in 6 turns. A program
that loops opening and discarding forms, or re-asks each time the user closes the form, spends every time. Counting
an ask only when it moves the keyboard would leave free a loop that resets the form the user is typing in. Counting
every ask would refuse a quick wizard of ten questions at the user's own pace. The credit follows the rule that an
open the user allowed by answering is bounded by that answer.

**Decided by:** user, 2026-11-30

### Version skew of the `rate-limited` refusal

Decision: every wire that carries the refusal is at version 0, so each change lands in place under ADR-13 C1. An older
peer refuses the new answer and never reads it as success. A newer peer never meets the answer from an older app,
which never sends it.

- ScriptWire: an older client, a bundled helper or a native controller, throws on the unknown failure kind
  (`ScriptProtocol.swift:1413-1414`) and ends its run
- The exec wire: the error code is a free string (`ExecProtocol.swift:213`), so an older driver reads an error it does
  not know, which is still a failure
- The `uniterm open` answer: an older command throws on an answer it does not expect, a failure with an error status
- The Janet API: a script written for a plain-text failure from `open-pane` or `open-tab` receives a struct, and the
  call still fails

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

## Design Decisions (Open)

## Risks

- **Sizes that refuse ordinary work** — likelihood: medium, impact: medium. A budget set too small refuses a
  legitimate script. No example controllers ship with the app, so the sizes rest on the UI tests and package fixtures
  that drive programs. A user's own shell loop under a session's open allowance, such as `find -exec uniterm open {}
  \;`, can reach the Opening limit. Mitigation: M1 runs every driving test and fixture within the budgets. Each kind's
  size is one constant with a test. The `uniterm open` refusal names the form that opens many paths in one command,
  which spends one turn.
- **A program outside a terminal that reconnects** — likelihood: low, impact: low. A program that is not a controller
  and has no terminal session is keyed by its requester, its connection, so a loop that reconnects gets a fresh budget
  each time. Accepted: such a program talks to the socket directly, is never trusted per version, and each connection
  is reviewed by the user (`ScriptControllers.swift:338`).
- **New focus paths that join no kind** — likelihood: medium, impact: medium. UTERM-062, UTERM-018 M3 to M5, and
  UTERM-049 M3 each add a path where a program opens or focuses something. Mitigation: each is named under Impacts.
  The gate tests in M1 and M2 sweep the command tables, so a path that skips the gate fails a test.
  M2 adds a check to each of those proposals, by amendment, that its new path spends a kind here, or counts it here if
  that path has already landed. Editing those proposals is an addition.
- **A refusal an older program misreads** — likelihood: low, impact: medium. A program written before this lands sees
  a new refusal on a call that used to succeed. Under a new failure kind, an older ScriptWire client ends its whole run.
  Accepted: it is never read as success, per ADR-13 C1 at version 0, and scripts the app runs ship with the app.
  Native controllers are deployed apart from the app, and they too fail on the unknown kind.
- **A program paced at the refill rate is never named** — likelihood: medium, impact: low. A program that takes the
  keyboard once every 10 seconds, or rotates the four kinds, is never refused, so the limit line never names it.
  Accepted: ADR-14 P15 asks for a bound, and the pace is one. The user finds a program that holds panes by its marks
  on them, and revokes it there. A session that loops `uniterm open` under its open allowance holds no pane and has no
  revoke control. Its opens are anchored to the session's own pane, where the user stops the loop or closes the tab.
- **A trusted controller that starts sessions running programs** — likelihood: low, impact: medium. A trusted
  controller with a standing launch grant for an executable that runs uniterm programs could open terminal panes
  through `request-layout`, up to 16 per Opening turn. Each new session is a fresh source with full budgets. Not
  confirmed: it is unknown whether a typical launch scope covers such an executable. Accepted: the controller's own
  Opening kind bounds how fast new sessions appear, so the sum stays bounded, and the user granted that launch.
- **Two files that declare one controller ID share a budget** — likelihood: low, impact: low. A controller run
  outside a terminal is keyed by its controller ID, so two differently signed files that declare the same ID share
  one budget, and one can spend the other's. Accepted: the user admitted both, and the cost is only a refusal.
- **The rationale leans on a proposed ADR** — likelihood: low, impact: low. "A budget per source" and "A refusal is
  immediate" cite ADR-15, which is proposed. Accepted: ADR-14 P15 alone requires the bound, and ADR-11 alone requires
  that a refusal means nothing ran.

## Milestones

### M1: The budget, with input

**Status:** DONE

- A budget store keyed by source is bounded in memory and never saved
- A loop of runs in one terminal session spends one budget, and a restarted run does not refill it
- The store stays within its memory bound without forgetting a budget that is not full. UTERM-047's status store
  forgets its least recently used source whether or not it is full (`StatusCenter.swift:205-213`), so that eviction
  is not reused
- A controller run outside a terminal is keyed by the identity a trust selector pins, so a loop of its runs spends one
  budget. An unsigned file has no controller ID (`ControllerPolicy.swift:22-23`), so its key is its file hash
- `click`, `scroll`, `press-key`, and `type-text` past the Keyboard budget are refused at once as `rate-limited`, and the
  tab's page sees no event and the keyboard does not move
- Input sent to a tab that already holds the keyboard spends nothing
- A command within budget behaves exactly as before, focus move included
- A command refused before any effect spends nothing: a bad argument, a tab the program does not own, a tab that is not
  selected, and a focus move AppKit refuses. The budget is checked first, then the focus moves, and the budget is spent
  only once the move succeeds
- The budget refills at its rate, tested with an injected clock and no real timer
- Every UI test and package fixture that drives a program runs within the budgets. Only keyboard input spends in
  this milestone, so the fixtures of the other kinds run within theirs in M2. Amended 2026-12-05; see Decision Log.
- A test pins each kind's burst and refill, the sum of the four bursts at 24, and the sum of the four steady rates at
  24 takings a minute
- The first refusal in a stretch posts one status line from the `uniterm` source, naming the program and the kind. A
  second refusal in the same stretch posts nothing. A refusal after the budget is whole again posts a new line
- The refusal reads the same in the Janet result, the status line, and `docs/scripting.md`
- The Janet module maps the new failure status to `:rate-limited`, on every structured call
- `open-pane` and `open-tab` raise structured failures in Janet, and the Janet fixtures that matched their message text
  match `:kind` instead
- The budget check, the move, and the spend run in one main-thread turn, with no suspension point between them
- A program's change of the first responder spends the Keyboard kind in any window, key or not
- A test fails when a program command changes the first responder without passing through the gate. It sweeps the
  command tables, `ScriptCallTable` and each applet's command schema, not a hand-written list. The commands that
  spend a kind in M2 stay on a short list of ungated commands in the test, which M2 empties. Amended 2026-12-05; see
  Decision Log.
- The store drops a budget once it is full again, and drops a terminal session's budget when its generation ends. A
  budget that is not full is never dropped for room, and a new source is never refused for room. The test drives the
  drop with the injected clock. The bound rests on this: a budget that is not full exists only for a live session, a
  live driver run, a live connection, or a controller or sending app the user admitted
- When the source is a session's open allowance, the limit line names the session's pane, and says that stopping the
  loop or ending the session there ends the opens
- The limit line shows in the window where the program acts, or the active window when it has none. The app's fold of
  repeated refusal lines never hides it, so each source's first refusal in a stretch is named. The line says where to
  revoke the program

**As built:**

The budget store is app-wide and lives in `WindowSet`. It keeps one bucket per source and kind, on the status queue's
turn bucket, with an injected clock and no timer. It forgets a source only when every kind is whole again, or when the
source ends. A terminal session's budgets end with the session's generation, and a connection's own source ends with
its connection. A controller's budget never ends with a run.

- The gate is `WindowSet.takeTurn`, reached by an applet through a new `AppletHost` requirement with no default. The
  command carries its source on `CommandCaller` and `ValidatedAppletCommand`. Every production caller of a program's
  command sets one. `ScriptHost.budgetSource` builds it from the status
  source, except that a controller run outside a terminal is keyed by its identity. UTERM-076 reads this key.
- The browser's input commands declare `takes: .keyboard` in their schema. A tab that already holds the keyboard never
  reaches the gate. Argument, ownership, selection, and window checks all run before the gate, so they spend nothing.
- `rate-limited` is `ScriptFailureKind` 9, `AppletCommandError.Code.rateLimited`, the exec wire's error code by raw
  value, and the Janet keyword by the shim's name table. The `uniterm ask` command maps it to exit status 80, a status
  of its own. Amended 2026-12-05; see Decision Log.
- A test pins each kind's 6 turns and 10 seconds, and the sums of 24 and 24 a minute. The refusal's text and the limit
  line are one constant each, and `docs/scripting.md` quotes them.
- The sweep tests run every command of the browser and the text, image, and map viewers with the schema's example
  arguments while another view holds the keyboard. A command that declares no budget kind must leave that view the
  keyboard, and a command that answers `bad-argument`, `unsupported`, or a missing power fails the sweep, so it cannot
  pass on a bad example. They found no command that moves the keyboard outside the gate besides `open`, `navigate`, and
  `select`, which M2 takes. `ScriptCallKind.takes` classifies every wire call, and a test pins the opening and asking
  calls, which M2 gates.
- Thirteen browser commands cannot run in the test build, such as `watch-console` and `start-profile`. They need a
  private WebKit capability that this macOS build's record lacks, so they answer `unsupported-capability` before the
  applet runs. The sweep counts them apart and requires more than 30 others to run. They act through the inspector
  and call no focus code, but the sweep did not prove it. See Decision Log.
- A driver's commands carry the budget of its run, keyed by the run's owner ID, on its own pane and on every other
  pane it commands. The key is new for each Run and Restart, so a restart is the user's act, and the run's budgets end
  when its channel ends. M2 adds the other kinds on the same key.
- A command with no budget source never passes. The window layer's `sendCommand` takes a non-optional source, so a
  program caller that forgets one is a compile error. At the gate, a command whose source is nil fails as an internal
  error and the move never runs, and a test pins that. The user's own actions never reach the gate.
- The first refusal of a stretch posts through the window's status center and skips the app-wide refusal fold. The
  open-allowance wording and the pane name are built and tested, and M2 sets the flag where the open command spends.
- `open-pane` and `open-tab` raise structured failures. Argument errors found before the call keep the script's plain
  text, as `send-command`'s do.

### M2: Opening, selecting, and forms

**Status:** DONE

- `navigate` spends the Keyboard kind, and selecting a tab, opening, and asking each spend their own kind, only when
  they move the keyboard or the selection, open something, or ask
- A browser `open` with an address spends the Opening kind once, not also the Keyboard kind
- UTERM-049's `save-tabs` panel spends the Questions kind
- The first ask after the user submitted the requester's last form spends nothing. An ask after a cancel, a
  dismissal, an end the program caused, or a discard spends, and a second free ask never follows one submission
- Several `uniterm ask` calls in one terminal session share the session's requester, so the credit carries from one
  call to the next
- The gate test also covers opens that come through neither `ScriptCallTable` nor an applet schema: the `uniterm open`
  message and Launch Services routing
- A layout past its Opening budget is refused before staging builds any applet, and the check is repeated in the
  publish turn
- A program's new window spends the Opening or Questions kind of the command that made it, exactly once
- The gate test from M1 also fails when a program command changes the selection or the tab and pane set without
  passing through the gate. Its list of ungated commands is empty. Amended 2026-12-05; see Decision Log.
- `ask-all.janet` runs through the real gate in `WindowSet`, not a fake window API, and spends no more than its credits
  allow. Moved from M1, since an ask spends its kind only here. Amended 2026-12-05; see Decision Log.
- Every UI test and package fixture that opens, selects, or asks runs within the budgets. Moved from M1, since only
  keyboard input spends there. Amended 2026-12-05; see Decision Log.
- `uniterm open` under a session's open allowance spends the Opening kind, keyed by its terminal session. An
  open the user allowed from another app spends it keyed by the sending app
- A viewer tab open meets only the opening kind. UTERM-062's rate bound is gone, and UTERM-062's decision and M1
  check, and UTERM-018 M3 and M5, are amended in place to say so
- Spending one kind never refuses another
- A driver's commands to its own pane and to other panes spend one budget per kind, keyed by its run's owner ID. M1
  keys the Keyboard kind so, and this adds the other kinds on the same key. Amended 2026-12-05; see Decision Log.
- A budget keyed by a driver's run is dropped when the run ends, full or not, since its key never recurs. M1 drops it
  at the run's end, and a test here covers every kind. Amended 2026-12-05; see Decision Log.
- A source acting in two windows spends one budget for each kind
- An exec driver's layout and `open-tab` are counted, as a script's are, under the driver's run key from "One focus gate
  checks, moves, and spends"
- An effect that needs no grant, such as a form or a program's own new pane, is bounded by its source, keyed per "A
  budget per source bounds how often a program acts", so a controller run outside a terminal spends its controller's
  budget
- The refusal reads the same in the exec wire reply as in the Janet result
- `docs/scripting.md` names each kind and its refusal
- `uniterm open` under a session's allowance past the Opening budget is refused in its reply with the `rate-limited`
  kind and its own exit status, and nothing is queued. An older `uniterm open` command treats the unknown answer as a
  failure, never as success
- An open the user allowed by answering a question spends nothing, and an open refused by its session or peer guards
  spends nothing
- A multi-file open past the budget from an app the user allowed posts only the budget's one status line for the
  stretch, and no second refusal line
- The drain's window forward step for a paid open passes the gate without a second check or spend
- An open the user made from Finder or another of Apple's openers passes the drain and the gate unpaid, and is never
  counted
- The refusal text for `uniterm open` names the form that opens many paths in one command
- `request-layout` spends in the turn that publishes the layout. A layout refused while staged, such as for a missing
  directory or a revoke during the wait, spends nothing
- `docs/scripting.md` names the 256-path and 16-pane wire limits as the bound on one command's size, and a test pins
  both
- UTERM-039 M1's test that opens at least 17 tabs from one grant is amended to run within the Opening budget, or with
  the budget's clock advanced
- UTERM-019, which is implemented and frozen, gets a "Superseded in part by UTERM-075; see Decision Log" marker on its
  ADR-14 P15 deviation and a Decision Log entry that records it. `proposals.py freeze` accepts the marker there
- UTERM-039's M1 17-tab check carries the opening budget, and a Decision Log entry in UTERM-039 records that the opening
  kind is the per-controller rate its deferral asks for. Its ADR-14 P15 deviation, its "Defer a rate bound on a
  controller's opens" decision text, and its revisit hook are the user's of 2026-11-21. They stay as written until
  the user answers whether to close them. Amended 2026-12-05; see Decision Log.
- UTERM-062, UTERM-018, and UTERM-049 each carry a check that their new open or focus paths spend a kind here, or a
  kind here counts the path that has landed. Accepted proposals are amended in place, with an "Amended" marker
- UTERM-062's accepted risk "Program-opened text and map tabs have no memory bound" now rests on the opening kind,
  which covers the viewer `open`
- The bug file is closed

**As built:**

The gate grew three primitives on `WindowSet`: a check that spends nothing, a spend that rethrows its move's own error
unspent, and a payment that spends at admission and hands back a proof only the gate can make. Applets still reach the
gate through `takeTurn`. The window layer reaches it through the other three, since its moves throw
`ScriptCallError`. Every window-layer call now takes a non-optional budget source, so a call that forgets one is a
compile error. `takeTurn` and the spend share one path: `ProgramBudgets.take` owns the check, the move, and the
spend, and `WindowSet` posts the first refusal's line. Each keeps only its own error type at the edge. See Decision
Log, 2026-12-05.

- Opening: `open-pane`, `open-tab`, `open-window`, `place-window`, `request-layout`, an exec driver's layout, the
  browser's `open`, `uniterm open` under a session's allowance, and a Launch Services open from an app the user
  allowed. A new window made by one of these is spent once, under the command's own kind. A layout is checked before
  staging builds any applet and spends in the publish turn, so one refused while staged spends nothing. `place-window`
  spends only when the window moves. It pays before the first full-screen transition, since the move waits on it. A
  transition that fails with the window still in full screen moved nothing, so the turn goes back.
- Selection: the browser's `select` when the selection changes, and `zoom-pane` and `unzoom-pane` when they change
  what the window shows. See Decision Log.
- Keyboard gained `navigate`, only when the load takes the keyboard to the page.
- Questions: every ask spends, except the first after a submission. The credit lives in the host, keyed by the
  requester, and survives a connection only for a terminal session. A discard of a form the user already submitted
  keeps the credit. The helpers discard each form after reading it, so the credit first failed on every `ask-*` helper.
  The `ask-all` test through the real gate found it. A form the window layer refuses gives the credit back.
- `uniterm open` under a session's allowance spends at admission. A refused one gets the new `openRateLimited` answer
  on the open wire, which an older command reads as a failure. The command exits 80, as `uniterm ask` does for the same
  refusal, and no other outcome uses 80. See Decision Log. The open an answered question allowed, and an open the
  session or peer guards refused, never reach the gate. A Launch Services sender with a standing grant is keyed by its
  process ID and version, with its own limit line, and its budget ends with the sender. That is the same identity
  UTERM-018's coordinator keys a sender's standing grant by today, so "keyed by the sending app" holds, and a sender
  ends its grant and its budget together. The drain's window forward
  step makes no second check. An open from Finder or another of Apple's openers spends nothing.
- A driver's budget also drops where the run's owner is released, which a closed pane reaches too. M1 dropped it only
  when the channel ended, so the drop no longer waits on the channel.
- The gate tests sweep `ScriptCallKind` with an exhaustive `switch`, so a new wire call fails to compile until it is
  placed. With every budget spent, each gated call is refused as `rate-limited` and leaves panes, tabs, selection,
  zoom, frames, and the first responder as they were. The browser and the three viewers sweep the same way, with the
  list of ungated commands gone. The wire limits of 256 paths and 16 panes are pinned, and `docs/scripting.md` names
  both.
- UTERM-019, UTERM-039, UTERM-062, UTERM-018, UTERM-049, and UTERM-066 are amended or marked. UTERM-039's deferral
  decision and revisit hook are left for the user. See Decision Log.
- The 13 inspector-backed browser commands that M1 could not sweep still answer `unsupported-capability` in the test
  build. This milestone did not change that.
- A batch the router asks about under a Launch Services grant has already spent its one turn at admission. The user's
  answer to that question bounds the open, but the turn is not given back. This follows the decision that a deferred
  open spends at admission.
- Budget audit, per source and kind. The count is the most any one test spends. Package fixtures that run through the
  real gate are `PresentationTests` (1 Opening), `ProgramBudgetFormTests` running `ask-all.janet` (3 Questions), and
  the browser tests, whose clocks the tests own. The other fixtures run on a fake window layer that spends nothing.
  UI tests run on the real clock. The most any one test spends from one source is 3 Opening
  (`BrowserRemoteUITests`, `MarkerUITests`: a layout, and one or two browser opens), 1 Selection (`PaneTreeUITests`:
  a zoom), 2 Questions (`QuestionsWireUITests`), and 1 Opening (`ScriptOpenUITests`, `ExecPaneUITests`,
  `PresentationUITests`, `TextViewerUITests`, `ImageViewerUITests`). All are within 6. The `BrowserRemoteTests`
  17-open test and `QuestionsPlacementTests` spend past 6, so they advance a clock or give each requester its own
  source.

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
- 2026-11-29: The user answered four questions.
  - The user took the Pending override, and its line is removed. "A budget per source bounds how often a program acts"
    said the source is "the requester otherwise". A controller run with no terminal session is now keyed by its
    controller, and any other program by its requester. The restart risk is replaced by a narrower one.
  - The user chose to replace UTERM-062's rate bound on tab opens with this proposal's opening kind, over keeping both
    and over splitting them. This changes the user's UTERM-062 decision of 2026-11-26. A Launch Services sender stays
    keyed on the sending app. The open question is removed and settled as "The opening budget replaces UTERM-062's rate
    bound on tab opens".
  - The user chose a new failure kind and named it `rate-limited`, since the budget is a rate limit and "limited" was
    unclear. The open question is settled as "A refused command reports `rate-limited`". Its Janet sub-question stays
    open.
  - The user chose that a command counts only when it takes the keyboard or changes the selection.
- 2026-11-30: Review start: 2 milestones, 10 settled decisions, 4 risks, no `**Live after:**` lines or row gates; out
  of scope: limits on CPU, memory, network, and disk. The user asked for an autonomous review of the three open
  questions, at commit "Record the user's four answers in UTERM-075". The premise trace confirmed every focus path in
  Motivation and found no rate bound in code. The `open-pane` focus citation moved from line 917 to 921, where the
  focus call is.
- 2026-11-30 (autonomous): Round 1 settled four open questions, each converged in one critique pass.
  - "Which kinds" settles as "Four kinds, named by what a command takes from the user": Keyboard, Selection, Opening, and
    Questions, with each later path taking the kind of its effect. Six kinds by family, three, and two were weighed. The
    new-window and save-tabs sub-questions are answered by it. Its size sub-question stays open as "Each kind's size and
    refill", without the note that input needs a larger burst, since Keyboard spends once per move.
  - The granted-pane sub-question settles as "Commands on a pane a program adopted count like its own", no change. The
    grant it named no longer exists, and an adopted group's members are the program's own panes.
  - "Where the check lives" settles as "One focus gate checks, moves, and spends": one app-wide store in `WindowSet`,
    with a host gate that checks, moves, and spends at the effect, and an exec driver keyed by its run's owner ID. Two
    upstream checks and a store per window were weighed.
  - The Janet question settles as "`open-pane` and `open-tab` raise structured failures in Janet", over plain text and
    over changing every plain-text call.
  - Routed checks: M1 gains the Janet status mapping, the structured failures, one main-thread turn for check and spend,
    a focus move in a window that is not key, and a test that every program focus change passes the gate. M2 gains one
    budget per driver run across its own and other panes, dropping a run's budget at run end, and the save-tabs panel.
- 2026-11-30 (autonomous, addition): "`open-pane` and `open-tab` raise structured failures in Janet" changes every
  failure on those two calls, not only the budget's.
- 2026-11-30 (autonomous): Round 2 settled "Each kind's size and refill", and a gap it raised.
  - "One command spends one turn, however much it opens", over a turn per thing opened and a per-command cap. This review
    first leaned toward a turn per thing opened. The critique showed that it refuses a large command forever, and that
    `uniterm open` cannot know its count when it replies.
  - "Each kind holds a small burst, refilled one turn per 10 seconds": 6 turns for Keyboard, Selection, and Opening,
    and 8 for Questions, over one size for every kind, larger hand-picked sizes, and provisional sizes left to M1.
  - Routed checks: M1 runs every driving test and fixture within the budgets and pins the sizes and their sum. M2
    documents and pins the wire limits, and amends UTERM-039 M1's 17-tab test.
- 2026-11-30 (autonomous): Round 3 settled "When an open whose effect lands after its reply spends", added after round
  2. A deferred open spends at admission, and the queued request carries the paid turn through the drain. Spending at
  the drain, holding the reply, and giving the turn back when routing opens nothing were weighed. "One focus gate
  checks, moves, and spends" said the gate spends "only once the move succeeded, in one main-thread turn" for every
  path. It now spends a deferred open at admission. Routed checks: M2 gains the `uniterm open` refusal kind and exit
  status, no spend on user-answered or guard-refused opens, one status line for a Launch Services refusal, and the paid
  drain step.
- 2026-11-30 (autonomous): The coherence pass found that "Each kind holds a small burst, refilled one turn per 10
  seconds" refused a wizard paced by the user's answers. It said Questions holds 8 and "Each ask spends a Questions
  turn, since each claims the user's attention anew". It now holds 6, and the first ask after the user submitted the
  requester's last form spends nothing. Weighed: counting an ask only when it moves the keyboard, every ask, and a
  credit keyed on the program's discard call. Dissent left standing: the credit rests on reading a form opened in the
  tab the user just submitted as "opens something" under "A command counts only when it takes the keyboard or changes
  the selection". Read the other way, an ask counts only when it moves the keyboard. The question goes to the review
  gate.
- 2026-11-30 (autonomous): The coherence pass's other findings. M2's key for effects that need no grant now follows "A
  budget per source", not UTERM-047's key. M1's gate test covers focus changes, and M2's covers selection and the tab
  and pane set, each sweeping the command tables. M2's stale kind names now read Opening and Questions. Routed checks:
  dropping a budget once full or at a session's end, where the limit line shows and that it says where to revoke,
  user opens through the drain staying unpaid, `request-layout` spending in its publish turn, and the `uniterm open`
  refusal naming the many-paths form. A settled decision states the refusal's version skew on each wire. The Risks
  section drops the bundled example controllers that do not exist, and gains three accepted risks: a program paced at
  the refill rate, two files that declare one controller ID, and the rationale's reliance on a proposed ADR.
- 2026-11-30 (autonomous): A re-check of the coherence fixes converged with no design-level defect. Its routed checks:
  M1 states the memory bound's basis and names the session's pane in the limit line for an open allowance; M2 carries
  the credit across `uniterm ask` calls, covers the open message and Launch Services routing in the gate test, refuses
  a layout before staging, and lists a program-caused end among the outcomes that give no credit. The acceptance of
  "A program paced at the refill rate is never named" now names the path for a session that holds no pane.
- 2026-11-30 (autonomous): Risk review. Added "A trusted controller that starts sessions running programs", rated on
  an untraced path and accepted. "New focus paths that join no kind" now rests on the gate tests too. No risk is rated
  high likelihood and high impact.
- 2026-11-30 (autonomous): ADR candidate (cuts across the system): every program command that takes the keyboard,
  changes the selection, or opens something passes one budgeted gate. Declined: applies ADR-14 P15, which already
  requires every power and effect a program can use to carry a bound.
- 2026-11-30: Review gate: kept all. The user chose that the first ask after a submission spends nothing, read as "opens
  something" under "A command counts only when it takes the keyboard or changes the selection", over counting an ask
  only when it moves the keyboard and over counting every ask. The user kept that an open the user allows by
  answering spends nothing, which settles the growth question for both exceptions. The user kept the structured
  Janet failures on `open-pane` and `open-tab`, which keeps that addition.
- 2026-11-30: The user accepted the proposal.
- 2026-11-30: Scheduled as M1-M2 in queue.md.
- 2026-12-05 (autonomous): M1 built. Three checks of M1 moved or narrowed, each a run best guess.
  - "Every UI test and package fixture that drives a program runs within the budgets, `ask-all.janet` included" said
    nothing about which kinds. Only Keyboard spends in M1, so it now says the other kinds' fixtures run in M2.
  - "`ask-all.janet` runs through the real gate in `WindowSet`" moved to M2. It said M1 would show the fixture spends no
    more than its credits allow. An ask spends its kind only in M2, so the test could prove nothing in M1.
  - "A test fails when a program command changes the first responder without passing through the gate" said the test
    sweeps with no hand-written list. It now keeps a short list of the commands M2 gates, `open`, `navigate`, and
    `select`, and M2's check says the list is empty. Without the list, M1's test would fail on the commands M2 owns.
  - "Every UI test and package fixture that drives a program runs within the budgets" now also lives in M2 as "Every UI
    test and package fixture that opens, selects, or asks runs within the budgets", so a milestone owns it.
- 2026-12-05 (autonomous): M1's review found two gaps, and each is closed in M1.
  - A driver's commands carried no budget, so the Keyboard budget did not bound a driver. M1 keys a driver run's
    budget by its owner ID, on its own pane and on other panes, and drops it when the run ends. M2's two driver checks
    now say M2 adds the other kinds on that key and tests the drop for each.
  - "A caller with no source spends nothing" let a program caller that forgot its source pass. A command with no source
    now fails as an internal error at the gate, and the window layer's `sendCommand` takes a non-optional source.
  - The sweep covers the text, image, and map viewers as well as the browser, and fails when a command refuses its own
    example. Thirteen browser commands answer `unsupported-capability` in the test build, so the sweep cannot run them.
    They are inspector-backed and call no window code, which was read and not proven. A host with those capabilities
    would run them, so a CI job on such a host would close the gap.
- 2026-12-05 (autonomous): `rate-limited` exits 80, from `uniterm open` and `uniterm ask` alike. This is a run best
  guess, and it replaces M1's guess that `uniterm ask` reports it with 75, the status of `busy`. M2's check says
  `uniterm open`'s refusal gets its own exit status. A status shared with `busy` is not its own, and a script could not
  tell a budget that refills from a full pane. 80 is unused by every `Exit` value of the command and by every
  `UNITERM_JANET_EXIT_*` status (the memory limit is 79 and Ctrl-C is 130). Sysexits names nothing for it, and it sits
  after the memory limit's 79. `busy` keeps 75. The same status for both commands makes one refusal read the same
  everywhere. A test pins that no two statuses are alike. M1's As built said the `uniterm ask` command maps it to its
  busy exit status. It now says 80.
- 2026-12-05 (autonomous): M2 built. Run best guesses, each on the documents named.
  - `place-window` spends Opening, only when the window moves. Outside full screen it set the window's frame on every
    call, so a loop pulled the window back each time the user moved it. M1 filed it under "a permission of its own
    already bounds it", and ADR-14 P15 says a standing grant is not a bound. Opening is the kind for a call that moves
    the program's own window. A call that finds the window where it belongs spends nothing. "Four kinds, named by what a
    command takes from the user" listed Opening without it, and now names it. M1's table filed it as taking nothing.
  - A placement pays its turn before the first full-screen transition, and gives it back when that transition fails with
    the window still in full screen. A failed transition throws only after the window was asked to toggle, so the
    window may or may not have moved. The window's own state decides, as the error text already says "may have left".
  - `FormPayment.credit` carries a token only the host can make, as a paid turn can only come from the gate. The DEBUG
    Questions test hook pays from a source of its own for each ask, so it needs no credit.
  - `zoom-pane` and `unzoom-pane` spend Selection, only when they change what the window shows. A zoom hides the user's
    other panes and moves the keyboard to the zoomed pane, which is what a tab select does to a pane. It is not Opening,
    since nothing is added, and not Keyboard, since the keyboard move is a side effect of the change. "Four kinds"
    listed only tabs under Selection, and now names the zoom. The alternative was to leave them unbounded. That leaves a
    loop of zooms hiding the user's panes, which P15 does not accept.
  - The limit line for a Launch Services sender reads "Quitting <app> ends its allowance to open files." Such a sender
    has no pane and no control badge, so neither earlier line fits. Its budget ends with the sender, since its process
    ID and version never recur. It is keyed `launch-sender:<pid>:<version>`.
  - `uniterm open` and `uniterm ask` exit 80 on `rate-limited`. See the entry above.
  - A discard of a form the user already submitted keeps the credit. The draft discarded the credit on every discard.
    That broke the rule "the first ask after a submission is free" for every `ask-*` helper, which discards each form
    after reading it. The `ask-all` test through the real gate failed first. "A discard of an open form" is the case
    that gives no credit, as the check says.
  - A form the window layer refuses gives the credit back, so a refused ask does not use the user's submission.
  - A driver's budget drops where the run's owner is released, as well as when its channel ends. A closed pane releases
    the owner, so the drop never waits on the channel. This is not a traced gap. It is a second path to the same drop.
  - Opens that no ScriptCallTable row or applet schema covers, `uniterm open` and Launch Services, are tested at the
    opener and the coordinator, since neither is a wire call.
  - UTERM-039 M1's 17-tab check says the test advances the budget's clock. UTERM-062's Impacts entry, risk, and M1 check,
    and UTERM-018's Impacts entry and M3 and M5 checks, now name the opening kind. The user decided that in "The
    opening budget replaces UTERM-062's rate bound on tab opens". UTERM-049 M3 gained the `save-tabs` Questions check
    and the tab-file open check. UTERM-066's ADR-14 P15 entry says the gap is closed. UTERM-019 carries the "Superseded
    in part" marker, with its own Decision Log entry. No text under UTERM-062's Design Decisions changed.
    UTERM-062 records the user keeping the rate bound on program tab opens on 2026-11-26. The user's answer of
    2026-11-29 in this proposal supersedes that choice, so its Impacts entry, risk, and M1 check changed.
  - UTERM-039's "Defer a rate bound on a controller's opens" decision, its ADR-14 P15 deviation entry, its risk text, and
    its revisit hook are the user's of 2026-11-21. The milestone check said to close them in place. The rules say only
    the user changes a user's decision, and UTERM-075's decision names only UTERM-062's bound. The text and hook stay.
    UTERM-039's log records that the opening kind is the rate it asks for. The question for the user: close the
    deferral, remove the hook, and mark the deviation closed, or keep them. M2's check was narrowed to match.
- 2026-12-12 (bug triage, best guesses for the user to rule on): Amended for a bug. A tab the page opens in answer to
  a program's `click`, `scroll`, `press-key`, or `type-text` spends one Opening turn of the program's budget. This
  applies "A path added later takes the kind of its effect". It covers a followed link that opens a window and a
  handler's `window.open`. See `bugs/20261207-controller-click-opens-pop-ups-with-no-budget.md`. The guesses:
  - The kind is Opening, spent once for an input command however many tabs open, as "A command spends one turn of its
    kind" says. Not built: Selection when the tab opens selected, and no spend at all.
  - A program past its budget gets no tab. Not built: opening the tab in the background, and opening it selected
    anyway. Both still add a tab for every input, so neither bounds the effect.
  - The input has already run and replied by then. So this refusal is not the immediate, named answer that "A refusal
    is immediate, and nothing runs" describes. The user sees the limit line, and the program sees no tab. That
    decision's text is unchanged, and this path is an exception to it.
  - The source travels from the input command to WebKit's later request for a window. The tab remembers its latest
    program input until the user's own mouse or key input arrives. This is new state that flows from a command to a
    later callback, which CLAUDE.md "Applet Attributes" says the user decides.
  - A later tab of an input that already paid still meets the browser's limit on tabs a page's script opens.

## References

- [ADR-14](../adr/ADR-14-a-controller-controls-what-it-opened.md): P8, separate powers; P11 and P12, authority tied to
  the live binding; P15, a program's reach is always bounded; C1, show and ask effects need no grant
- [ADR-15](../adr/ADR-15-a-programs-operation-is-the-users.md) (proposed): a permitted action is not weakened,
  delayed, or hidden
- [ADR-11](../adr/ADR-11-deferred-applet-replies-never-hide-effects.md): a failure means nothing ran
- [ADR-13](../adr/ADR-13-outside-wires-stay-compatible-across-versions.md): C1, a change at version 0 lands in place
- [ADR-08](../adr/ADR-08-ui-responsiveness.md): the main thread never waits
- [ADR-18](../adr/ADR-18-unreadable-stored-data-is-kept-and-never-acted-on.md): stored data an older build cannot read
