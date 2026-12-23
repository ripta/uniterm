# UTERM-086: A Program Can See Every Pane of Every Window, and the uniterm Command Lists Them

**Status:** accepted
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
- UTERM-028, for the exec wire that exec drivers speak

## Impacts

- ADR-14 — gained carve-out C3 for reads, which relaxes P2, P12, P13, and P14. See "ADR-14 gains a carve-out for
  reads".
- UTERM-004 (implemented) — "Trust follows the pane tree", the sentence "An outside caller never receives every
  window", and under "What anchors trust" the sentences "Scope checks apply to discovery and reads as well as
  mutations. Callers cannot list unrelated windows or pane metadata." "A uniterm terminal reads without asking, and a
  program declares a power" lets a reader see panes it may not address. UTERM-004 is frozen, so each gets a
  "Superseded in part by UTERM-086" marker once this proposal is accepted.
- UTERM-071 (implemented) — its check "A stand-in window is absent from what a program can list", and its rule that a
  program sees a stand-in pane's type and an empty description. "Stand-ins are listed, with their kind and size"
  changes both for the new listing. The kept bytes still never reach a program. UTERM-071 is frozen, so each gets a
  marker once this proposal is accepted.
- UTERM-048 (implemented) — "One snapshot, and scripts see a fixed subset" says a field the snapshot gains does not
  reach scripts without its own decision. "Everything the inspector shows is in scope" and "Which level carries each
  field" are where those decisions are made. `list-panes` keeps its fixed subset.
- UTERM-064 (implemented) — "One error for 'not open' and 'not yours'". "A reader gets a distinct error for a place it
  may not address" changes that rule for a caller that can read the listing. UTERM-064 is frozen, so it gets a marker
  once this proposal is accepted.
- UTERM-021 (implemented) — the set of powers a declaration may name grows by the two levels of the new power.
- UTERM-028 (implemented) — the exec wire gains the query. See "Exec drivers get the query too".

## ADR Deviations

None.

## Summary

A new listing holds every pane of every open window. Each pane comes with its tabs and with the state the Pane
Inspector shows the user. The listing marks the key window and gives control of nothing. A new verb of the `uniterm`
command prints it as structured output, so a shell script can count the panes of a window and the tabs of a pane,
and read their state. Typed in a uniterm terminal, the verb asks nothing. A script or a controller package declares
a new read-only power to read the listing.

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
caller's, so a program cannot probe what the user has open. This proposal keeps those limits for control, and for
every call that exists today. It adds a listing that gives no control. The user's own terminal session reads it
freely, and a program reads it under a power the user grants on purpose.

The data is already gathered. One snapshot type holds every field the panel shows, and several are marked for the
inspector only (`WindowKit/PaneSnapshot.swift:39`).

## Design Decisions (Settled)

### One proposal covers the listing and the command verb

The scripting call and the `uniterm` verb are built under this proposal. The verb is the later milestones, and it
prints what the call returns. How a shell caller gets its authority is decided here, under "A uniterm terminal
reads without asking, and a program declares a power".

**Decided by:** user, 2026-12-22

### A uniterm terminal reads without asking, and a program declares a power

Who may read the listing depends on what the caller is.

- A `uniterm` command run in a terminal session inside uniterm reads with no prompt and no grant. The shell already
  runs as the user, in a pane the user made. A session inside tmux or screen, in a uniterm terminal, counts as inside.
- Code run in a REPL pane reads the same way, whether the user typed it or the REPL loaded it from a file. The app
  cannot tell the two apart.
- A script file or a controller package reads only while it holds a new power that it declares. The user approves the
  power in the review the program already gets. That holds wherever the program was started, from inside uniterm or
  from outside. No new kind of prompt is added.
- A bare `uniterm list` typed outside uniterm declares nothing. It asks the user on each call and keeps no grant, as
  `uniterm open` does there (`ScriptHost/ScriptOpen.swift:233`).

The read gives no control of any pane, tab, or window, and no target for any other power. A caller that may not read
gets what it gets today.

**Decided by:** user, 2026-12-22

### ADR-14 gains a carve-out for reads

