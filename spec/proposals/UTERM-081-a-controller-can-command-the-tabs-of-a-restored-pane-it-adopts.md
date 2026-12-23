# UTERM-081: A Controller Can Command the Tabs of a Restored Pane It Adopts

**Status:** implemented
**Created:** 2026-12-11
**Updated:** 2026-12-21

## Dependencies

- UTERM-062, which hands a viewer's tabs to a controller that adopts the pane
- UTERM-054, which leaves a terminal or browser pane's existing tabs with no owner

## Impacts

- UTERM-054 — "A program's tab scope in a terminal pane". "How the owners survive the change of control" changes its
  shipped owner rule for marked tabs in group members, in both the terminal and the browser.
- UTERM-062 — "What a program may reach in a viewer pane with tabs". Its Give Group clause still gives a viewer every
  tab, while "Which terminal and browser tabs a hand-over gives" gives only marked tabs.

## ADR Deviations

None.

## Summary

A controller that adopts a restored terminal or browser pane can command the tabs the user chose to give it. Today it can place the pane and cannot drive any tab in it. The same holds when the user gives a controller a group whose earlier controller ended in this launch.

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

The workaround is a new tab the controller opens and owns: `open-tab` in a terminal, and `open` in a browser, which
refuses a program's `open-tab` and needs the browser-navigation power.

The bug is filed as `spec/bugs/20261206-adopted-restored-members-give-the-controller-no-tab.md`.

## Design Decisions (Settled)

### Which terminal and browser tabs a hand-over gives

Original questions: "Does adoption give a controller any restored terminal or browser tab?" and "Which restored tabs
does a hand-over give?" The review merged them, since the first one's only giving candidate deferred to the second.
The candidates were: give none, the first tab, every tab, a picker unchecked by default, a picker checked by default,
and tabs a saved mark names.

Decision: each terminal and browser tab carries a mark that says the controller of its pane's group opened it. A
hand-over gives the new owner exactly the marked tabs of each member. (autonomous, addition)

- The mark is set when the tab opens, and only for the owner of the pane's group. That covers the first tab of a pane
  the controller made, a terminal tab it opens with `open-tab`, and a browser tab it opens with `open`. The first tab
  carries it whether the pane starts enabled or disconnected. The host computes whether the caller owns the pane's group
  and passes it as one explicit fact: a `byGroupOwner` argument to `TabOpening.openTab` for the terminal, and an
  `ownsPaneGroup` field on the command caller and the validated command for the browser. The applet never infers it. A
  tab the user opens is never marked. Neither is a tab a driver or any other program opens, a pop-up a page's script
  opens, or a tab Reopen Closed Tab brings back. A closed-tab entry carries no mark. Amended 2026-12-21; see Decision
  Log.
- The mark records who opened the tab, not who owns it. A change of control never clears it. The mark grants nothing
  by itself. Only the user's Allow on the request, or the user's Give Group, gives the marked tabs to a run. ADR-14 P11
  and P12 hold: the mark does not persist ownership, and a restored pane gives no run any reach without the user's act.
- The mark is held on the live tab and saved with it. So Give Group on a group whose controller ended in this launch
  gives the marked tabs too, as it does for a restored group.
- The request row names every tab the act gives under each pane, a viewer member's tabs included. The Give Group menu
  item names them in its subtitle. When a terminal or browser member has no marked tab, both say the controller gets no
  tab there and can open its own: with `open-tab` in a terminal, and with `open` in a browser. A file saved before the
  mark existed has no marks, so its tabs give none.
- Viewers keep UTERM-062's rule, which gives every tab on Give Group.

Rationale: this gives exactly what the earlier run opened, which is what ADR-14 P1 gives a run's own panes. Tabs the
user added stay the user's, as UTERM-062 says for viewers. A plain Allow is safe, and nothing needs picking at each
relaunch. Every tab, and a picker checked by default, hand over shells the user opened by hand on a plain Allow. The
first tab is wrong both ways: it gives a user's tab once the earlier first tab closed, and it misses the controller's
later tabs. A picker unchecked by default gives nothing on a plain Allow at every relaunch. Give none leaves the bug.
The controller also cannot close the stale restored tab, since no script call closes a tab. A mark held only in saved
state would miss Give Group on a group released in this launch. Converged in 1 pass.

