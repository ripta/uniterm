# UTERM-086: A Program Can See Every Pane of Every Window, and the uniterm Command Lists Them

**Status:** draft
**Created:** 2026-12-22
**Updated:** 2026-12-22

## Dependencies

- UTERM-003, for the Janet host API, `list-panes`, `list-windows`, and the `uniterm` command
- UTERM-004, for the control model that decides which panes a program may address
- UTERM-021, for declared powers, their review, and the lint
- UTERM-048, for the one snapshot that holds everything the Pane Inspector shows
- UTERM-063, for the rule that every external version stays at 0
- UTERM-064, for place identities, `find-panes`, and `find-tabs`
- UTERM-069, for how a program that runs in no uniterm tab is admitted
- UTERM-071, for the stand-in windows and panes that hold saved state this build cannot read

## Impacts

- ADR-14 — P2 says a run never gains a pane or a window by position or a later user move. "How the listing squares
  with ADR-14 P2" asks whether ADR-14 gains a carve-out for a granted read. Only the user approves that.
- UTERM-004 (implemented) — "Trust follows the pane tree", the sentence "An outside caller never receives every
  window", and under "What anchors trust" the sentences "Scope checks apply to discovery and reads as well as
  mutations. Callers cannot list unrelated windows or pane metadata." "The gate is a new read-only power" lets a
  program that holds the power read panes it may not address. UTERM-004 is frozen, so each gets a "Superseded in
  part by UTERM-086" marker once this proposal is accepted.
- UTERM-071 (implemented) — its check "A stand-in window is absent from what a program can list", and its rule that
  a program sees a stand-in pane's type and an empty description, never the kept bytes. "Whether stand-in windows
  and panes are listed" asks which holds for a holder of the power.
- UTERM-048 (implemented) — "One snapshot, and scripts see a fixed subset" says a field the snapshot gains does not
  reach scripts without its own decision. "Everything the inspector shows is in scope" and "How each field is gated"
  are where those decisions are made. `list-panes` keeps its fixed subset.
- UTERM-064 (implemented) — "One error for 'not open' and 'not yours'". "What a caller without the power learns"
  keeps that rule for every caller that does not hold the power.
- UTERM-021 (implemented) — the set of powers a declaration may name grows by one.

## ADR Deviations

None recorded. Two open questions have a candidate that is a deviation listed here: "How the listing squares with
ADR-14 P2", and under "The shape of the call" the bound on the main thread's work that ADR-08 asks for.

## Summary

A program that holds a new read-only power can list every pane of every open window. Each pane comes with its tabs
and with the state the Pane Inspector shows the user. The listing marks the key window and gives control of nothing.
A new verb of the `uniterm` command prints the same listing as structured output, so a shell script can count the
panes of a window and the tabs of a pane, and read their state.

## Motivation

A user who scripts uniterm cannot ask what is open. Three things are missing:

- A true count. `list-panes` returns only the panes its caller may address: its own pane and the members of groups
  it owns, while they are remote-controlled (`WindowKit/WindowScripting.swift:528`,
  `WindowKit/MainWindowController+Control.swift:89`). A pane the user makes starts disconnected, and a caller whose
  own pane is disconnected and who owns no group is refused (`WindowKit/WindowScripting.swift:2119`). So a script
  in an ordinary pane gets a refusal, or a list that holds its own pane alone.
- Any window but its own. A program names its own window or the one it opened
  (`WindowKit/WindowScripting.swift:2080`). Nothing answers for the window the user is in, or for all windows.
- The state the user sees. The Pane Inspector reads one snapshot of a pane. Scripts get a fixed subset of it
  (`WindowKit/ListPanesProjection.swift:58`): the pane's identity, applet, control mode, owner, title, focus, tabs,
  and held directory, and each tab's identity, title, owner, and selection. The inspector also shows the driver
  kind, the control generation, the group owner, the group's saved controller, a pending adoption request, the saved
  control intent, and whether the pane is running something (`WindowKit/PaneInspection.swift:138`). It shows a row
  for each controller, with its standing, owner, name, program, package ID, and version digest. It shows the markers
  beside the badge, and the saved description with its type, version, payload, undo-only part, and verbatim bytes.
  It shows each applet's own sections for the pane and for each tab. It also shows the status segments, the running
  labels, unsaved work, the closed tab stamps, a controller's signing key, and each tab's details. None of these
  reaches a script. The panel's fields still change: UTERM-083 adds the saves under way.

