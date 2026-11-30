# UTERM-076: A Controller's Menu Bar Icon and Menu

**Status:** draft
**Created:** 2026-11-30
**Updated:** 2026-11-30

## Dependencies

- [UTERM-024](UTERM-024-controller-input-channel.md), for controller commands, the event buffer and its read, the
  `:controller-commands` kind, and the rule that a row names its controller in text uniterm draws
- [UTERM-003](UTERM-003-janet-scripting.md), for the `uniterm` Janet module and ScriptWire
- [UTERM-004](UTERM-004-control-and-trust.md), for controller runs, approvals, and revocation
- [UTERM-021](UTERM-021-declared-script-permissions.md), for the `declare-permissions` spelling a new permission kind
  defines
- [UTERM-032](UTERM-032-run-time-input-file.md), for the rule that each permission meaning names where its kind may
  appear
- [UTERM-043](UTERM-043-pause-controllers.md), for what a suspended controller's commands do
- [UTERM-063](UTERM-063-outside-wires-stay-at-version-0.md), for ScriptWire staying at version 0 and a permission
  kind's internal edition

## Impacts

- UTERM-024 — "Palette only, with the controller named". It says controller commands "have no menu bar item". That
  decision was about the app's main menu. This proposal adds a different surface, the menu bar extra. When this
  proposal is accepted, that decision gains a note that the extra is this proposal's, so the two do not read as a
  conflict.
- UTERM-024 — "Scope: what the presenter requires" and the Decision Log entry of 2026-11-15: commands are declared in
  the controller's file only. The user confirmed it on 2026-11-16. This proposal may reopen that for menu rows. See
  "What may change at run time".
- UTERM-024 — "Names" and M1's check that `each-command` refuses a handler key naming no declared command. A row added
  at run time names no declared command, and a kind with no commands is an invalid state there. See "What may change at
  run time".
- UTERM-024 — "Where the read lives": a read fails when its caller no longer holds the power to declare commands. Under
  a `:menu-bar` kind or C1 rows, a menu-only controller holds no such power. See "The power that gates it".
- UTERM-024 — M1's check that the new kind is refused without pane control. A controller that only shows an icon and a
  menu opens no pane. See "The power that gates it".
- UTERM-024 — "The event model": an event carries the node ID of the member pane whose content had focus. A choice in
  the menu bar comes from no pane. See "What a menu choice records".
- UTERM-024 — "When commands are live": liveness follows focus in a member pane. A menu row needs its own rule. See
  "When a menu row is live".
- UTERM-043 — "A suspended controller's palette commands and keys": a suspended controller's commands step aside.
  Its menu bar icon and rows need the same answer. See "While the controller is suspended".
- UTERM-075 — "Four kinds, named by what a command takes from the user" and "A command counts only when it takes the
  keyboard or changes the selection". A change of icon or tint claims attention but takes neither. A fifth kind would
  amend both, and the second is the user's decision. See "The bound on the icon".
- UTERM-026 — "Authority across windows": an event gains `:window` beside `:pane`. A menu choice comes from no window.
  See "What a menu choice records".
- UTERM-028 — exec drivers gain UTERM-024's commands. They gain no menu bar extra here. See "Scope".
- UTERM-029 — "Go to Slide" turned down commands declared at run time for two reasons: they would reopen UTERM-024's
  fixed registry, and a long deck would flood the palette. Run-time menu rows never reach the palette, so the second
  reason does not carry over. The first does, since they reopen file-only declaration. UTERM-029's decision stands.

## ADR Deviations

None yet. Whether the extra fits ADR-14 P1, P2, and P4 as written is open. See "How the extra fits ADR-14".

## Summary

A Janet controller puts an icon in the macOS menu bar, beside the clock and the system icons. It sets the icon,
changes it, and may tint it while it runs. The icon opens a menu. Choosing a row in that menu records a UTERM-024
command event, which the controller reads and acts on. The icon and its menu leave when the run ends, the grant is
revoked, or the source window closes.

## Motivation

A controller has no place to show state or take a request while the user works in another app. Every surface it has
today is inside a uniterm window: its panes, the control badge, and the status bar. The user must switch to uniterm
to see that a build finished or to tell a controller to rerun it.

macOS gives every app a place for this: the menu bar extra, an `NSStatusItem`. Nothing in uniterm uses one. The app
runs with the `.regular` activation policy (`App/Main.swift:18`), and a status item works under it, so the Dock icon
stays.

Examples:

