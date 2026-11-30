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
  the controller's file only. This proposal may add declaration at run time, for menu rows only. See "What may change
  at run time".
- UTERM-024 — "The event model": an event carries the node ID of the member pane whose content had focus. A choice in
  the menu bar comes from no pane. See "What a menu choice records".
- UTERM-024 — "When commands are live": liveness follows focus in a member pane. A menu row needs its own rule. See
  "When a menu row is live".
- UTERM-043 — "Commands and keys": a suspended controller's commands step aside. Its menu bar icon and rows need the
  same answer. See "While the controller is suspended".
- UTERM-075 — "Kinds": a change of icon or tint claims attention but fits none of the four kinds. See "The bound on
  the icon".
- UTERM-028 — exec drivers gain UTERM-024's commands. They gain no menu bar extra here. See "Scope".
- UTERM-029 — "Go to Slide" turned down commands declared at run time because they would flood the palette. Run-time
  menu rows here never reach the palette, so that reason does not carry over. UTERM-029's decision stands.

## ADR Deviations

None. See "ADR fit" under Risks for the principles this proposal must meet.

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
the message says to relaunch uniterm. A declared file that names the new permission kind is refused whole by an older
build. A stored approval of the new kind is kept unread by a build that does not know it, per UTERM-067 and ADR-18.

**Decided by:** new-proposal (from UTERM-063), 2026-11-30

## Design Decisions (Open)

### Scope

What this proposal covers beyond the icon and its menu.

- **Janet controllers from declared files only.** Exec drivers (UTERM-028) and packages (`controller.json`) get no
  extra here. A driver has no verified identity, so its icon could carry only an executable name and a PID. Packages
  cannot declare commands under UTERM-024 either. Leaves undone: a packaged controller has no extra until a follow-up
  adds both.
- **Janet controllers and exec drivers.** Drivers get the extra under UTERM-028's per-run grant. This adds scope: a
  label rule for a driver's icon and a second transport for every message.
- **Every controller kind, packages included.** This also adds commands to `controller.json`, which UTERM-024
  "Packages" left to a follow-up. It brings in a descriptor change, signer and lint support, and a skew row for the
  package store.

### The power that gates it

ADR-14 P8 makes each power separate. ADR-14 C1 lets an effect that only shows the user something, or asks a question
and returns the answer, run with no grant. P15 still bounds it.

- **One new kind for the icon and its menu**, such as `:menu-bar-item`, declared in the file and approved like any
  kind. Rows still need `:controller-commands` for their events. The review names both.
- **The icon under C1 with no grant, and rows under `:controller-commands`.** An icon only shows something. A row's
  event is the user's answer, and what the controller does with it is governed separately. Leaves undone: an icon
  that appears with no review, visible from every app. Whether a persistent, app-global icon is "only shows" under C1
  is itself a reading of ADR-14 the user would make.
- **`:controller-commands` alone covers both.** The extra becomes one more place for commands the user already
  approved. Leaves undone: a controller approved for slide keys gains an app-global icon with no new consent, which
  ADR-14 P10 may forbid as a broader scope.

### The icon's source

- **SF Symbol names only.** No file read, no decoding of outside data in the app. A symbol can still resemble a system
  icon, such as Wi-Fi or battery.
- **SF Symbols, plus an image file under UTERM-015's path-reading power.** The file is read only inside the run's read
  scope, and decoded in a sandboxed helper per ADR-10. Adds a decode path and a size limit.
- **SF Symbols, plus image bytes sent over ScriptWire.** No path read, but the app decodes untrusted bytes, which
  ADR-07 and ADR-10 send to a sandboxed helper. Adds a byte limit on the wire.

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

- **One icon per controller run.** Each run owns its own item, menu, and lifetime. Several controllers mean several
  icons, each named for its controller. A crowded menu bar hides extra items with no notice, on a notched display most
  of all.
- **One shared uniterm icon, with a section per controller.** One item in the menu bar, whatever runs. The icon cannot
  carry one controller's state, so "change icon" and "tint" have to mean a badge or a row instead.