A shell has less. The `uniterm` command has `run`, `lint`, `open`, `ask`, and `controller`, and no verb that
reads a pane (`ScriptRuntime/ScriptHelperMain.swift:82`). The only route is a Janet file that calls `list-panes`
and prints the reply, run with `uniterm run`, and it meets the same limits.

The limits are deliberate. UTERM-004 trusts a program with its own pane and the groups it owns, and ADR-14 lets only
the user widen that. UTERM-048 kept the inspector's fields from scripts because passing them all would silently widen
what an approved controller reads. UTERM-064 gives one error for a place that is not open and a place that is not the
caller's, so a program cannot probe what the user has open. This proposal does not remove those limits. It adds a
power that the user grants on purpose, and a listing that only a holder of that power may read.

The data is already gathered. One snapshot type holds every field the panel shows, and several are marked for the
inspector only (`WindowKit/PaneSnapshot.swift:39`).

## Design Decisions (Settled)

### One proposal covers the listing and the command verb

The scripting call and the `uniterm` verb are built under this proposal. The verb is the later milestones, and it
prints what the call returns. How a shell caller gets its authority is decided here, under "Who may hold the power
across windows".

**Decided by:** user, 2026-12-22

### The gate is a new read-only power

A program reads the listing only while it holds a new power that the user approves. The power lets a program read.
It gives no control of any pane, tab, or window, and no target for any other power. A program without it gets what
it gets today.

**Decided by:** user, 2026-12-22

### The listing covers every open window

The listing holds every open window and every pane in each, whoever opened them. It marks which window is key.

**Decided by:** user, 2026-12-22

### Everything the inspector shows is in scope

The listing may carry all the state the Pane Inspector shows: the pane's own state, the controller rows, the
markers, the saved description, and each applet's sections for the pane and its tabs. Each field reaches a program
only by its own decision, as UTERM-048 requires. "How each field is gated" makes those decisions.

**Decided by:** user, 2026-12-22

### The power is its own, and list-panes stays as it is

ADR-14 P8 says one granted power never silently grants another. P10 says a change in a permission's meaning cannot
increase an existing approval without the user's consent. So the listing is not part of `pane-control`, and no
approval a program already holds lets it read the listing. The power has its own name among the powers a declaration
may list (`ScriptWire/ScriptCallTable.swift:5`), and the user approves it by that name. `list-panes`,
`list-windows`, `find-panes`, and `find-tabs` keep their callers, their scope, and their exact field sets.

**Decided by:** new-proposal (ADR-14 P8 and P10), 2026-12-22

### The key-window mark reports, and never picks a target

UTERM-064 says uniterm never fills in a program's target from the user's focus or selection, and ADR-16 P3 says the
same. The listing reports which window is key, as `list-panes` already reports `:focused`. No call and no verb
takes "the key window" or "the focused pane" as a target, an alias, or a default. A program reads the listing, then
names a place by the identity the listing gave.

**Decided by:** new-proposal (UTERM-064 and ADR-16 P3), 2026-12-22

### The wire changes in place at version 0

The new call joins ScriptWire with no new version, as ADR-13 and UTERM-063 require. The deploy units are the app and
the programs that speak its wires: the `uniterm` command the app carries, an installed link to it, and controllers.

- A newer program against an older app, for the call: the older app cannot decode a call it does not know. It sends
  no refusal, records a protocol violation, and stops reading the connection (`ScriptHost/ScriptListener.swift:568`).
  The program loses its session, and nothing is read.
- A newer program against an older app, for the power: a declaration that names a power the app does not know is
  malformed as a whole, and the refusal names the power (`ControllerPackage/ControllerPermissionReader.swift:80`). A
  package that would use the listing only when it can still cannot start there.
- An older program against a newer app: it never sends the call, and nothing it does today changes.
- A remembered approval for the new power read by an older app: ADR-18 and UTERM-067 keep an entry the app cannot
  read and grant nothing on it.