- A build watcher shows a hammer, tinted while a build fails, with Rerun and Open Log in its menu
- A presenter offers Next Slide and Previous Slide from the menu bar while another app shares the screen
- A timer shows a running icon, with Stop in its menu

UTERM-024 already designs how a controller learns that the user chose an action: an event in a per-run buffer, and a
read that waits for it. This proposal adds a second place to choose. It adds no second action mechanism.

## Design Decisions (Settled)

### A menu bar extra that scripts drive

Decision: the surface is a macOS menu bar extra, an icon on the right of the system menu bar with its own menu. A
Janet controller drives it at run time. It is not a setting, and it is not the app's main menu.

**Decided by:** user, 2026-11-30

### Menu rows invoke UTERM-024 commands

Decision: choosing a menu row records a UTERM-024 command event for the controller that owns the row. The controller
reads it with UTERM-024's read and helpers. This proposal adds no callback, and uniterm never calls into the script.
It comes after UTERM-024 and builds on it as accepted.

Rationale: Janet runs in a helper process, not in the app (UTERM-003), so a click cannot call a Janet function. The
event buffer already isolates the app from a stalled controller, per ADR-07 and ADR-08.

**Decided by:** user, 2026-11-30

### Lifetime follows the run's authority

Decision: the icon and its menu exist only while the run holds its grant. They leave at once when the run ends, when
the grant is revoked, or when the source window closes. A queued change after any of those does nothing. Nothing is
saved with a layout, and a restore never brings an icon back.

Rationale: this follows from accepted ADRs and UTERM-024 "Powers and lifecycle". ADR-14 P5 ends the grant when the
source window closes, P6 ends it on revocation in every window, and P11 checks authority at the effect boundary.
ADR-03 keeps restored state from running a program.

**Decided by:** new-proposal (from accepted ADRs), 2026-11-30

### Version skew

Decision: ScriptWire is at version 0 and stays there, per UTERM-063. The new messages land in place. The helper and
the app ship in one bundle, so either side refuses the other's first changed message by name, before any effect, and
the message says to relaunch uniterm.

The permission side depends on "The power that gates it". A new kind is refused whole in a declared file by an older
build, and a stored approval of it is kept unread there, per UTERM-067. Reusing `:controller-commands` with a wider
meaning moves that kind's edition instead. An option under C1 adds no kind.

**Decided by:** new-proposal (from UTERM-063), 2026-11-30

## Design Decisions (Open)

### Scope

What this proposal covers beyond the icon and its menu.

- **Janet controllers from declared files only.** Exec drivers (UTERM-028) and packages (`controller.json`) get no
  extra here. Packages cannot declare commands under UTERM-024 either. Leaves undone: a driver or a packaged controller
  has no extra until a follow-up adds it.
- **Janet controllers and exec drivers.** Drivers get the extra under UTERM-028's per-run grant, named as UTERM-028
  already names a driver's palette rows: the executable's name, marked as a driver, with its PID. This adds scope: a
  second transport for every message.
- **Every controller kind, packages included.** This also adds commands to `controller.json`, which UTERM-024
  "Packages" left to a follow-up. It brings in a descriptor change, signer and lint support, and a skew row for the
  package store.

### The power that gates it

ADR-14 P8 makes each power separate. ADR-14 C1 lets an effect that only shows the user something, or asks a question
and returns the answer, run with no grant. P15 still bounds it.

UTERM-024 refuses `:controller-commands` without pane control. A build watcher or a timer that only shows an icon and a
menu opens no pane, so any option that routes its rows through `:controller-commands` makes it ask for pane control it
never uses.

- **One new kind for the icon and its menu, carrying its own rows**, such as `:menu-bar`. It needs no pane control.
  Its rows record UTERM-024 events through UTERM-024's buffer. The review lists the kind and its declared rows. A new
  kind follows "Version skew": an older build refuses the file and keeps a stored approval unread. This amends UTERM-024
  in two places. "Where the read lives" fails a read whose caller no longer holds the power to declare commands, so the
  read must accept `:menu-bar` too. M1 refuses an `each-command` handler that names no declared command, so rows
  declared under `:menu-bar` must count as declared. Without the first, a timer holding only `:menu-bar` has every read
  of its Stop row failed. Without the second, its `each-command` handler for Stop is refused, though the raw read still
  returns the event.
- **One new kind for the icon, with rows under `:controller-commands`.** The review names both kinds. Leaves undone: a
  menu-only controller must also hold pane control, against ADR-14 P8's separate powers.