Leaves undone: a user who starts using a marked tab in a restored pane before the request arrives cannot keep that one
tab back. The row names it, and the user may Deny or close the tab first. Viewers and terminals follow two rules for
one act, since viewers give every tab. Aligning viewers on the mark would change UTERM-062's Give Group clause.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### Who receives a group's marked tabs

Original question: a mark set by one run can give its tab to a later owner, the same controller after a relaunch or
another one the user picks with Give Group. The project's "Applet Attributes" rule asks the user to decide such state
flow explicitly. Who should receive a group's marked tabs?

Decision: whoever the user gives the group to, by Allow or by Give Group. The tabs follow the group, as its panes do.
The request row and the Give Group subtitle name each tab first. The mark records no controller identity.

**Decided by:** user, 2026-12-15

### How the owners survive the change of control

Original question: `CallerOwning` clears every owner on any change of control, and Enable follows the hand-over at
once. How do the owners survive the change of control? The candidates were: hand over after the change and keep the
clearing rule, the viewer rule for both applets, marked tabs that follow the group's owner, and a separate class of
handed-over owners.

Decision: in a group member, a marked tab's owner is the group's current owner while the pane is remote-controlled.
While it is not, the tab has no owner. (autonomous, addition)

- Every change of control still clears every owner in the terminal and the browser, and still ends the run's state in
  the applet. For the browser that is the injections, workers, direct control, and event buffers.
- After the change, when the pane is remote-controlled and a member of an owned group, the host gives the marked tabs
  back to the group's owner. Every path that changes control does this, the Enable path included.
- An unmarked tab keeps today's rule. A tab outside any group, such as one a controller opens in a pane the user
  enabled, keeps today's rule too.
- Revoke and a run's end release the group, so its marked tabs then have no owner until the user gives the group again.
- A controller learns that its browser run state ended. A tab's event numbers keep rising across a change of control,
  within a launch. The change takes its own number, one past the newest event, with no event at it. A `next-events`
  cursor below that number is refused with a reason that names the change of control and gives the change's number,
  whether or not anything was dropped. A cursor equal to it reads the events recorded after the change. A waiter fails
  with the same reason. So does a command that names a handle the change ended: an injection, a result, a save, a
  direct-control rule or breakpoint, or a raw-events session. A worker is no handle a command names. Nothing that
  happened while the pane was not remote-controlled is counted or reported. Amended 2026-12-21; see Decision Log.

This changes UTERM-054's shipped behavior for group members, in three ways. A live controller keeps its own marked tabs
across the user's Disconnect and Enable. A driver's attach keeps the pane remote-controlled, so the controller keeps
its marked tabs while the driver is attached, and the driver holds its own pane as today. The first tab of a pane a
controller opened disconnected becomes the controller's once the user enables it. Amended 2026-12-15; see Decision Log.

Rationale: the call-site order stops mattering, so the adopt call and Give Group then Enable both work. Restored members
come back disconnected, and Give Group's documented flow is to give the group and then enable members. So handing over
once and keeping the clearing rule never gives Give Group a terminal or browser tab. It would also lose the tabs at the
first pause for good, since an owned group cannot be adopted again. An owner that survives while the pane is
disconnected leaks the user's private browsing. `BrowserEventHub.record` checks the owner and its powers, never
control, so the controller would read events from the user's use during the pause. That rules out the viewer rule, a
separate class of handed-over owners, and marked tabs that follow the group's owner while disconnected. The viewer rule
would also change owner lifetime in panes this proposal does not touch. A separate owner class would make a handed-over
tab and a tab the same controller opened a minute later follow two rules. Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### How the mark is saved, and version skew