- **One icon per controller run, with a cap per run of one.** As the first option, stated as a bound. See "The bound
  on the icon".

### How the menu names its controller

UTERM-024 requires every palette row to name its controller in text uniterm draws, with the kind of program and its
PID. UTERM-022's requester header is the precedent: the script cannot style it, hide it, or put text in it.

- **A header row uniterm draws at the top of the menu**, naming the controller as pane chrome does, plus a Revoke row
  at the bottom. The controller's rows sit between. The icon's tooltip and accessibility label name the controller too.
- **A kind word on each row**, as the palette's "Controller" label. Longer rows. No Revoke in the menu.
- **Both.** The header and Revoke, plus the kind word on each row.

### What may change at run time

UTERM-024 declares commands in the controller's file only. The approval's scope is the set of keys a controller takes.
Commands and titles are data that never widen it, per UTERM-024 "What a remembered approval covers".

- **Menu rows may be added, retitled, enabled, disabled, and removed at run time. They bind no keys.** Rows take no key
  from the user, so they stay data under UTERM-024's rule and need no new approval. Rows never appear in the palette, so
  UTERM-029's flooding concern does not apply. Palette commands stay file-declared.
- **Menu rows are file-declared commands only. The script may only show, hide, retitle, and enable them.** No run-time
  declaration at all. A controller whose rows depend on its data, such as a list of recent builds, cannot express them.
- **Full run-time declaration, palette and keys included.** Reopens UTERM-024's settled scope and its approval rule
  for keys. Adds scope.

### When a menu row is live

A row in the menu bar is visible from every app. UTERM-024's rule, focus in a member pane, would make the menu dead
whenever the user works anywhere else.

- **Live while the run holds its grant and is not suspended**, whatever has focus and whichever app is in front.
- **Live only while uniterm is the active app.** Rows show disabled otherwise. Defeats the motivation, which is acting
  from another app.

### What a menu choice records

UTERM-024's event carries the command's name, the node ID of the member pane whose content had focus, and the input:
the palette or a key.

- **The input is `:menu-bar`, and the event carries no pane.** A controller that needs a pane picks its own. The event
  shape gains a nil pane, which lands in place at ScriptWire version 0.
- **The input is `:menu-bar`, and the event carries the member pane that last had focus**, or nil when none did. Gives
  a pane that the user did not choose in this act.

### While the controller is suspended

UTERM-043 suspends a controller's process, and its commands step aside. A suspended controller cannot update its icon.

- **The icon stays, drawn dimmed, and its menu shows only the header, Resume, and Revoke.** The user sees that the
  controller is suspended and can resume it from any app.
- **The icon leaves while the controller is suspended, and returns on resume.** Simple. The user loses the place they
  last saw it.

### The bound on the icon

ADR-14 P15 says every power and effect carries a bound on its targets, on how often it acts, or on the attention it
claims. A standing grant is not a bound. UTERM-075's four kinds cover keyboard, selection, opening, and questions. A
change of icon or tint is none of them.

- **A fifth UTERM-075 kind, "Attention", for icon and tint changes.** It refills like the others, and a change past it
  is refused at once with `rate-limited`. Rows and their changes are not budgeted, since they claim no attention until
  the user opens the menu. One item per run caps the targets.
- **A fixed coalescing rate, such as at most four icon changes a second, with later changes merged into the last.**
  No refusal. Changes a program's operation, which ADR-15, proposed, would forbid as a weakened action.
- **No rate bound, with a cap of one item and a cap on rows.** Relies on the cap on targets as the bound. A flashing
  icon stays possible.

### Names

The Janet spelling waits on the power and the run-time question. A sketch, to be settled with them:

```janet
(uniterm/set-menu-bar-icon {:symbol "hammer" :tint :red :tooltip "Build failed"})
(uniterm/set-menu-bar-rows [{:command :rerun :title "Rerun"}
                            {:command :open-log :title "Open Log" :enabled false}])
(uniterm/remove-menu-bar-icon)
```