ADR-14 P2 says a run never gains a pane or a window by position, nesting, or a later user move. P12 keeps a remembered
permission out of a pane the user disconnected. P13 and P14 limit a caller whose program cannot be identified. The
listing reads past each of these, so ADR-14 is amended. It is not deviated from here.

The carve-out covers a read that changes nothing. Such a read reaches every open window and pane, whenever they came
to be there, and gives no control and no target for any other power. A command in a uniterm terminal session makes
that read without a grant. The carve-out is C3 in ADR-14.

**Decided by:** user, 2026-12-22

### A program's grant lasts as its other powers do, and a rate budget bounds it

ADR-14 P15 says every power carries a bound. A budget caps how often a program may list, in the table of "Budgets" in
`docs/scripting.md`. The budget is what bounds a controller that never exits.

The grant itself lasts as the program's other powers do. A script approved for a run holds it for that run. A
controller the user trusted keeps it with the rest of its approval, so it runs unattended. A new version that adds the
power asks once, as it does for any new power.

**Decided by:** user, 2026-12-22

### Two levels of the power, and existing powers still gate

The power has two levels. The first gives structure, counts, and control state. The second adds content, and its
approval names each kind of content that no other power guards today. Where an existing power truly covers a field, as
the read scope covers a viewer's file, that power still gates the field. A program that only counts never receives a
title.

**Decided by:** user, 2026-12-22

### A caller in a disconnected pane may list

A pane the user makes starts disconnected, and `list-panes` refuses a caller there that owns no group. The new listing
does not. A reader lists from any pane, whatever its control mode.

**Decided by:** user, 2026-12-22

### The listing covers every open window

The listing holds every open window and every pane in each, whoever opened them. It marks which window is key.

**Decided by:** user, 2026-12-22

### Disconnected panes and restored windows are listed in full

A pane the user disconnected, and a window restored from a former run, are in the listing with their control mode and
the same fields as any other pane. Disconnection bars control, and the listing gives none.

**Decided by:** user, 2026-12-22

### Stand-ins are listed, with their kind and size

A stand-in window and a stand-in pane are in the listing, marked as stand-ins. Each carries the kind and the size of
what it keeps, as the inspector shows them. The kept bytes never reach a program.

**Decided by:** user, 2026-12-22

### The key-window mark is two fields

No main window is key while another app is active, or while a uniterm panel is key. So the listing carries two fields.
One says which window is key at the moment of the read, and may be on no window. The other says which main window was
key most recently (`WindowKit/WindowSet.swift:348`), which holds while uniterm is in the background.

**Decided by:** user, 2026-12-22

### Everything the inspector shows is in scope

The listing may carry all the state the Pane Inspector shows: the pane's own state, the controller rows, the markers,
the saved description, and each applet's sections for the pane and its tabs. Each field reaches a program only by its
own decision, as UTERM-048 requires. "Which level carries each field" makes those decisions.

**Decided by:** user, 2026-12-22

### A uniterm terminal reads everything the listing holds

A command in a uniterm terminal session reads the whole listing, the content level included. That takes in a browser
tab's address, the closed-tab and browser history, and a saved description. One command answers every question the
inspector can. Any program run in that session can read the same.

**Decided by:** user, 2026-12-22

### A reader gets a distinct error for a place it may not address

UTERM-064 gives one error for a place that is not open and a place outside the caller's reach. A caller that can read
the listing already knows which places are open. So its command on a listed place it may not address gets an error
that says the place is not the caller's. A caller that cannot read the listing keeps the one error.

**Decided by:** user, 2026-12-22

### The verb lists every window by default, as a table or as JSON

With no window named, the verb lists every window. Each window says whether it is key and whether it is the one the
command runs in, so a script can filter. The verb prints a table for a person, and JSON with a flag. Both carry the
same data.

**Decided by:** user, 2026-12-22

### The verb is uniterm list

One verb, `uniterm list`, prints windows, their panes, and their tabs as a tree. The name matches `list-panes` and
`list-windows`. Flags narrow it to one window or one pane.

**Decided by:** user, 2026-12-22

### The REPL pane reads as a terminal does

Code run in a REPL pane reads the listing with no prompt, as a command in a terminal session does. That covers a file
the REPL loads.