**Decided by:** new-proposal (ADR-13 and UTERM-063), 2026-12-22

### The reply is bounded, and is built off the main thread

ADR-08 lets the main thread do only work whose duration uniterm bounds. A listing of every window, with
descriptions and applet sections, has no small known size. So what one reply carries is bounded, and the encoding
runs off the main thread. The call has no effect, so ADR-11 allows its reply to be deferred. Authority is checked
again when the deferred reply is delivered, as ADR-14 P11 requires.

The wire already bounds a reply. A reply's payload is at most 63 KiB, and a larger one fails whole
(`ScriptWire/ScriptProtocol.swift:117`, `ScriptHost/ScriptHost.swift:1373`). A string is at most 4,096 bytes
(`ScriptWire/ScriptValue.swift:40`). No pane has a cap on its tabs, so a session with a few hundred tabs fills one
reply before any inspector field. A bound that cuts the listing would break the count this proposal is for. So the
counts of windows, panes, and tabs are always complete, whatever else a reply leaves for a later read. "The shape of
the call" settles how the rest is read.

Reading the snapshots is main-thread work, and it is larger than the inspector's poll. The poll reads one pane and
the sections of its expanded tabs (`WindowKit/PaneSnapshot.swift:180`). The listing reads every pane of every
window, each pane's description, and every tab's sections, and several of those reads grow with a pane's tab count.
"The shape of the call" settles the bound on that work.

**Decided by:** new-proposal (ADR-08 with ADR-11 and ADR-14 P11), 2026-12-22

## Design Decisions (Open)

### How the listing squares with ADR-14 P2

P2 says "A run never gains a pane or a window by position, nesting, or a later user move." A power over every window
takes in panes and windows that come to be there after the grant. P3 lets the user widen a run's targets, and its
examples are both acts on one pane. No carve-out covers a read.

- Amend ADR-14 with a carve-out for reads. It would say that a read that changes nothing, under a power the user
  grants for reading, reaches the windows and panes the grant names, whenever they came to be there, and gives no
  control and no target for any other power. ADR-14 then stays the full statement of its rule. Only the user approves
  it.
- Record a deviation in this proposal, as "ADR-14 P2, no carve-out", with this proposal's own reason. ADR-14 does not
  change. Leaves undone: the next proposal that reads past a run's own places meets the same conflict.
- Read P3 as already covering it, since the user makes the grant. No text changes. Leaves undone: P2's last sentence
  has no exception, so the two principles then disagree on their face.

### Who may hold the power across windows

ADR-14 P14 says a controller whose identity cannot be established across windows cannot hold a grant across windows.
P13 limits a request that cannot identify its program to the scope of its terminal session. P9 rejects a shared
command or interpreter as proof of identity. A `uniterm` verb typed in a shell has no script identity. UTERM-069
admits a program in no uniterm tab as a controller with an external source.

- Declared, verified programs only. A script file or a controller package that declares the power may hold it across
  windows. A verb typed in a shell cannot hold the power, so it lists nothing unless it runs such a program. Leaves
  undone: a shell command cannot list any window, which is part of what the user asked for.
- Verified programs across windows, and a shell command by one-use consent. A verb typed in a shell asks the user
  each time, naming the session it came from. P15 names one-use consent as a bound. This reads P14 as a rule for
  standing grants. If P14 also covers a single consented read, this needs the same carve-out as the next candidate.
- A grant to a terminal session. The user grants the power to one session, and every command in it may list every
  window until the session ends or the user revokes it. Needs a carve-out from P14 for reads.

The same question covers a shell outside uniterm. Candidates there are the path UTERM-069 gives an external program,
one-use consent alone, or no listing at all for a caller with no window. `uniterm open` already works the second
way: it offers Allow Once alone outside a session, and a session grant inside one (`ScriptHost/ScriptOpen.swift:233`).

### Whether a holder in a disconnected pane may list

A pane the user makes starts disconnected, and `list-panes` refuses a caller whose own pane is disconnected and who
owns no group. The script in "Motivation" runs in such a pane. This question is about the caller's pane. "Whether
disconnected panes and restored windows are listed" is about the panes in the reply.