Decision: the mark is a new field in the terminal and browser payloads. A pane with at least one marked tab writes the
terminal's version 3 or the browser's version 2, per ADR-06 P6, since an older build would read the field and drop it
on its next save. A pane with no marked tab writes today's version and bytes, as the image viewer writes its base
version for one tab. An older build keeps a newer pane as its exact bytes, per ADR-06 P7, and writes it back unchanged.
A file saved before the mark reads as having no marks. (autonomous) Amended 2026-12-21; see Decision Log.

Skew: the saved file is the only contract between builds that changes. Applet payloads are internal, so "External
Versions" in the project's instructions does not apply. The script wire does not change. The change-of-control number
does not ride on the failure frame, since an older reader refuses a failure frame with an extra field and loses its
session. The `next-events` reply with no cursor gains one optional key, `changed`, sent only when the tab has a change.
Replies are maps, so an older reader ignores it. A new Janet helper on an older app gets no `changed` key, and raises
`:ended` with no `:change`. An old
controller on a new app finds more owned tabs with `find-tabs`. A new controller on an old app gets not-found for a
restored tab, and can still open its own.

Rationale: a mark an older build dropped would silently give no tab at the next adoption after a downgrade and
upgrade. The bump keeps the bytes. Writing it only when a tab is marked limits the cost: an older build shows only the
panes holding a marked tab as stand-ins, and a later upgrade restores them. The terminal took a bump when it added
scrollback.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

## Design Decisions (Open)

None.

## Risks

- **A controller drives a tab the user did not mean to hand over** — likelihood: medium, impact: high. Mitigation: only
  tabs the group's controller opened are marked, and the request row and the Give Group subtitle name every tab the act
  gives, a viewer member's tabs included.
- **After a downgrade, an older build shows each terminal and browser pane holding a marked tab as a stand-in** —
  likelihood: low, impact: medium. Mitigation: only a pane with a marked tab writes the new version, and the older build
  keeps that pane's bytes under ADR-06 P7, so the next upgrade restores it.
- **A mark cannot be cleared except by closing its tab** — likelihood: medium, impact: medium. A user who takes over a
  controller's shell or page for their own use keeps the mark on it. Mitigation: the row and the subtitle name each
  marked tab before every hand-over, and the user may Deny, or close the tab first. Accepted beyond that: a way to
  unmark a tab is a new interaction no caller needs yet.
- **A controller misses that its browser run state ended at a pause** — likelihood: high for a controller that reads
  events, impact: medium. Mitigation: a cursor from before the change, a waiter, and a command that names an ended
  handle each get a reason that names the change of control.

## Milestones

### M1: Mark the tabs a group's controller opens

**Status:** DONE

The terminal and the browser mark each tab the group's controller opens, live and in saved state. Nobody's reach
changes yet.

- The first tab of a pane a controller made, a terminal tab it opens with `open-tab`, and a browser tab it opens with
  `open` carry the mark. A tab the user opens does not.
- A tab a driver or another program opens in a group member is unmarked. So are a pop-up a page's script opens and a
  tab Reopen Closed Tab brings back.
- A change of control, Disconnect, Enable, Revoke, and a driver's attach leave the mark in place.
- A saved and restored terminal or browser tab keeps its mark. A file saved before the mark existed restores with no
  marks and no error.
- A pane with a marked tab writes terminal version 3 or browser version 2. A pane with none writes today's version and
  bytes. The build before this one keeps a newer pane as its exact bytes and writes it back unchanged.

**As built:**

- The mark is a per-tab field, `openedByGroupOwner`, in the terminal and browser tab records. It is true only for a
  tab opened by the owner of the pane's group, and a false value is left out of the encoding.
- The host sets the owner fact, as "Which terminal and browser tabs a hand-over gives" now says. See the Decision Log
  entry of 2026-12-21 for the divergence from the proposal's wording.
- Tab-set files never hold the mark, since they write and read only a URL and a title.
- Each payload has a base version and a mark version, as "How the mark is saved, and version skew" says. The mark is
  decoded whatever the version field says. A test pins that a payload one version above the build's own is kept byte
  for byte, which is how the build before this one sees a marked pane.