**Decided by:** user, 2026-12-22

### One rate limit covers every reader

The rate budget covers a command in a uniterm terminal and input in a REPL pane, as well as a program that holds the
power. Each listing does work on the main thread, so a tight loop could slow the app. A listing past the limit fails
with a message that says so. The limit comes from a measurement in the build.

**Decided by:** user, 2026-12-22

### The listing is gathered window by window

The app gathers one window in each turn of the main thread, and the caller reads the result in parts. A window's
structure and counts are read in one turn and are exact. The heavy content of a very large window is read over several
turns, and nothing is dropped. The result says when a window changed during the read. ADR-08 holds with no deviation.

**Decided by:** user, 2026-12-22

### Structure by default, and content on request

A caller that does not say gets the light listing: windows, panes, tabs, types, and state, with titles and directories
where the caller may read them. A flag on the verb, and a matching option on the call, adds the heavy content: saved
descriptions, history, and the inspector's sections. A count stays fast and small. A program that holds the structure
level alone gets no title under either.

**Decided by:** user, 2026-12-22

### No caller sees the parts of a large result

A large result crosses the wire in chunks from a result handle, as `read-capture` reads a capture. `uniterm list` and
the scripting call read every chunk and hand back one whole listing. No user and no script author handles a chunk.

**Decided by:** user, 2026-12-22

### Exec drivers get the query too

The exec wire gains the same query, with its two levels and its limits. The wire changes in place at version 0.

**Decided by:** user, 2026-12-22

### An exec driver gets the read as it gets its other powers

A driver's declared power is a limit and not a grant, and the driver asks at the time of use
(`docs/scripting.md:438`). The read follows that rule. A driver package lists the power in its permissions, and the
driver asks on first use, for that run. A bare executable driver has no declaration, and asks on first use. A driver
reads a large result in chunks, as it reads a capture.

**Decided by:** user, 2026-12-22

### The mechanics of the call and the verb

- Text past its cap is cut, and the listing marks it as cut.
- The verb's flags name a window, name a pane, and choose JSON. Each has a long form and a short form.
- The verb's exit statuses follow `uniterm open`, with one more for a refused read.
- A command is in a uniterm terminal when it passes the test `uniterm open` uses for a caller inside a session
  (`openSession`, `ScriptHost/ScriptOpen.swift:176`).
- The app's hello does not change. A program built apart from the app that calls the listing on an older app loses its
  connection, which version 0 allows. `uniterm list` ships with the app and never meets an older one.
- The JSON output is an external version, and stays at 0.

**Decided by:** user, 2026-12-22

### Which level carries each field

The structure level carries state that holds no text a page, a file, or a program wrote. The content level carries the
rest. The read scope still withholds a viewer's file outside it, as it does for `list-panes`.

- Structure: the identities, the applet type, focus, the control mode, the owner kind, the group owner, the number of
  controllers, the saved control intent, whether an adoption request is pending, whether the pane is running
  something, whether it has unsaved work, the tab list with its selection and owners, the stand-in marks, and the two
  key-window fields. It carries no title and no directory. A title is display text, and a program selects a place by
  its identity.
- Content: the title of a pane and of each tab, the directory, the controller rows with each controller's name,
  program, package ID, version digest, and signing key, the status segments, the running labels, the details of
  unsaved work and of saves under way, the closed tab stamps, the markers of the pane and of each tab, the saved
  description, and the applet's sections for the pane and for every tab.

**Decided by:** user, 2026-12-22

### The listing is a snapshot, and waiting for a change is out of scope

The listing answers what is open at the moment of the read. No call waits for a pane or a tab to open or close. No
program has a use for one today.

**Decided by:** user, 2026-12-22

### The caps and the limits are set by measurement

The cap on each text field and on a description's payload, and the limit on one turn of the main thread, are deferred
to M2, which measures them against a large session. A string is 4,096 bytes at most on the wire today.

**Revisit:** when M2 measures the listing against a session of many windows and a pane with thousands of tabs

**Decided by:** user, 2026-12-22

### How a session inside tmux is recognised is found in M4