- The power is enough. A holder lists from any pane, whatever its control mode. If the approval can be remembered,
  it then works from a pane the user disconnected, which bears on ADR-14 P12.
- The caller's own pane must be remote-controlled, as for `list-panes`. Leaves undone: the user approves the power,
  and the script in an ordinary pane is still refused until the user also enables remote control there.
- The power is enough for an approval made in this run, and a remembered approval needs the pane enabled.

### What bounds the power

ADR-14 P15 says every power carries a bound on its targets, on how long or how often it acts, or on the user's
attention, and that a standing grant is not a bound. "Every open window" is no bound on targets.

- The grant ends with the run, and is never remembered.
- One-use consent for each listing.
- A remembered approval for a verified identity, with a budget on how often a program may list, in the table of
  "Budgets" in `docs/scripting.md`.
- A budget on how often a program may list, together with either lifetime above. A grant that ends with the run may
  not bound a long-lived controller that lists in a loop, since P15 says a standing grant is not a bound.

One-use consent has a cost in the prompt. The prompt for an operation offers "Allow for This Run" beside "Allow
Once" for every power today (`ScriptHost/ScriptConsent.swift:1037`), so one-use consent for this power removes that
button for it.

### Whether disconnected panes and restored windows are listed

ADR-14 P12 says a remembered permission does not override a user's disconnected pane, and that a restored window a
former run opened gives no later run any reach into it. UTERM-004 defines a disconnected pane as one other programs
cannot address through remote control.

- List them, with their control mode. Disconnection bars control, and the listing gives none. If the power can be
  remembered, this needs the read carve-out to cover P12 too.
- Leave them out. Leaves undone: the pane count is again not the window's true count, which is the first thing this
  proposal is for. This narrows "The listing covers every open window", which says every pane in each window.
- List them with their identity, applet type, and control mode only, and no title, directory, description, or
  section.

### Whether stand-in windows and panes are listed

UTERM-071 keeps a saved window this build cannot read as a stand-in window, held apart from the windows a program
can reach. Its check says "A stand-in window is absent from what a program can list". A stand-in pane shows a
program its type and an empty description, never the kept bytes. The inspector's section for a stand-in gives the
kind and the size of what it keeps.

- List a stand-in window, marked as a stand-in, with no content. The listing then matches the windows the user
  sees, as "The listing covers every open window" says. UTERM-071's check changes for a holder of the power.
- Leave stand-in windows out, as UTERM-071 says. Leaves undone: a user with one stand-in window sees two windows,
  and the listing reports one. This narrows "The listing covers every open window".
- For a stand-in pane inside a readable window: its type and an empty description, as today, or also the kind and
  size the inspector shows. The kept bytes never reach a program under either.

### What the key-window mark means

"The listing covers every open window" says the listing marks which window is key. `list-windows` reports `:key`
from the window's own key state (`WindowKit/WindowScripting.swift:250`). No main window is key while another app is
active, or while a uniterm panel such as Pending Requests is key. A verb run from another terminal app, or a call
that runs when the user clicks Allow Once in that panel, would then mark no window.

- Key now. The mark is the window's key state at the moment of the read, and may be on no window.
- Key most recently. The window set already tracks the main window that was key last
  (`WindowKit/WindowSet.swift:339`), and that answer holds while the app is in the background.
- Both, as two fields.

### How each field is gated

A description's payload, its undo-only part, its verbatim bytes, and an applet's sections can hold file paths, a
browser's addresses, REPL history, and the contents of a user's file. Other powers guard those today: the read scope
withholds titles and directories for files outside it (`WindowKit/ListPanesProjection.swift:14`), and the browser
powers guard a tab's address. Controller rows name other programs and their identities. ADR-14 P8 says one power
never silently grants another.

- Each field passes only when the caller also holds the power that guards it today. A program with the new power and
  no read scope gets counts, applet types, and control state, and no text from a user's file. This cannot stand
  alone. `browser-read` covers the browser tabs a controller opened, so no power guards the address of a tab the
  user opened, and letting `browser-read` unlock it would widen that power's meaning, which P10 forbids. No power
  guards a terminal's title or directory, REPL history, the running labels, or the undo-only part, which holds
  closed tabs and a browser's history.