- **The icon under C1 with no grant, bounded per source as UTERM-047 bounds `post-status`, and rows under one of the
  options above.** UTERM-047 is the precedent: a status line needs no power because it only informs. Leaves undone: an
  icon that appears with no review, visible from every app. Whether a lasting, app-global icon "only shows" under C1 is
  a reading of ADR-14 the user would make.
- **The icon and its rows under C1, with no grant.** ADR-14 C1 lets an effect that asks the user a question and
  returns the answer run with no grant. What the controller does with the answer is a separate effect, which needs its
  own power. P15 bounds the icon and the rows. Needs no pane control. UTERM-024 makes declaring commands a power of its
  own, which cuts against this. Its approval scope is the keys a controller takes, and rows take none. Whether a
  standing menu counts as asking a question is a reading of ADR-14 the user would make. UTERM-024 "Where the read lives"
  must fail a read only on run end, revocation, or a lost binding, since no kind exists to lose. `each-command` must
  accept a handler for a C1 row. Leaves undone: an icon and rows that appear with no review, visible from every app.
- **C1 with no prompt, but a declared kind for declared runs**, as UTERM-022's `ask-user` works. ADR-14 C1 was written
  from that case. A caller that is not a declared run uses the extra with no prompt. A declared file or package must
  still declare the kind, so the review lists the icon and its rows (UTERM-022 "Where the form calls live",
  `ScriptConsent.swift:727`). The controllers this proposal serves are declared runs, so they get a review with no
  separate grant. This adds a kind, so the kind side of "Version skew" applies.
- **`:controller-commands` alone covers both.** The extra becomes one more place for commands the user already
  approved. A wider meaning for an existing kind moves its edition, per UTERM-063 and ADR-14 P10. Leaves undone: every
  stored `:controller-commands` approval, such as a presenter's, asks again once. A menu-only controller must also hold
  pane control.

### The icon's source

- **SF Symbol names only.** No file read, no decoding of outside data in the app. A symbol can still resemble a system
  icon, such as Wi-Fi or battery.
- **SF Symbols, plus an image file under UTERM-015's path-reading power.** The file is read only inside the run's read
  scope. It is decoded in the existing sandboxed `ImageDecoderHelper`, per ADR-10, under that helper's size limits.
- **SF Symbols, plus image bytes sent over ScriptWire.** No path read. The bytes go to the same `ImageDecoderHelper`.
  Adds a byte limit on the wire.

Each option keeps the image a template, so macOS draws it in the menu bar's own color. A non-template image does not
follow light and dark menu bars. Whether a full-color image is allowed belongs to "Tint".

### Tint

The original idea marked tinting as tentative.

- **No tint.** Template images only, drawn as macOS draws every other extra. Apple's guidance favors monochrome
  template glyphs.
- **A fixed set of named colors**, such as `:red`, `:orange`, `:green`, applied through the button's
  `contentTintColor`. A controller can signal a failure. A closed set keeps a script from matching a system color
  exactly.
- **Any color.** Most freedom. Most room to mimic another app's icon.

Unverified: `contentTintColor` is believed to apply only to template images. M1's first check settles it on macOS 26.
If it does not tint a template image there, the named-colors option needs another mechanism.

### How many icons

macOS lets one app add several status items, each with its own image, menu, and state.

- **One icon per controller run, with a cap per source and an app-wide cap.** Each run owns one item, its menu, and
  its lifetime. A source is the terminal session or identity UTERM-075 keys its budgets by. Without the source cap, one
  script that starts 30 trusted runs puts up 30 icons, and macOS hides other apps' items to fit them. A run past a cap
  is refused at once.
- **One icon per controller run, with no cap beyond one per run.** Simpler. Leaves undone: the 30-run case above.
- **One shared uniterm icon, with a section per controller.** One item in the menu bar, whatever runs. The icon cannot
  carry one controller's state, so "change icon" and "tint" have to mean a badge or a row instead.

A crowded menu bar hides extra items with no notice, on a notched display most of all.

### How the menu names its controller

UTERM-024 requires every palette row to name its controller in text uniterm draws, with the kind of program and its
PID. UTERM-022's requester header is the precedent: the script cannot style it, hide it, or put text in it.

- **A header row uniterm draws at the top of the menu**, naming the controller as pane chrome does, plus a Revoke row
  at the bottom. The controller's rows sit between. The icon's tooltip and accessibility label name the controller too.
- **A kind word on each row**, as the palette's "Controller" label. Longer rows. No header and no Revoke in the menu.
- **Both.** The header and Revoke, plus the kind word on each row.