The test `uniterm open` uses follows process ancestry, and tmux and screen break that chain. The way to recognise such
a session is deferred to the first step of M4. If no way is sound, the question returns to the user.

**Revisit:** when M4 starts, at its first step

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
the programs that speak its wires: the `uniterm` command the app carries, an installed link to it, controllers, and
exec drivers.

- A newer program against an older app, for the call: the older app cannot decode a call it does not know. It sends
  no refusal, records a protocol violation, and stops reading the connection (`ScriptHost/ScriptListener.swift:568`).
  The program loses its session, and nothing is read.
- A newer program against an older app, for the power: a declaration that names a power the app does not know is
  malformed as a whole, and the refusal names the power (`ControllerPackage/ControllerPermissionReader.swift:80`). A
  package that would use the listing only when it can still cannot start there.
- An older program against a newer app: it never sends the call, and nothing it does today changes.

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
counts of windows, panes, and tabs are always complete, whatever else a reply leaves for a later read. "No
caller sees the parts of a large result" says how the rest is read.

Reading the snapshots is main-thread work, and it is larger than the inspector's poll. The poll reads one pane and
the sections of its expanded tabs (`WindowKit/PaneSnapshot.swift:180`). The listing reads every pane of every
window, each pane's description, and every tab's sections, and several of those reads grow with a pane's tab count.
"The listing is gathered window by window" bounds that work.

**Decided by:** new-proposal (ADR-08 with ADR-11 and ADR-14 P11), 2026-12-22

## Design Decisions (Open)

None.

## Risks

- **A reader learns everything the user has open.** That is what the listing is for, and it is also what UTERM-064's
  one-error rule was written to prevent. Likelihood: high, impact: medium. Mitigation: the power is
  separate, named in the approval, and never implied by another, and its structure level carries no content. A program
  outside a uniterm terminal that holds neither level learns nothing new, and a test pins that.
- **Any program run in a uniterm terminal reads the listing without asking.** The read is given to the session, and a
  session cannot tell the command the user typed from one a program ran. A script can also run the command to read
  what its own declaration does not name. Likelihood: high, impact: medium. Accepted by the user: the shell already
  runs as the user. It reads everything, under "A uniterm terminal reads everything the listing holds".
- **A field hands over content another power guards.** A description's payload can hold a file's contents or a page's
  address. Likelihood: medium, impact: high. Mitigation: no field ships without its own decision under "How each field
  is gated", and a test pins the exact field set of the listing, as one pins `list-panes` today.
- **The ADR-14 carve-out is worded wider than a read needs.** A loose text could let a later proposal reach panes for
  more than reading. Likelihood: low, impact: high. Mitigation: the carve-out covers only a read that changes nothing
  and gives no target, and the user approved its text.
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
  refusal. Likelihood: low while the command ships inside the app, impact: medium. Accepted by the user: every
  external version is 0, and announcing the call in the hello would break every native controller already built.
- **A listing is stale when it is used.** A pane can close between the listing and the next command. Likelihood:
  high, impact: low. Accepted: an identity names the same place until it closes and is never given to another
  place, so a stale one fails and never lands elsewhere.

## Milestones

### M1: The power, and its approval

**Status:** NOT STARTED

- A script file and a controller package can declare each level of the power by name, and the lint knows both
- The review and the approval show each level by one name everywhere uniterm shows it, and say what it lets the
  program read. The content level names each kind of content that no other power guards
- A program that holds every other power and neither level is refused the listing by name
- A program that holds the structure level alone receives no content field
- Holding the power changes no reply of `list-panes`, `list-windows`, `find-panes`, or `find-tabs`
- A script holds the grant for its run. A trusted controller keeps it with its other powers, and a new version that
  adds it asks once
- A script or a package started from outside uniterm that declares the power is reviewed as any declared program is,
  and then lists without asking again
- Revoking the approval ends the power in every window
- A listing past the rate budget is refused by name, the budget is in the table of "Budgets" in `docs/scripting.md`,
  and a test pins it

### M2: The listing covers every window and every pane

**Status:** NOT STARTED

- A reader gets every open window, each with every pane and each pane's tabs, with their identities, applet types, and
  the fields "Which level carries each field" puts in the structure level