- The new power's consent names each kind of content that no power guards, and an existing power still gates a field
  where one truly covers it, as the read scope covers a viewer's file.
- The new power's consent text names every kind of content it hands over, and the power then covers them all. One
  approval, and the widest disclosure.
- Two levels of the power: one for structure and control state, and one that adds content. The user approves each
  by name.

The decision is made per field, and the proposal lists each field with its answer before it is accepted. The list is
taken from the code, from the snapshot's fields and the panel's builder, and not from the prose in "Motivation". A
field with no answer does not ship.

The fields `list-panes` gives today need an answer too, for a pane the caller may not address. The read scope
withholds a title and a directory only for the viewers, whose panes name a user's file
(`SourceAccess/ReadScope.swift:208`). For a browser or a terminal it withholds nothing. So a listing of every pane
with today's fields would hand a holder the title of every browser tab and every terminal's title and directory.

### What a caller without the power learns

UTERM-064 gives one error for a place that is not open and a place outside the caller's reach.

- The rule stays whole for every caller without the power. A holder reads the listing, and its later commands on a
  listed place it may not address still get the one error. The listing is the only thing that tells it apart.
- A holder also gets a distinct error for a place it can see and may not address. Leaves undone: nothing, but it
  changes UTERM-064's rule for holders, which needs a marker there.

### The shape of the call

- A new call, apart from `list-panes`. Candidates for what it returns: one reply with every window, a list of
  windows and a second call for one window's panes, or a read in parts. One reply cannot carry the content fields
  past the wire's 63 KiB, and a call for one window overflows for one pane with many tabs. A read in parts is either
  pages, or a result handle read in chunks as `read-capture` reads a capture.
- Whether the parts of one read come from one moment or from several, and what a caller is told when a pane changed
  between them.
- Whether a caller can ask for less, such as counts only, or name the fields it wants, so a count never pays for
  descriptions.
- The caps: on each text field, on a description's payload, and what a reply says when a cap cut a field. A string
  is 4,096 bytes at most on the wire today.
- The bound on the main thread's work. Candidates: one window or one part per turn of the main thread, with a
  measured limit, or a deviation from ADR-08 listed under "ADR Deviations", as UTERM-053 listed one for costs that
  grow with the tab count.
- How a program learns that the app has the call. See "The wire changes in place at version 0" for what an older app
  does with it.
- A snapshot only, or also a way to wait for a change. A wait is a standing read, and "What bounds the power" then
  has to bound it too.
- Whether the exec driver wire gets the same query. It lands in place at version 0 as well.

### The command verb

- Its name, and whether one verb or several cover windows, panes, and tabs.
- Whether it takes the `find-panes` query keys as flags.
- The output: JSON alone, or JSON and a table for a person. Diagnostics go to stderr.
- Its exit statuses, beside the ones `uniterm open` and `uniterm ask` use.
- Whether its output is an external version, which UTERM-063 would hold at 0.
- What it lists when no window is named. "The key-window mark reports, and never picks a target" rules out the key
  window. Candidates are every window, or the window of the session it runs in.

## Risks

- **An approved program learns everything the user has open.** That is what the power is for, and it is also what
  UTERM-064's one-error rule was written to prevent. Likelihood: certain for a holder, impact: medium. Mitigation:
  the power is separate, named in the approval, and never implied by another. A program without it learns nothing
  new, and a test pins that.
- **A field hands over content another power guards.** A description's payload can hold a file's contents or a
  page's address. Likelihood: medium, impact: high. Mitigation: no field ships without its own decision under "How
  each field is gated", and a test pins the exact field set of the listing, as one pins `list-panes` today.
- **ADR-14 is not amended.** The listing then rests on a deviation, or cannot cover panes that arrive after the
  grant. Likelihood: low, impact: medium. Mitigation: "How the listing squares with ADR-14 P2" is settled before
  acceptance, and it keeps a candidate that changes no ADR.