- Nobody's reach changes. Nothing else beyond the checks.

### M2: Hand marked tabs to the group's owner, and say so

**Status:** DONE

The hand-over and its consent text ship together, so no run gains a tab the user was not told about.

- A test in `AdoptGroupTests` fails before this milestone, since neither applet receives a hand-over.
- After Allow on the adopt call, the controller commands each marked tab of its restored terminal and browser members,
  and no unmarked tab.
- After Give Group on a restored group, then Enable, the controller commands the marked tabs. The same holds for a group
  released in this launch.
- Across Give Group, Enable, Disconnect, Enable, and a driver's attach, a marked tab is commandable after each Enable
  and while the driver is attached. A user's tab never is.
- The first tab of a pane a controller opened disconnected is commandable once the user enables it.
- While the pane is disconnected, the browser buffers no events for the controller, and none appear at its next
  `next-events` after Enable.
- After a change of control, a `next-events` cursor below the change's number is refused with a reason that names the
  change and gives its number, also when the cursor was caught up and nothing was dropped. A cursor equal to the
  change's number reads every event kept after the change, also on a page that stays quiet for a while.
- A waiter that fails at the change gets the change-of-control reason. So does a command that names an injection,
  result, save, direct-control rule or breakpoint, or raw-events session the change ended. The record of ended handles
  has a size limit. The reasons use existing error kinds, so no command schema changes. Amended 2026-12-21; see
  Decision Log.
- A program reads the change's number without parsing message text. A `next-events` call with no cursor answers it as
  `changed`, and the Janet reader makes that call after an `ended` failure and raises `:ended` with `:change`.
  Amended 2026-12-21; see Decision Log.
- Each change of control takes its own number, so a driver's attach then detach with no event between gives two
  numbers. The tab keeps its newest number while it has no log, across Disconnect then Enable.
- After a change, overflowing the buffer reports the right dropped count, with no trap.
- No event from while the pane was not remote-controlled is counted, reported, or kept for the controller.
- A closed browser tab in the undo list carries no mark. A pane whose open tabs carry no mark writes today's version,
  and leaves the field out instead of writing it empty.
- A spared browser tab that goes back to a live owner no longer shows the run-ended marker.
- The request row names every tab the act gives under each pane, a viewer member's tabs included. The Give Group menu
  item names them in its subtitle. A terminal member with no marked tab says the controller can open its own with
  `open-tab`, and a browser member says it can with `open`.
- Revoke and the run's end leave every marked tab with no owner.
- `docs/scripting.md` and the `CallerOwning` doc comment state the new owner rule for marked tabs in group members.
  UTERM-054 and UTERM-062 carry a reference to this proposal.

**As built:**

- The terminal and the browser take a new applet contract, `GroupMarkedTabOwning`, which names the marked tabs, gives
  them to a grant, and names the command a controller opens its own tab with. The window gives the marked tabs back
  right after every change of control that leaves a pane remote-controlled, and in Enable. It does so after the pane's
  mode is recorded. Give Group and Allow give them to members already remote-controlled. Revoke and a run's end
  release the group before the change, so nobody gets them. A spared browser tab that goes back to a live owner loses
  its run-ended marker.
- The browser numbers each change of control in the tab's event numbering. The number reaches a program as the
  `changed` key of a `next-events` reply with no cursor, as the Decision Log entry of 2026-12-21 says. A new buffer
  starts after the tab's newest number, so an overflow after a change counts its drops right. The hub keeps a tab's
  numbers until the tab closes.
- A record of the last 256 ended handles gives a command that names one the change's number in its refusal. It covers
  an injection, a result, a save, an interception rule, a breakpoint, and the raw-events session. A worker is no handle
  a command names, and the debugger's and network watch's refusals name no handle, so those keep their text. See the
  Decision Log entry of 2026-12-21.
- The consent row names the tabs the act gives under each pane, and the Give Group item's subtitle says the same through
  one phrase per pane.