- A listing at the structure level holds no title, no directory, and no other text a page, a file, or a program wrote
- The count of panes in a window's listing equals the number of panes the window holds, including panes the user made,
  panes of other programs, and panes a zoom hides
- The counts of windows, panes, and tabs are complete in a session too large for one reply
- A reader whose own pane is disconnected lists
- A stand-in window and a stand-in pane are listed, marked, with their kind and size, and the kept bytes never reach a
  program
- One field marks the window that is key now, and another the main window that was key most recently. A test pins both
  while another app is active
- No call or alias takes the key window as a target
- Every listed window, pane, and tab carries an identity that the caller's later calls can name
- A reader's command on a listed place it may not address gets the error that says the place is not the caller's, and
  a caller that cannot read the listing still gets the one error
- A disconnected pane and a restored window are listed with their control mode and the same fields as any other pane
- Reading a restored or inert pane starts nothing and sends no lifecycle event
- A grant revoked while a reply is being built delivers no reply, and one revoked between two parts of a read delivers
  no later part
- The app gathers one window in each turn of the main thread, and the result says when a window changed during the
  read
- A window's structure and counts come from one turn, and the heavy content of a very large window comes over several,
  with nothing dropped
- The time one turn holds the main thread stays within the measured limit, against a session of many windows and a
  pane with thousands of tabs. The number is recorded in the As built block
- A field past its cap says that it was cut

### M3: The inspector's state reaches the listing

**Status:** NOT STARTED

- Each field "Which level carries each field" allows is in the listing, at the level and under the gate that decision
  names
- A test pins the exact field set of a window record, a pane record, and a tab record, at each level
- A field of a pane whose file lies outside the caller's read scope is withheld as titles and directories are today
- A description's payload, its verbatim bytes, and an applet's sections are capped, and encoded off the main thread
- Every listed tab carries its sections, not only the selected tab
- Each tab's markers have their own answer under "Which level carries each field", apart from the pane's markers
- A description the wire cannot carry, such as one nested too deep or with a key the wire refuses, does not fail the
  listing. Its pane says the payload was withheld, and every other pane is still listed
- Text a program may have set is cleaned and bounded on the way out, as `list-panes` does for titles
- `docs/scripting.md` names every field, its level, and its gate
- The scripting call returns one whole listing, and its level option defaults to the light listing

### M4: The uniterm command lists panes and tabs

**Status:** NOT STARTED

- The verb's JSON is structured output that a shell pipeline can read, and diagnostics go to stderr
- A shell script can print the number of panes in a window and the number of tabs in a pane
- The first step finds a sound way to recognise a session inside tmux or screen in a uniterm terminal. If there is
  none, the work stops and the question goes to the user
- Typed in a uniterm terminal, `uniterm list` reads with no prompt and no grant, from a disconnected pane too, and
  from tmux inside one
- Code run in a REPL pane reads the same way, typed or loaded from a file
- A listing past the rate limit fails with a message that says so, in a terminal and in a REPL pane too
- There, with the content flag, it prints every field of the listing
- A bare `uniterm list` from a shell outside uniterm asks the user on each call and keeps no grant. One answer covers
  every part of one listing, as it covers a capture and its reads
- The verb works from outside uniterm while no uniterm pane of the caller's is open
- A caller that is refused gets a refusal that says why, and its own exit status
- With no window named, the verb lists every window, and each says whether it is key and whether the command runs in
  it
- The verb prints a table by default and JSON with a flag, and both carry the same data
- With no flag the verb prints the light listing, titles and directories included in a uniterm terminal, and a flag
  adds the heavy content
- The window flag and the pane flag narrow the output to that place
- Each flag has a long form and a short form
- A session too large for one reply prints as one whole listing, and the user sees no chunk
- `uniterm --help` names the verb, and `docs/scripting.md` documents its output and exit statuses

### M5: Exec drivers get the query

**Status:** NOT STARTED

- A driver package may list the power among its permissions, and a driver whose package did not list it is refused
  with no prompt
- A driver asks on first use, through the prompt its other powers use, and the answer lasts for that run
- A bare executable driver asks on first use
- The rate limit and the caps hold on the exec wire as they do for a script
- A driver reads a large listing in chunks, as it reads a capture, and a revoked grant delivers no later chunk
- `docs/scripting.md` documents the query under "Exec Drivers"