- **The verb is far less useful from a shell than the call is from a script.** A typed command has no verified
  identity, so "Who may hold the power across windows" may leave it its own window alone, or a prompt on every use.
  Likelihood: medium, impact: medium. Mitigation: that question is settled before M4 is scheduled, and its options
  say what a shell cannot do under each.
- **The field names become a contract.** Controllers and shell scripts will depend on them, and JSON printed by a
  command is read by programs uniterm does not build. Likelihood: high, impact: medium. Mitigation: every external
  version stays at 0, so a breaking change lands in place. An older program's message is refused, never
  reinterpreted.
- **A large session stalls the main thread or floods the reply.** Many windows, each with a browser pane whose
  description has no cap of its own. Likelihood: medium, impact: medium. Mitigation: the caps and the encoding off
  the main thread, and M2 measures the listing against a large session.
- **The inspector's fields keep growing.** Each new field in the panel is one more thing the listing could hand
  over. Likelihood: high, impact: medium. Mitigation: a field reaches the listing only by its own decision, and the
  test that pins the exact field set fails when the snapshot gains one.
- **A program that uses the call loses its session on an older app.** The older app drops the connection without a
  refusal. Likelihood: low while the command ships inside the app, impact: medium. Accepted for now: every external
  version is 0, and "The shape of the call" asks how a program learns that the app has the call.
- **A listing is stale when it is used.** A pane can close between the listing and the next command. Likelihood:
  high, impact: low. Accepted: an identity names the same place until it closes and is never given to another
  place, so a stale one fails and never lands elsewhere.

## Milestones

### M1: The power, and its approval

**Status:** NOT STARTED

- A script file and a controller package can declare the power by name, and the lint knows it
- The review and the approval show the power by one name everywhere uniterm shows it, and say what it lets the
  program read
- A program that holds every other power and not this one is refused the listing by name
- Holding the power changes no reply of `list-panes`, `list-windows`, `find-panes`, or `find-tabs`
- Revoking the approval ends the power in every window
- An older build that reads a store with an approval for the power keeps the entry and grants nothing on it
- The power's bound is the one "What bounds the power" settles, and a test pins it

### M2: The listing covers every window and every pane

**Status:** NOT STARTED

- A holder gets every open window, each with every pane and each pane's tabs, with their identities, applet types,
  and the fields "How each field is gated" allows without a further gate
- No title, directory, or other text of a pane the caller may not address is in the listing until its field has an
  answer under "How each field is gated"
- The count of panes in a window's listing equals the number of panes the window holds, including panes the user
  made, panes of other programs, and panes a zoom hides
- The counts of windows, panes, and tabs are complete in a session too large for one reply
- A holder whose own pane is disconnected lists, or is refused, as "Whether a holder in a disconnected pane may list"
  settles
- Stand-in windows and panes appear, or do not, as "Whether stand-in windows and panes are listed" settles, and the
  kept bytes never reach a program
- The key-window mark means what "What the key-window mark means" settles, and a test pins it while another app is
  active
- The listing marks the key window, and no call or alias takes the key window as a target
- Every listed window, pane, and tab carries an identity that the caller's later calls can name
- A command on a listed place the caller may not address is refused as "What a caller without the power learns"
  settles
- Disconnected panes and restored windows appear, or do not, as "Whether disconnected panes and restored windows
  are listed" settles
- Reading a restored or inert pane starts nothing and sends no lifecycle event
- A grant revoked while a reply is being built delivers no reply, and one revoked between two parts of a read
  delivers no later part
- Under one-use consent, one answer covers every part of one listing, as it covers a capture and its reads
- The time the listing holds the main thread in one turn stays within the bound "The shape of the call" settles,
  measured against a session of many windows and a pane with thousands of tabs. The number is recorded in the As
  built block
- A field past its cap says that it was cut

### M3: The inspector's state reaches the listing

**Status:** NOT STARTED

- Each field "How each field is gated" allows is in the listing, under the gate that decision names
- A test pins the exact field set of a window record, a pane record, and a tab record
- A field of a pane whose file lies outside the caller's read scope is withheld as titles and directories are
  today