## Risks

- **New ScriptWire messages, a permission kind, Janet functions, and an event input are published contracts** —
  likelihood: high, impact: medium. Mitigation: ScriptWire refuses an unknown message by name, and an unknown kind
  fails closed. See "Version skew". A Janet name never changes meaning, and a rename adds a name. The changes land in
  place at version 0, per UTERM-063.
- **An icon passes for a system icon or another app's** — likelihood: medium, impact: medium. An SF Symbol can look
  like Wi-Fi or battery, and macOS shows no owner on hover. Mitigation: depends on "The icon's source", "Tint", and
  "How the menu names its controller". The menu's first row names the controller in every option listed.
- **macOS hides the icon with no notice** — likelihood: medium, impact: low. A crowded menu bar, a notched display, or
  the user's "Allow in the Menu Bar" setting in macOS 26 hides the item. Apple says an app cannot read that setting.
  Accepted: the controller loses a convenience, not its commands, which stay in the palette.
- **macOS shows the setting under an unexpected name** — likelihood: low, impact: low. Forum reports say the menu bar
  list can name a helper bundle instead of the app. The item is created by the app process, not the script helper, so
  it should list as uniterm. M1 checks this.
- **ADR fit** — likelihood: medium, impact: high. This is the first controller-owned surface outside every window and
  pane. ADR-14 P1 and P2 define targets as windows and panes only, and P15 needs a stated bound. Mitigation: "Lifetime
  follows the run's authority" ties the item to the grant, and "The bound on the icon" and "The power that gates it"
  stay open until they meet P8 and P15. A proposal that leaves either unanswered cannot be accepted.
- **A row's action runs while the user's attention is elsewhere** — likelihood: medium, impact: low. The user chose
  the row, so the action is the user's request, as with a palette row. Accepted: the row names its controller, per
  "How the menu names its controller".

## Milestones

### M1: The icon

**Status:** NOT STARTED

- On macOS 26, a test records whether `contentTintColor` tints a template SF Symbol in a status item, and the result is
  in the As built block before any tint code is written
- A controller with the approved power shows its icon in the menu bar, and one without it is refused before any
  effect
- Changing the symbol, and the tint when "Tint" allows one, updates the icon in place
- Ending the run, revoking it, or closing the source window removes the icon at once
- A change that arrives after revocation does nothing
- A restored layout shows no icon
- The icon's tooltip and accessibility label name the controller as pane chrome does
- The icon follows light and dark menu bars
- macOS's menu bar settings list the item under uniterm's name
- An older helper and a newer app refuse each other's changed messages by name, before any effect
- A build without the new kind keeps a stored approval of it unread, and every other approval keeps working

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

## Decision Log

- 2026-11-30: Filed from two ideas in `spec/ideas.md`: "Menu bar extra: a script-driven icon" and "Menu bar extra:
  menu items that run a script's actions". The user chose a menu bar extra driven by Janet scripts, built after
  UTERM-024 with menu rows as one more place to invoke its commands.
- 2026-11-30 (new-proposal): "Lifetime follows the run's authority" and "Version skew" are settled from accepted ADRs
  and UTERM-063, which leave no other choice.
- 2026-11-30: ADR candidate (cuts across the system): a controller-owned surface outside every window and pane lives
  only as long as the run's grant, and names its controller in text uniterm draws. Undecided. A later Dock or
  notification surface would face the same question.

## References

- ADR-03: restored state never runs a program
- ADR-07: failure isolation
- ADR-08: UI responsiveness
- ADR-10: the app is unsandboxed, helpers are sandboxed
- ADR-13: outside wires stay compatible across versions
- ADR-14: a controller controls what it opened, within authenticated identity and explicit scope
- Apple Developer Forums thread 788101, on the macOS 26 "Allow in the Menu Bar" setting:
  https://developer.apple.com/forums/thread/788101