- Terminal tests for the hand-back sit in the mark tests, which already build the applet, not in the control tests.
  One existing test, which read a new controller's events from cursor 0 after a change, now reads from the change's
  number, since the cursor below it is refused by design.
- `docs/scripting.md` states the owner rule, the numbering, the refusals, `changed`, and `:change`. UTERM-054 and
  UTERM-062 each got a References entry and nothing else.
- UI classes `RestoredGroupAdoptionUITests`, `ControllerConsentUITests`, `BrowserRemoteUITests`, and
  `PaneControlUITests` ran in the VM: 30 tests, 0 failures. No UI test drives a hand-back to a restored terminal or
  browser, so the hand-back on screen is proved by the package tests only.

## Decision Log

- 2026-12-11: Drafted from the bug file after a triage run. The user chose to open a proposal.
- 2026-12-15 (discovery run): Facts checked against the code before design review, under "Facts checked on
  2026-12-15". Corrections of fact: Motivation said `tabScope` adds "plus its own source tab", which holds for a
  terminal only. It cited the clearing at "`TabOpening.swift` lines 71 to 81", which hold the doc comment; the clearing
  is in the two applets. No decision was made.
- 2026-12-15: Review start: 1 milestone, 0 settled decisions, 1 risk, no `**Live after:**` lines or row gates, no
  out-of-scope statements; at commit "Record what discovery found for the six draft proposals". The user asked for an
  autonomous review of the three open questions. The premise holds by trace: a restored terminal or browser tab has no
  owner, `handOverTabs` reaches only viewers, and `tabScope` keeps only owned tabs.
- 2026-12-15 (autonomous, addition): A hand-over gives a terminal or browser member's tabs that a live and saved mark
  says the group's controller opened, named in the row and in Give Group's subtitle. It adds a per-tab field to saved
  state. Converged in 1 pass.
- 2026-12-15 (autonomous, addition): In a group member, a marked terminal or browser tab is owned by the group's owner
  while the pane is remote-controlled. Every change of control still clears owners and ends run state, then the host
  gives the marked tabs back. It changes UTERM-054's shipped behavior for group members. Converged in 1 pass.
- 2026-12-15 (autonomous): Coherence review, full pass. Amended "Which terminal and browser tabs a hand-over gives". It
  said the mark "covers the first tab of a pane the controller made and a tab it opens with `open-tab`", and that a
  member with no marked tab "can open its own with `open-tab`". A browser opens tabs with `open`. The host now passes
  the group-owner fact explicitly, and drivers' tabs, other programs' tabs, pop-ups, and reopened tabs are unmarked.
  The row and subtitle name every tab the act gives, viewers' included.
- 2026-12-15 (autonomous): Amended "How the owners survive the change of control". It said "A driver's attach no longer
  drops that reach once control returns to the controller." An attach keeps the pane remote-controlled, so the
  controller keeps its marked tabs during the attach. Added the rule that a controller learns its browser run state
  ended: event numbers keep rising, and waiters and commands get a reason.
- 2026-12-15 (autonomous): The mark bumps the terminal payload to version 3 and the browser payload to version 2, per
  ADR-06 P6, recorded in "How the mark is saved, and version skew". M1 had said an older build ignores the mark, which
  would drop it. Added three risks: downgrade stand-ins, a mark that only closing clears, and missed run-state ends.
- 2026-12-15 (autonomous): Re-check pass. Amended the run-ended signal. It said "event numbers keep rising across a
  change of control ... So a cursor from before the change reports the events it missed as dropped". A caught-up cursor
  reported no drop, so a controller whose direct control ended was never told. The signal now keys on the change's
  event number and covers every handle the change ends. Amended "How the mark is saved, and version skew". It bumped
  every pane, and its risk said "the only lossless alternative is a payload an older build would corrupt". The image
  viewer already writes its lowest version, so only a pane with a marked tab writes the new version.