### M6: The user's checks

**Status:** NOT STARTED

- The user reads the approval for each level of the power and confirms it says plainly what the program will see
- The user runs `uniterm list` in a uniterm terminal with several windows open, and confirms that it does not ask and
  that the counts and the state match the Pane Inspector
- The user runs the verb from another terminal app and confirms that it asks once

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
- 2026-12-22: ADR candidate (cuts across the system): a read that changes nothing reaches places a run did not open,
  and gives no control. Decided: it amends ADR-14 as a carve-out, and is not a new ADR. See "ADR-14 gains a carve-out
  for reads".
- 2026-12-22: The gate changed. A `uniterm` command in a uniterm terminal session reads with no prompt, a script or a
  controller package declares the power, and a caller outside uniterm asks on each call. Asking the user before a
  listing of their own windows from their own shell had no purpose. "The gate is a new read-only power" became "A
  uniterm terminal reads without asking, and a program declares a power".
- 2026-12-22: Seven more decisions settled: ADR-14 gains a carve-out for reads, a program's grant ends with its run
  under a rate budget, the power has two levels and existing powers still gate, a caller in a disconnected pane may
  list, disconnected panes and restored windows are listed in full, stand-ins are listed with their kind and size, and
  the key-window mark is two fields. One open question was added, on what a command typed in a uniterm terminal reads.
  The milestones, risks, and impacts follow these decisions.
- 2026-12-22: Four more decisions settled: a command in a uniterm terminal reads everything the listing holds, a
  reader gets a distinct error for a place it may not address, and the verb lists every window by default, as a table
  or as JSON with a flag.
- 2026-12-22: Four more decisions settled: the verb is `uniterm list`, the REPL pane reads as a terminal does, one
  rate limit covers every reader, and the listing is gathered window by window. No candidate that deviates from ADR-08
  remains.
- 2026-12-22: Structure is the default and content comes on request. No caller sees the parts of a large result: the
  verb and the scripting call hand back one whole listing. The mechanics of the call and the verb are settled, with a
  short form for every flag.
- 2026-12-22: Exec drivers get the query on the exec wire, as a new milestone. (addition)
- 2026-12-22: Each field has its level. The structure level carries state with no text a page, a file, or a program
  wrote, and the content level carries the rest, the controller rows included. Whether the structure level carries
  titles and directories stays open.
- 2026-12-22: Waiting for a change is out of scope. The listing is a snapshot, and no program has a use for a wait.
- 2026-12-22: The structure level carries no title and no directory. A title is display text, and a program selects a
  place by its identity, so both are content. The proposed text of the ADR-14 carve-out is recorded under its
  decision, for the user's approval.
- 2026-12-22: ADR-14 gained carve-out C3, with the wording the user approved.
- 2026-12-22: A critique of the settled design corrected two citations, the risk likelihoods, and the wording of the
  default listing, which named titles in the structure level. It added UTERM-028 to Impacts, exec drivers to the
  deploy units, and three checks. Seven of its findings need the user and are not yet answered. (new-proposal)
- 2026-12-22: Six findings of the critique are settled. Code a REPL loads reads as typed input does, since the app
  cannot tell them apart. A trusted controller keeps the power with its other powers, which replaces "never
  remembered". A declared program started outside uniterm is granted as any other, and only a bare command there asks
  each time. A session in tmux inside uniterm counts as inside, and M4 first finds how. The hello does not announce
  the call. A very large window's content is read over several turns. ADR-14 C3 was reworded to match, with the user's
  approval.
- 2026-12-22: An exec driver gets the read by the rule its other powers follow: a package's declaration is a limit,
  and the driver asks on first use.
- 2026-12-22: Two questions are deferred: the caps and the main-thread limit to the measurement in M2, and how a
  session inside tmux is recognised to the first step of M4.
- 2026-12-22: Accepted. UTERM-004, UTERM-064, and UTERM-071 carry their "Superseded in part by UTERM-086" markers.
- 2026-12-22: Scheduled as UTERM-086 M1-M6 in queue.md.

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