### What may change at run time

UTERM-024 declares commands in the controller's file only. The approval's scope is the set of keys a controller takes.
Commands and titles are data that never widen it, per UTERM-024 "What a remembered approval covers".

- **Menu rows may be added, retitled, enabled, disabled, and removed at run time. They bind no keys.** Rows take no key
  from the user, so they stay data under UTERM-024's rule and need no new approval. Rows never appear in the palette, so
  UTERM-029's flooding concern does not apply. Palette commands stay file-declared. This reopens the file-only
  declaration the user confirmed on 2026-11-16, for menu rows, and adds scope. It also changes UTERM-024's helpers:
  `each-command` must accept a handler for a run-time row, and a kind may hold no file commands. Leaves undone: the
  approval review never shows run-time rows, though UTERM-024 relies on "The review shows them".
- **Menu rows are file-declared commands only. The script may only show, hide, retitle, and enable them.** No run-time
  declaration at all. A controller whose rows depend on its data, such as a list of recent builds, cannot express them.
- **Full run-time declaration, palette and keys included.** Reopens UTERM-024's settled scope and its approval rule
  for keys. Adds scope.

### When a menu row is live

A row in the menu bar is visible from every app. UTERM-024's rule, focus in a member pane, would make the menu dead
whenever the user works anywhere else.

- **Live while the run holds its grant and is not suspended**, whatever has focus and whichever app is in front.
  Choosing a row does not bring uniterm forward. A controller that opens a pane in response does what the user's own
  open would, per ADR-15, proposed.
- **Live as above, and choosing a row brings uniterm forward.** A row such as Open Log then shows its result. A row
  such as Stop pulls the user out of the app they were in.
- **Live only while uniterm is the active app.** Rows show disabled otherwise. Defeats the motivation, which is acting
  from another app.

### What a menu choice records

UTERM-024's event carries the command's name, the node ID of the member pane whose content had focus, and the input:
the palette or a key.

- **The input is `:menu-bar`, and the event carries no pane and no window.** A controller that needs a pane picks its
  own. The event shape gains a nil pane and a nil `:window`, which land in place at ScriptWire version 0. Only scripts
  that set rows see the new input.
- **The input is `:menu-bar`, and the event carries the member pane that last had focus, with its window**, or nil when
  none did. Gives a pane the user did not choose in this act, and must pick across the source window and one opened
  window under UTERM-026.

### While the controller is suspended

A stopped controller cannot update its icon, and its commands step aside under UTERM-043. uniterm suspends and resumes
only what it spawned: the REPL helper and exec drivers. A `uniterm run` that its shell stopped shows "Stopped by its
shell" on its badge, with a line to resume it with `fg`, and no Resume item.

- **The icon stays, drawn dimmed. Its menu shows only the header, the controller's state, and Revoke.** For a
  controller uniterm suspended, the menu adds Resume. For one its shell stopped, it shows UTERM-043's `fg` line, as the
  badge does. The user sees the state from any app.
- **The icon leaves while the controller is stopped, and returns when it runs again.** The user loses the place they
  last saw it, and gets no hint why it left.

### The bound on the icon

ADR-14 P15 says every power and effect carries a bound on its targets, on how often it acts, or on the attention it
claims. A standing grant is not a bound. UTERM-075's four kinds cover keyboard, selection, opening, and questions. A
change of icon or tint is none of them.

UTERM-075 also says a later path "takes the kind of its effect". Putting up an icon is arguably an opening, so the
Opening kind may already apply to creating the item.

- **A fifth UTERM-075 kind, "Attention", for icon and tint changes.** It refills like the others, and a change past it
  is refused at once with `rate-limited`. Rows and their changes are not budgeted, since they claim no attention until
  the user opens the menu. Amends two UTERM-075 decisions, one of them the user's.
- **Hold the newest over-budget change, as UTERM-047 "Hold a source's newest over-budget post" does for status
  lines.** Changes past a per-source budget are merged into the last one, which shows when the budget refills. No
  refusal, and the icon always ends on the controller's latest state. UTERM-047 argues this fits ADR-15, since the rule
  applies to every source. ADR-15 also says an operation with no user counterpart has no user behavior to match.
- **No rate bound, with caps on items and rows.** Relies on the caps on targets as the bound. A flashing icon stays
  possible, which ADR-14 P15's limit on attention may not allow.

### How the extra fits ADR-14

ADR-14 P1 and P2 define a run's targets as windows and panes. P4 makes opening a window a power of its own. A status
item is neither, and the run creates it.