- 2026-12-15 (autonomous): Third pass. Amended the run-ended signal again. It said "A `next-events` cursor at or below
  that number is refused". Every cursor a restarting controller could get was then refused on a quiet page. Numbering
  now continues, the change takes its own number, a cursor below it is refused with that number, and a cursor equal to
  it reads on. The raw-events session joined the ended handles. Routed checks for the undo list and the field's absence
  went to M1 and M2.
- 2026-12-15 (autonomous): Closing re-check converged. Routed four checks to M2: the change's number is readable
  without parsing text, one number per change, the high number survives a Disconnect, and an overflow after a change
  counts drops right.
- 2026-12-15 (autonomous): Risk review. The Risks section is compliant. No risk is high likelihood and high impact. The
  only stored-format change is undone by ADR-06 P7, which keeps a newer pane's bytes.
- 2026-12-15 (autonomous): Motivation correction of fact.
- 2026-12-15: Review gate: kept all. The user kept marked tabs following the controller across a pause, with the browser
  machinery it needs. The user chose that marked tabs go to whoever gets the group, as the "Applet Attributes" rule
  asks. The user left viewers on UTERM-062's rule, with no addition.
- 2026-12-15: No decision earns an ADR. ADR-14 P1 and P3 already decide the principle behind the mark, and the rule for
  owners while controlled is a mechanism inside two applets. The user accepted the proposal. It said "The workaround is `open-tab`, which the controller
  owns." The browser refuses a program's `open-tab`.
- 2026-12-17: Scheduled as UTERM-081 M1-M2 in queue.md.
- 2026-12-21 (run best guess): Amended "Which terminal and browser tabs a hand-over gives". It said "The host tells the
  applet that the caller is the group's owner through the applet contract." No contract value carried the fact:
  `AppletCaller` is compared by grant to find an owner, so a field on it would break that comparison. The fact is one
  argument on `TabOpening.openTab` for the terminal, and one field on `CommandCaller` and `ValidatedAppletCommand`
  for the browser, set only by the host. The host also marks the first tab of a pane that starts disconnected, through
  a new `markFirstTabOpenedByGroupOwner` on `TabOwning`, since `adoptFirstTab` waits for control there. If the fact
  belongs on another value, such as the pane's authority, only the host's wiring moves.
- 2026-12-21 (run best guess): The change-of-control number reaches a program as an optional `changed` key in the
  `next-events` reply with no cursor, and not as a field of the script wire's failure frame. Amended "How the mark is
  saved, and version skew" and M2's bullet "A program reads the change's number from the refusal without parsing its
  message text". The skew paragraph said "The script wire and command schemas do not change", and the bullet said the
  number comes "from the refusal". An older reader refuses a failure frame with an extra field and loses its session, so
  the number cannot ride on the failure. A refusal names the change and its number in its text for a person. The Janet
  reader makes one call with no cursor after an `ended` failure and raises `:ended` with `:change`, as it raises
  `:dropped` with its count today. A raw program makes the same call. If the follow-up read fails, the helper raises
  `:ended` with no `:change`.
- 2026-12-21 (run best guess): Narrowed the handles a change of control names, in "How the owners survive the change of
  control" and M2. The text listed "an injection, a worker, a direct-control session, a result, a save, or a raw-events
  session". No command names a worker, so none gets a reason. The direct-control handles a command names are an
  interception rule and a breakpoint, and each gets one. The debugger's and the network watch's refusals name no handle.
  They keep their state-based text, and a controller learns of the change from its `next-events` cursor, which is
  refused. The record of ended handles holds 256 entries and keeps a handle's tab beside its name, since an injection's
  ID repeats across tabs.
- 2026-12-21 (run best guess): UTERM-054 and UTERM-062 are implemented, so each got a References entry for this
  proposal and no other edit. The frozen-proposal rule allows a new reference and no Decision Log entry for one.
  UTERM-054 holds the section "A program's tab scope in a terminal pane", so this proposal's Impacts line names the
  right proposal.

## References

- `spec/bugs/20261206-adopted-restored-members-give-the-controller-no-tab.md`
- UTERM-062, UTERM-054
- ADR-14: a controller controls what it opened