- A description's payload, its verbatim bytes, and an applet's sections are capped, and encoded off the main thread
- Every listed tab carries its sections, not only the selected tab
- Each tab's markers have their own answer under "How each field is gated", apart from the pane's markers
- A description the wire cannot carry, such as one nested too deep or with a key the wire refuses, does not fail the
  listing. Its pane says the payload was withheld, and every other pane is still listed
- Text a program may have set is cleaned and bounded on the way out, as `list-panes` does for titles
- `docs/scripting.md` names every field and its gate

### M4: The uniterm command lists panes and tabs

**Status:** NOT STARTED

- The verb prints the listing as structured output that a shell pipeline can read, and diagnostics go to stderr
- A shell script can print the number of panes in a window and the number of tabs in a pane
- The verb goes through the same gate as the Janet call, from a shell in a uniterm tab and from one outside uniterm
- A shell command gets the power by the path "Who may hold the power across windows" settles. That path's prompt or
  session grant is built here, with its revocation
- The verb works from a shell outside uniterm while no uniterm pane of the caller's is open, or is refused there by
  name, as that question settles
- A caller that may not read the listing gets a refusal that names the power, and its own exit status
- With no window named, the verb lists what "The command verb" settles, and never the key window
- `uniterm --help` names the verb, and `docs/scripting.md` documents its output and exit statuses

### M5: The user's checks

**Status:** NOT STARTED

- The user reads the approval for the power and confirms it says plainly what the program will see
- The user runs the verb in a session with several windows and confirms the counts and the state match the Pane
  Inspector

## Decision Log

- 2026-12-22: Drafted from two ideas captured the same day in `spec/ideas.md`, "CLI: list and query panes and tabs"
  and "Scripting: see every pane of a window". The user chose one proposal for both, a new read-only power as the
  gate, every open window as the reach, and everything the inspector shows as the scope.
- 2026-12-22: Four decisions follow from accepted ADRs and implemented proposals, and were settled in the draft: the
  power is its own, the key-window mark never picks a target, the wire changes in place at version 0, and the reply
  is bounded and built off the main thread. (new-proposal)
- 2026-12-22: The critique's full pass corrected the draft. The skew analysis said an older app refuses an unknown
  call by name. It drops the connection instead, and an unknown power makes a whole declaration malformed. "The
  reply is bounded" said the main thread reads as the inspector's poll does, and that a reply past its cap is cut.
  The listing reads far more than the poll, and a cut listing would break the count, so the counts are now always
  complete and the bound on the main thread's work is an open question. The pass added three open questions: a
  holder in a disconnected pane, stand-in windows and panes, and what the key-window mark means. It added options to
  four others, the UTERM-071 dependency, a second UTERM-004 impact, two risks, and checks to M2, M3, and M4. M2 no
  longer ships a title or a directory before its field has an answer. It changed no decision of the user's.
  (new-proposal)
- 2026-12-22: The critique's re-check confirmed each change and found no defect in the design. It added four checks:
  one answer under one-use consent covers every part of a listing, a revoked grant delivers no later part, each
  tab's markers get their own answer, and a description the wire cannot carry does not fail the listing. Two
  candidates that leave panes or windows out now say they narrow the user's decision. Converged in two passes.
  (new-proposal)
- 2026-12-22: ADR candidate (cuts across the system): a read the user grants reaches places a run did not open, and
  gives no control. Undecided. It is the amendment "How the listing squares with ADR-14 P2" asks about.

## References

- ADR-14: a controller controls what it opened, within authenticated identity and explicit scope. P2, P3, P8, P10,
  P11, P12, P13, P14, and P15 bear on this proposal
- ADR-16 (proposed): a command acts on the place its requester names, never on the user's focus
- ADR-08: work on the main thread is bounded
- ADR-11: a deferred reply never hides an effect
- ADR-13: outside wires stay compatible, and a wire at version 0 changes in place
- ADR-18 (proposed): stored data a build cannot read is kept and never acted on
- UTERM-004: "Trust follows the pane tree"
- UTERM-048: "One snapshot, and scripts see a fixed subset"
- UTERM-064: "One error for 'not open' and 'not yours'"
- `spec/ideas.md`: "Automations scriptable from Bash" and "Scripting: ask a pane or tab what it shows"