- **A run-opened target with its own power, as a window is.** The extra is read as a new kind of target. ADR-14 P2
  names only windows and panes, so this needs an amendment to P2, or an ADR Deviations entry with this proposal's
  reason.
- **A display and question effect under C1.** Fits only if "The power that gates it" puts the icon, and possibly the
  rows, under C1. C1 covers an effect that shows something or asks a question and returns the answer. What the
  controller does with a row's answer is a separate effect, which P7 governs.

### A run with no window

`ControllerRun.window` is optional (`ControllerIdentity.swift:384`). A program started outside uniterm has no window
until it opens a pane. `post-status` refuses such a run with "open a pane first" (`ScriptHost.swift:570`).

- **Refuse until the run has a window, as `post-status` does.** A build watcher started from Terminal.app gets a window
  by opening a pane, which needs pane control (`ScriptCallTable.swift:66`), or by showing an `ask-user` form, which
  needs that power and a question to the user (`ScriptQuestions.swift:190`). Either path undoes part of the reason a
  `:menu-bar` kind needs no pane control. Once the run has a window, it is the run's one window, and closing it ends the
  run's authority (`ScriptSources.swift:135-153`). So the extra ends with it.
- **Allow it, and end it only on run end or revocation.** A program outside uniterm can use the extra with no window.
  The extra then outlives every uniterm window, which "Lifetime follows the run's authority" does not cover.

### Names

The Janet spelling waits on the power and the run-time question. A sketch, to be settled with them:

```janet
(uniterm/set-menu-bar-icon {:symbol "hammer" :tint :red})
(uniterm/set-menu-bar-rows [{:command :rerun :title "Rerun"}
                            {:command :open-log :title "Open Log" :enabled false}])
(uniterm/remove-menu-bar-icon)
```

## Risks

- **New ScriptWire messages, a permission kind, Janet functions, and an event input are published contracts** —
  likelihood: high, impact: medium. Mitigation: ScriptWire refuses an unknown message by name. A new kind, if one is
  chosen, fails closed. See "Version skew". A Janet name never changes meaning, and a rename adds a name. The changes
  land in place at version 0, per UTERM-063.
- **An icon passes for a system icon or another app's** — likelihood: medium, impact: medium. An SF Symbol can look
  like Wi-Fi or battery, and macOS shows no owner on hover. Mitigation: depends on "The icon's source", "Tint", and
  "How the menu names its controller". Every option there names the controller in text uniterm draws, in a header or
  on each row. The tooltip is uniterm's, not the script's.
- **macOS hides the icon with no notice** — likelihood: medium, impact: medium. A crowded menu bar, a notched display,
  or the user's "Allow in the Menu Bar" setting in macOS 26 hides the item. Apple says an app cannot read that setting.
  Rows declared at run time never reach the palette, and a controller with no member pane has no live palette rows
  under UTERM-024. Either way, a hidden icon leaves Stop or Rerun reachable nowhere. Mitigation: Revoke stays in the
  control badge and in Controllers & Permissions. Whether more is needed depends on "What may change at run time" and
  "The power that gates it".
- **The design rests on accepted proposals that are not built** — likelihood: medium, impact: medium. UTERM-024,
  UTERM-026, UTERM-028, UTERM-032, and UTERM-075 may change as they are built. Mitigation: each is a dependency or an
  impact here. A change to its event shape, liveness, or budget kinds updates this proposal before it is accepted.
- **macOS shows the setting under an unexpected name** — likelihood: low, impact: low. Forum reports say the menu bar
  list can name a helper bundle instead of the app. The item is created by the app process, not the script helper, so
  it should list as uniterm. M1 checks this.
- **ADR fit** — likelihood: medium, impact: high. This is the first controller-owned surface outside every window and
  pane, and ADR-14 P15 needs a stated bound. Mitigation: "Lifetime follows the run's authority" ties the item to the
  grant. "How the extra fits ADR-14", "The power that gates it", and "The bound on the icon" stay open until they meet
  P2, P8, and P15. The proposal cannot be accepted while any of them is open.
- **A row's action runs while the user's attention is elsewhere** — likelihood: medium, impact: low. The user chose
  the row, so the action is the user's request, as with a palette row. Accepted: the row names its controller, per
  "How the menu names its controller".

## Milestones

### M1: The icon

**Status:** NOT STARTED

- On macOS 26, a test records whether `contentTintColor` tints a template SF Symbol in a status item, and the result is
  in the As built block before any tint code is written
- A controller shows its icon in the menu bar under what "The power that gates it" settles. When that is a power, a
  controller without it is refused before any effect. When it is C1, the icon is bounded per source
- Changing the symbol, and the tint when "Tint" allows one, updates the icon in place
- Ending the run, revoking it, or closing the source window removes the icon at once
- A change that arrives after revocation does nothing
- A restored layout shows no icon
- The icon's tooltip and accessibility label name the controller as pane chrome does
- The icon follows light and dark menu bars
- macOS's menu bar settings list the item under uniterm's name
- An older helper and a newer app refuse each other's changed messages by name, before any effect
- With a new kind, a build without it keeps a stored approval of it unread, and every other approval keeps working.
  With `:controller-commands` reused, its edition moves, and a stored approval of it asks again once

### M2: The menu

**Status:** NOT STARTED

- Choosing a row records a UTERM-024 event with the `:menu-bar` input, and the controller's read returns it
- The menu names the controller in text uniterm draws, and the controller cannot style or remove it
- Rows work while another app is in front
- Ending the run, revoking it, or closing the source window removes the menu, and choosing a stale row records nothing
- Rows never appear in the palette unless they are also palette commands
- A stalled controller never delays opening the menu
- A suspended controller's menu shows what "While the controller is suspended" settles
- A declaration with more rows than the bound is refused
- Where "How the menu names its controller" gives uniterm its own rows, such as a header and Revoke, they do not move
  while the menu is open, whatever the controller changes
- Row titles are neutralized and bounded, as UTERM-024 requires of palette titles
- An event from a menu choice carries the pane and window fields "What a menu choice records" settles
- A controller that holds only what "The power that gates it" settles, and no `:controller-commands`, reads its row
  events and can use `each-command` handlers for its rows
- A pending read fails as ended on run end, revocation, or a lost binding, and never because a row came from C1

## Decision Log

- 2026-11-30: Filed from two ideas in `spec/ideas.md`: "Menu bar extra: a script-driven icon" and "Menu bar extra:
  menu items that run a script's actions". The user chose a menu bar extra driven by Janet scripts, built after
  UTERM-024 with menu rows as one more place to invoke its commands.
- 2026-11-30 (new-proposal): "Lifetime follows the run's authority" and "Version skew" are settled from accepted
  ADR-14 and ADR-03, and from UTERM-063, which leave no other choice.
- 2026-11-30: ADR candidate (cuts across the system): a controller-owned surface outside every window and pane lives
  only as long as the run's grant, and names its controller in text uniterm draws. Undecided. A later Dock or
  notification surface would face the same question.
- 2026-11-30 (new-proposal): critique pass 1. Narrowed "Version skew" to ScriptWire, since the permission side depends
  on the open power question. Added the open questions "How the extra fits ADR-14" and "A run with no window", options
  for a menu-bar kind that needs no pane control, an icon bounded as UTERM-047 bounds status, a per-source icon cap, and
  whether a row choice brings uniterm forward. Corrected the suspend options, since uniterm cannot resume a controller
  its shell stopped. Corrected the UTERM-029 reasons, the coalescing precedent, the driver label, and the decoder
  helper, which already exists. Re-rated the hidden-icon risk and added the risk of unbuilt dependencies.
- 2026-11-30 (new-proposal): critique pass 2. The `:menu-bar` option now states the two UTERM-024 amendments it needs:
  the read gate in "Where the read lives", and `each-command`'s rule on declared commands. Added the option that puts
  the icon and its rows under ADR-14 C1, and corrected "How the extra fits ADR-14", which had said C1 rows still need a
  grant. Made the M1 checks follow the open power question.
- 2026-11-30 (new-proposal): critique pass 3 converged. Added the option that follows UTERM-022's `ask-user`: no prompt,
  but a declared kind so the review lists the icon and rows. Gave the C1 option its Leaves undone line and its own
  UTERM-024 changes. Traced "A run with no window": an external run's first window is its one window, and closing it
  ends its authority, and a form also gives it a window. Routed two read checks to M2.

## References

- ADR-03: restored state never runs a program
- ADR-07: failure isolation
- ADR-08: UI responsiveness
- ADR-10: the app is unsandboxed, helpers are sandboxed
- ADR-13: outside wires stay compatible across versions
- ADR-14: a controller controls what it opened, within authenticated identity and explicit scope
- Apple Developer Forums thread 788101, on the macOS 26 "Allow in the Menu Bar" setting:
  https://developer.apple.com/forums/thread/788101
