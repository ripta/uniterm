# UTERM-076: A Controller's Menu Bar Icon and Menu

**Status:** implemented
**Created:** 2026-11-30
**Updated:** 2026-12-06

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
- [UTERM-075](UTERM-075-bound-how-often-a-controller-takes-your-keyboard-or-screen.md), for the source key the caps
  and the bucket use

## Impacts

- UTERM-024 — "Palette only, with the controller named". It says controller commands "have no menu bar item". That
  decision was about the app's main menu. This proposal adds a different surface, the menu bar extra. That decision
  now carries a note saying so.
- UTERM-024 — "Scope: what the presenter requires" and the Decision Log entry of 2026-11-15: commands are declared in
  the controller's file only. The user confirmed it on 2026-11-16. This proposal keeps it: the drop-down's clickable
  commands are declared in the file, and what the script sets at run time is layout and values. See "What a drop-down
  is built from".
- UTERM-024 — "The event model": an event gains a value field when it comes from a group or list entry. An event with
  no entry carries no such field. See "What a drop-down is built from".
- UTERM-024 — "Where the read lives": a read fails when its caller no longer holds the power to declare commands. A
  controller that holds only `:menu-bar` holds no such power, so the read accepts `:menu-bar` too. M1's rule that an
  `each-command` handler must name a declared command counts `:menu-bar` rows as declared. See "The power that gates
  it".
- UTERM-024 — M1's check that the new kind is refused without pane control stays as it is. `:menu-bar` is a separate
  kind and needs no pane control. See "The power that gates it".
- UTERM-024 — "The event model": an event carries the node ID of the member pane whose content had focus. A choice in
  the menu bar comes from no pane. See "What a menu choice records".
- UTERM-024 — "When commands are live": liveness follows focus in a member pane. A menu row needs its own rule. See
  "When a menu row is live".
- UTERM-043 — "A suspended controller's palette commands and keys": a suspended controller's commands step aside.
  Its menu bar icon and rows need the same answer. See "While the controller is stopped".
- UTERM-075 — "A budget per source bounds how often a program acts": the extra's caps and its bucket use the same
  source key. No UTERM-075 kind changes. See "How many icons" and "The bound on the icon".
- UTERM-026 — "Authority across windows": an event gains `:window` beside `:pane`. A menu choice comes from no window.
  See "What a menu choice records".
- UTERM-028 — exec drivers gain UTERM-024's commands. They gain no menu bar extra here. See "Scope".
- UTERM-029 — "Go to Slide" turned down commands declared at run time for two reasons: they would reopen UTERM-024's
  fixed registry, and a long deck would flood the palette. Run-time drop-down entries are values under a declared
  command, not commands, and they never reach the palette. Neither reason applies, and UTERM-029's decision stands.

## ADR Deviations

None. The extra is a separate power with no target, so ADR-14 P1, P2, and P4 hold as written. See "How the extra fits
ADR-14".

## Summary

A Janet controller puts an icon in the macOS menu bar, beside the clock and the system icons. It sets the icon,
changes it, and may tint it while it runs. The icon opens a menu. Choosing a row in that menu records a UTERM-024
command event, which the controller reads and acts on. The icon and its menu leave when the run's authority ends, such
as when the run ends, the grant is revoked, or the source window closes.

## Motivation

A controller has no place to show state or take a request while the user works in another app. Every surface it has
today is inside a uniterm window: its panes, the control badge, and the status bar. The user must switch to uniterm
to see that a build finished or to tell a controller to rerun it.

macOS gives every app a place for this: the menu bar extra, an `NSStatusItem`. Nothing in uniterm uses one. The app
runs with the `.regular` activation policy (`App/Main.swift:19`), and a status item works under it, so the Dock icon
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
It comes after UTERM-024 and builds on it, with the amendments to UTERM-024 listed in Impacts: its read gate, its
`each-command` rule, and its event. Accepting this proposal writes them into UTERM-024.

Rationale: Janet runs in a helper process, not in the app (UTERM-003), so a click cannot call a Janet function. The
event buffer already isolates the app from a stalled controller, per ADR-07 and ADR-08. Every way of gating the menu
needed some amendment to UTERM-024.

**Decided by:** user, 2026-11-30

### The drop-down can be as rich as a system icon's

Decision: a controller's drop-down can hold what macOS's own drop-downs hold, such as the battery icon's: a title with
a value beside it, grey status lines that are not clickable, section headings, a pick-one group whose entries show an
icon and which one is selected, a list that changes while the controller runs, and plain actions. The drop-down is
the part of this proposal that matters most.

**Decided by:** user, 2026-11-30

### Lifetime follows the run's authority

Decision: the icon and its menu exist only while the run holds its grant. They leave at once when the run's authority
ends, whatever ends it. That covers the run ending, the grant's revocation, the source window's close, a tab run's
broken link, and a peer that execs another program. A queued change after any of those does nothing. Nothing is saved with a layout, and a restore never
brings an icon back. Amended 2026-11-30; see Decision Log.

Rationale: this follows from accepted ADRs and UTERM-024 "Powers and lifecycle". ADR-14 P5 ends the grant when the
source window closes, P6 ends it on revocation in every window, and P11 checks authority at the effect boundary.
ADR-03 keeps restored state from running a program.

**Decided by:** new-proposal (from accepted ADRs), 2026-11-30

### Version skew

Decision: ScriptWire is at version 0 and stays there, per UTERM-063. The new messages land in place. The helper and
the app ship in one bundle, so either side refuses the other's first changed message by name, before any effect, and
the message says to relaunch uniterm.

The permission side follows "The power that gates it": `:menu-bar` is a new kind. An older build refuses a declared
file that names it, and keeps a stored approval of it unread, per UTERM-067. A build from before UTERM-067 reads a
store that holds it as newer, as UTERM-067 "Version skew" states. Amended 2026-11-30; see Decision Log.

**Decided by:** new-proposal (from UTERM-063), 2026-11-30

### The power that gates it

Original question: which permission gates the icon and its menu. ADR-14 P8 makes each power separate, and C1 lets an
effect that only shows or asks run with no grant. UTERM-024 M1 refuses `:controller-commands` without pane control, so
routing rows through that kind makes a menu-only controller ask for pane control it never uses.

Decision: one new kind, `:menu-bar`, for the icon and its menu, carrying its own rows. It needs no pane control. A
caller with no declared run is refused, and the error says to declare `:menu-bar`. (autonomous)

- The review lists the kind and its declared rows. A declared run is asked about the kind until it stands, as any
  declared power is (`ScriptConsent.swift:744-758`). Allow Once makes the declared kind stand for the run, as it does
  for the commands the run declares, since the review was the question. Amended 2026-12-05; see Decision Log.
- Its rows record UTERM-024 events through UTERM-024's buffer for the run.
- This amends two UTERM-024 rules, both decided by a review rather than the user. "Where the read lives" fails a read
  whose caller no longer holds the power to declare commands, so the read accepts `:menu-bar` too. M1 refuses an
  `each-command` handler that names no declared command, so rows declared under `:menu-bar` count as declared. Without
  the first, a timer holding only `:menu-bar` has every read of its Stop row failed. Without the second, its
  `each-command` handler for Stop is refused.
- A new kind follows "Version skew": an older build refuses the file and keeps a stored approval unread.

Rationale: it is the least power that works. The review shows an app-wide surface as its own power, per ADR-14 P8, and
a menu-only controller holds no pane control. Refusing undeclared callers matches UTERM-024, which gives commands only
to declared runs. A caller with no declared run has no event buffer, so its rows could record nothing it can read.

The other options lose for these reasons:

- `ask-user`'s model, no prompt for undeclared callers, would let any program that reaches the socket from a uniterm
  tab put up an icon visible from every app with no prompt. UTERM-069 admits such programs plainly
  (`ScriptUndeclared.swift:161-165`). `ask-user`'s no-prompt rule is bounded to forms inside the caller's own window,
  and the menu bar is outside every window.
- Covering the extra with `:controller-commands`, with UTERM-024's pane-control check dropped, needs no read amendment.
  But its approval's scope is the key set, per UTERM-024 "What a remembered approval covers". So a signed new version
  that adds an icon and no keys would run with no review. A new kind asks again.
- The C1 options leave the icon, or the icon and rows, out of every review. They also contradict UTERM-024's rule that
  declaring commands is a power of its own. Rows under `:controller-commands` make a menu-only controller hold pane
  control, against P8.

Every option amended UTERM-024 somewhere. Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### Scope

Original question: what this proposal covers beyond the icon and its menu.

Decision: Janet controllers from declared files only. Exec drivers (UTERM-028), packages (`controller.json`), and
direct clients (UTERM-069) get no extra here. A `controller.json` or a direct client's declaration that names
`:menu-bar` is refused, and the error says that kind of program cannot use the menu bar yet. (autonomous)

Leaves undone: a driver, a packaged controller, or a direct client has no extra until a follow-up adds it.

Rationale: the user's settled decision and the Summary name a Janet controller. This matches UTERM-024's own split,
which leaves drivers to UTERM-028 and packages to a follow-up. Drivers would bring in a second transport for every
message. Packages would reopen UTERM-024 "Packages" and bring in a descriptor change, signer and lint support, and a
skew row for the package store. Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### How many icons

Original question: one icon per run, with or without caps, or one shared uniterm icon with a section per controller.

Decision: one icon per controller run, with a cap per source and an app-wide cap. Each run owns one item, its menu,
and its lifetime. A source is the terminal session or identity UTERM-075 keys its budgets by. A run past a cap is
refused at once, and the error names the cap. A stopped controller's icon still counts against both caps.
(autonomous)

Rationale: ADR-14 P15 requires a bound on targets. Without the source cap, one script that starts many trusted runs
puts up an icon for each, limited only by ScriptListener's 32 connections (`ScriptListener.swift:13`). A shared icon
cannot carry one controller's state, which the Summary promises: "It sets the icon, changes it, and may tint it."
Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### The icon's source

Original question: SF Symbol names only, or also an image from a file or from bytes over ScriptWire.

Decision: SF Symbol names only. An untinted icon is a template, so macOS draws it in the menu bar's own color. A
tinted icon is drawn as "Tint" says. A symbol name the running macOS does not have is refused, and the error names it.
Amended 2026-11-30; see Decision Log. (autonomous)

Leaves undone: no custom glyph, such as a project logo, until a caller needs one. A symbol can still resemble a system
icon, such as Wi-Fi or battery. The menu's naming and the tooltip answer that, per Risks.

Rationale: every motivating example has an SF Symbol, and nothing outside is decoded. Image bytes would need a new
input path in `ImageDecoderHelper`, which accepts only a regular file (`ImageDecoding/SourceFile.swift:28-36`). An
image file would make a menu-only controller declare a read scope to draw a glyph. A full bitmap also allows a pixel
copy of another app's icon. Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### How the extra fits ADR-14

Original question: ADR-14 P1 and P2 define a run's targets as windows and panes, and a status item is neither. Whether
the extra is a new kind of target, a C1 effect, or something else.

Decision: a separate power with no target. ADR-14 P1 and P2 stay as written, and no ADR Deviations entry is needed.
The icon and menu are surfaces uniterm draws for the run. The run controls no window or pane through them.
(autonomous)

Rationale: UTERM-024's `:controller-commands` is the precedent. It is a declared power whose rows uniterm draws, and
it targets nothing. ADR-14 P8 says the powers it lists are separate. It does not say no other power exists, and
neither UTERM-024's commands nor UTERM-022's `ask-user` amended it. Reading the extra as a target would amend P2 and
change no behavior, since the caps and lifetime are settled anyway. C1 no longer applies, since "The power that gates
it" made `:menu-bar` a declared power. The "no deviation" reading holds only because "The bound on the icon" gives
P15 a real bound. Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### A run with no window

Original question: `ControllerRun.window` is optional (`ControllerIdentity.swift:384`), and `post-status` refuses a
windowless external run (`ScriptHost.swift:570`). Whether the extra does the same.

Decision: allow it. A run with no window may show the extra. The extra ends when the run's authority ends, per
"Lifetime follows the run's authority". (autonomous)

- A declared Janet file started from Terminal.app or launchd is admitted with no window
  (`ScriptControllers.swift:415-420`), so this case exists today.
- Once such a run opens a pane, that window is its one window, and closing it ends its authority
  (`ScriptSources.swift:135-153`). The extra ends with it.
- The user can revoke a windowless run from Controllers & Permissions, which lists every live run.

Rationale: `post-status` refuses because a status line needs a window to land in. The extra needs none. Refusing would
make a build watcher declare pane control and open a pane, or ask a question it does not need, only to get a window.
The first contradicts "The power that gates it". Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### What a drop-down is built from

Original question: the battery icon's drop-down holds a title with a value, grey status lines, section headings, a
pick-one group with icons, a changing list, and actions. Whether the file declares the layout, and what the script
sets at run time. This replaces "What may change at run time", which gave a script only clickable rows under declared
commands.

Decision: the file declares only what can be clicked, as `:commands` under `:menu-bar`. The script sets the rest of its
drop-down while it runs, in one call that replaces its whole part of the drop-down. The user chose this from a mock of a
build watcher's drop-down. Amended 2026-11-30; see Decision Log.

```
[uniterm icon] Build Watcher                 uniterm's lines
  declared file dev.example.watcher
--------------------------------------
Build Watcher                  Failing       the script's title and value
Last run: 2 minutes ago                      grey status line
--------------------------------------
Rerun                                        action
--------------------------------------
WATCH MODE                                   section heading
✓ [symbol] On Save                           pick-one group
  [symbol] On Commit
--------------------------------------
RECENT BUILDS                                changing list
#41 passed
#40 failed
--------------------------------------
[uniterm icon] Revoke Build Watcher          uniterm's line
```

- The script's part is built from a closed set of elements: a title with a value, a status line, a section heading, a
  separator, an action, a pick-one group, and a list. Each maps to a native menu element: a section header, a badge
  value, a disabled item, and a select-one group.
- Each element's kind comes from a struct key, such as `:status`, `:heading`, or `:choices`. A struct with two kind
  keys is refused, and so is any bare string other than the separator's spelling.
- An action, a pick-one group, and a list each name a command the file declares. Choosing an action records that
  command's event. Choosing a group or list entry records it with the entry's string value.
- Entries may carry an SF Symbol, as a template with no tint. A symbol the running macOS lacks is refused. Entries never
  carry a subtitle.
- Every element counts against the row cap. Titles and status text are neutralized and bounded as palette titles are.
- Nothing from the drop-down reaches the palette.
- Before the script's first call, the drop-down holds only uniterm's lines.
- The newest layout applies at most once per run-loop turn, so a script that sends layouts in a tight loop never stalls
  the main thread.
- An event that carries no entry carries no value field, so an older helper never sees one. This adds a value field to
  UTERM-024's event. See Impacts.

Leaves undone: an entry cannot show another app's own icon, as the battery list shows WezTerm's. A controller could
declare one generic command and route every entry through it, so the review then shows one name. That is no worse
than UTERM-024's rule, under which titles are unreviewed data.

Rationale: the approval covers the bare kind, so a declared layout would guard nothing after the first review, and a
list's entries carry any text anyway. Declaring the clickable commands keeps the user's 2026-11-16 confirmation that
commands are declared in the file, UTERM-029's decision, and `each-command`'s guard against handlers that name no
declared command. Declaring nothing would reopen all three. One call that replaces the whole part needs no show, hide,
or retitle rules. Converged in 1 pass.

**Decided by:** user, 2026-11-30

### Pick-one groups

Decision: the script sets which entry of a pick-one group is selected. Choosing an entry records its event and moves
nothing. The checkmark moves when the script's next layout selects the entry. (user)

Rationale: the drop-down closes on the click, and a live script has moved the checkmark long before the user reopens
it. A checkmark that moved at once would show a mode the controller had not applied, and the script's next refresh
would snap it back until the script read the event. uniterm gives each group entry its own action, or resets every
entry's state from the layout, so AppKit never moves the checkmark on its own.

**Decided by:** user, 2026-11-30

### The bound on the icon

Original question: ADR-14 P15 needs a bound on how often the icon or tint changes. UTERM-075's four kinds cover none of
them.

Decision: hold the newest over-budget state for each icon, spending turns from a bucket per source, over the extra's
whole visible state: whether the icon shows,
its symbol, and its tint. (autonomous)

- Putting up the icon and each change spend one turn from a bucket per source, keyed as "How many icons" keys its
  caps. The bucket is app-wide, since a run may have no window.
- Each icon keeps its own held state. A change past the budget merges into that icon's newest held state, and the call
  succeeds at once. When the bucket refills, the held icons apply in the order their changes arrived, one per turn.
- A held put-up takes its cap slot at the call, so held put-ups never show past a cap.
- A script's removal applies at once, spends nothing, and cancels any held put-up.
- uniterm's own removal, when the run's authority ends, stays immediate, and drops any held state.
- A new run from the same source draws on the same bucket.
- Rows and items are not budgeted. They claim no attention until the user opens the menu.

Rationale: this follows UTERM-047 "Hold a source's newest over-budget post". The icon always ends on the controller's
latest state. A refused change would leave a stale icon: a test watcher's green after a red would be lost unless every
script retried. Budgeting changes alone would leave a remove-and-put-up loop unbounded, and the menu bar is visible
over every app. A fifth UTERM-075 kind would refuse, and would amend the user's UTERM-075 decision "A command counts
only when it takes the keyboard or changes the selection". No rate bound would leave a flashing icon, against P15.
UTERM-047's store lives in one window's status center, so this needs a bucket of its own. Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### Tint

Original question: no tint, a fixed set of named colors, or any color. The original idea marked tinting as tentative.

Decision: a fixed set of named colors, such as `:red`, `:orange`, `:yellow`, and `:green`. Each maps to the matching
dynamic system color. An untinted icon stays a template. The icon's accessibility value names the tint. Amended
2026-12-05; see Decision Log. (autonomous)

- A tinted icon is the symbol drawn in its color through a palette symbol configuration, as a non-template image.
  uniterm redraws it when the menu bar's appearance changes. M1's check on the real screen picked this route. The
  status button's `contentTintColor` on a template symbol drew no color in the menu bar, and a palette-configured
  non-template symbol drew its color there.
- A probe on macOS 26.7.3 rendered a status item's button offscreen. With a template `hammer` symbol,
  `contentTintColor` set to `systemRed` drew the same pixels as no tint, none of them red. A palette configuration in
  `systemRed`, as a non-template image, drew red in the status item. M1's capture of the real menu bar on a light bar
  agrees: the template route added no red pixels, and the palette route added 228.

Rationale: the Summary promises that a controller "may tint" its icon, and the build watcher's failure is the
motivating case. A closed set of dynamic system colors follows light and dark menu bars and limits copies of another
app's brand color. It does not stop a script from matching a system color, since `:orange` is the system's orange.
That costs a false alarm at worst, and the menu's header names the controller. Any color adds only brand-color
mimicry and loses light and dark adaptation. No tint is fully robust, but it strikes the Summary's promise. A symbol
swap still carries a failure without tint. Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### When a menu row is live

Original question: UTERM-024's rule, focus in a member pane, would make the menu dead whenever the user works in
another app, and a menu-only run has no member pane.

Decision: a row is live while the run holds its grant and is not stopped, whatever has focus and whichever app is in
front. Choosing a row brings nothing forward. Suspension is judged by the same observed state the palette uses.
(autonomous)

Leaves undone: a row such as Open Log opens its pane behind the app the user is in, since a program's `open-pane` never
activates uniterm. The user switches to uniterm to see it, one step.

Rationale: this is how every macOS status-item menu behaves. Bringing uniterm forward on every choice pulls the user
out of their app for Stop or Rerun. A per-row field that brings uniterm forward would add a declared field and a review
line, and a windowless run has no window of its own to bring forward. Live only while uniterm is active defeats the
Motivation. Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### What a menu choice records

Original question: UTERM-024's event carries the command's name, the member pane whose content had focus, and the
input. A choice in the menu bar comes from no pane.

Decision: the input is `:menu-bar`, and the event carries no pane and no window. Both fields are absent on the wire,
as the item value is when there is no item. A controller that needs a pane picks its own. (autonomous)

Rationale: the event records only what the user's act chose. Filling in the member pane that last had focus would pass
hidden state from an earlier act, which the project's rule on applet attributes forbids. It would also always be empty
for a menu-only run, which has no member pane. A controller that needs context puts it in an item's value. A handler
shared with palette events tells the two apart by `:input`. Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### How the menu names its controller

Original question: UTERM-024 requires every palette row to name its controller in text uniterm draws, with the kind of
program and its PID. Whether the menu does that with a header, a kind word on each row, or both.

Decision: a header uniterm draws at the top of the drop-down, naming the controller as pane chrome does. The script's
own title and value come below it, then the rest of the script's part. A "Revoke <name>" line at the bottom revokes
this run only, with the reach subtitle the badge, tab menu, and palette show. Separators set uniterm's lines apart. The
icon's tooltip and accessibility label name the controller too. The user chose this from the build watcher mock.
The header and the Revoke line draw the name bounded: the script's name is cut past 24 scalars and the verified ID
past 52, in the middle, and the kind word and the PID always show. The full name is their tooltip and accessibility
label. Amended 2026-11-30 and 2026-12-05; see Decision Log. (addition)

- uniterm's header and Revoke line carry uniterm's app icon, a bitmap. Script entries may carry only SF Symbols and
  never a subtitle, so no script line can copy the look of uniterm's.
- uniterm's lines keep their order while the drop-down is open, whatever the script changes.
- The header names a windowless declared run by its kind and verified ID, as pane chrome names it: "<name>, external
  declared file <id> (PID n)". See [the fixed bug](../bugs/20261130-external-declared-run-chrome-shows-unverified-name.md).

Rationale: the menu belongs to one controller, so one header names it wherever the menu is read. A kind word on each
row names only the kind, so two runs' menus read the same, which fails UTERM-024's rule. A windowless run has no pane
and so no badge. Without the Revoke row, revoking it takes switching to uniterm and opening Controllers & Permissions.
The Revoke row is a new entry point for revocation, so it is tagged as an addition. "Revoke All Controllers" acts on a
pane, which the menu has none of. With the script's title on top, a script could title itself "Wi-Fi" and read like a
system panel before the user reached uniterm's line. UTERM-022 keeps a form's title below uniterm's header for the same
reason. Converged in 1 pass.

**Decided by:** user, 2026-11-30

### While the controller is stopped

Original question: a stopped controller cannot update its icon, and its commands step aside under UTERM-043. Whether
the icon stays, drawn dimmed, or leaves until the controller runs again.

Decision: the icon stays, and uniterm draws it dimmed from the stop state it observes. The user chose this at the
review gate. (addition)

- The tooltip and the accessibility value say the controller is stopped.
- The drop-down shows uniterm's header, a line saying the controller is stopped, and the Revoke line. The script's
  whole part steps aside, its title and status lines included, as UTERM-043 steps palette commands aside. Amended
  2026-11-30; see Decision Log.
- The line names a shell and `fg` only when the run has a terminal to resume it in. A run started by launchd has none.
- uniterm's dim spends none of the run's turns. It has its own bound: it shows only once a stop has held for a short
  dwell, and it flips at most once per interval.
- A held state that applies while the run is stopped keeps the dim over the new symbol and tint.

Leaves undone: a run reached through a forwarded socket shows as running, per UTERM-043 "Leaves undone". Its rows stay
live, and their events wait in the buffer until it resumes.

Rationale: every run that can hold `:menu-bar` is a declared file the user started, and uniterm suspends only its REPL
helper (`ScriptSuspension.swift:22-26`). So every stop is a stop by the shell or a signal, and there is no Resume row
to offer. The stop watch covers every connection, a windowless one included, so uniterm knows the state for every icon.
An icon that left while stopped would hide the state, lose the menu's Revoke, and still hold a cap slot. A program that
stops and continues itself would also make it appear and vanish faster than the bucket could see. An icon left
undimmed shows a stale tint as current until the user opens the menu. The dim and the stopped line are new uniterm
state shown outside every window, so the entry is tagged as an addition. Converged in 1 pass.

**Decided by:** user, 2026-11-30

### Names

Original question: the Janet and declaration spelling, which waited on the power and the run-time question.

Decision: the clickable commands are `:commands` entries under `:menu-bar`, in UTERM-024's entry shape. One Janet call
sets the icon, and one sets the script's part of the drop-down, each replacing what it sets whole. An entry's value is
a string. Amended 2026-11-30 and 2026-12-05; see Decision Log. (autonomous)

```janet
(declare-permissions {:id "dev.example.watcher" :name "Build Watcher"}
  {:kind :menu-bar
   :commands [{:name :rerun :title "Rerun"}
              {:name :mode :title "Watch Mode"}
              {:name :open-build :title "Recent Builds"}]})

(uniterm/set-menu-bar-icon {:symbol "hammer" :tint :red})
(uniterm/set-menu-bar-menu
  [{:title "Build Watcher" :value "Failing"}
   {:status "Last run: 2 minutes ago"}
   :separator
   {:action :rerun}
   :separator
   {:heading "Watch Mode"}
   {:choices :mode :selected "save"
    :entries [{:title "On Save" :symbol "square.and.arrow.down" :value "save"}
              {:title "On Commit" :symbol "arrow.triangle.branch" :value "commit"}]}
   :separator
   {:heading "Recent Builds"}
   {:list :open-build :entries [{:title "#41 passed" :value "41"} {:title "#40 failed" :value "40"}]}])
(uniterm/remove-menu-bar-icon)
```

- An entry under `:menu-bar` takes no `:keys` field.
- A name repeated inside one kind is refused, as UTERM-024 M1 refuses it. A name may appear under both `:menu-bar` and
  `:controller-commands`, each with its own title. See "A name in both the palette and the drop-down".
- `set-menu-bar-icon` puts up the icon and replaces its symbol and tint. An omitted `:tint` means no tint.
- `set-menu-bar-menu` replaces the script's whole part of the drop-down. An action, a group, or a list that names no
  declared `:menu-bar` command is refused, and the drop-down stays as it was.
- An event from a choice reads `{:name :open-build :input :menu-bar :value "41"}` through UTERM-024's reader. The
  helpers spell the command's key `:name`, as every event does.
- The script's part belongs to the run, not to the icon. `remove-menu-bar-icon` keeps it, and the next icon shows it.
  It goes when the run's authority ends. A layout set before any icon shows when the icon goes up.
- An entry's `:value` is a string within a byte bound. A longer value is refused, never cut. Values are not
  neutralized, since that would change them.

Rationale: one entry shape shares UTERM-024's converter, its keyword typing, its repeat check, and its lint. Two calls
map onto the bucket: only `set-menu-bar-icon` and the put-up spend turns, and the drop-down call never does, since the
user sees the drop-down only after opening it. Each call replaces what it sets, since a Janet struct cannot hold nil,
so a patch could not clear a field. A data value would not survive the wire: a keyword is written as a JSON string
(`CJanet/uniterm_janet.c:1219-1226`), and comes back as a string, so `(case (ev :value) :build-41 ...)` would never
match. A string key into the script's own table carries any context. Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

### A name in both the palette and the drop-down

Original question: a presenter wants Next Slide in uniterm's command palette and in its drop-down. Each clickable
thing has an internal name, such as `:next-slide`, which the script's code matches on. The user sees only its title.
Whether one name may be declared under both `:controller-commands` and `:menu-bar`, and with what title.

Decision: a name may appear under both kinds, each entry with its own title. Both send the same event, so one handler
runs, and the event's `:input` says which place sent it. A name still may not repeat within one kind.

```janet
  {:kind :controller-commands
   :commands [{:name :next-slide :title "Next Slide" :keys [:right]}]}
  {:kind :menu-bar
   :commands [{:name :next-slide :title "Next"}]}
```

Rationale: a controller's titles are its author's text, not uniterm's wording, so ADR-17 does not govern them. The user
narrowed ADR-17 to say so. Each kind's list stays independent, which needs no special rule. A single shared title would
have needed three: a drop-down entry with no title of its own, a repeat check that lets one case through, and a title
read from the palette entry before that permission is approved.

**Decided by:** user, 2026-11-30

### What a remembered `:menu-bar` approval covers

Original question: UTERM-024 makes the key set the scope of a `:controller-commands` approval, and treats commands and
titles as data. Nothing said what a stored `:menu-bar` approval covers, so a signed new version that adds rows might or
might not ask again. Added by this review.

Decision: the kind alone is the scope. Rows, their titles, and items are data the review shows, and they never widen
the approval. (autonomous)

- Under Trust This Identity, a signed version that adds, removes, or retitles rows reuses the approval. A version that
  adds `:menu-bar` asks again.
- The stored permission is the bare kind, with no rows in it. Otherwise the policy's default rule, that a kind covers
  only an equal kind (`ControllerPolicy.swift:236`), would turn this into an exact match and ask again on every retitle.
- The review says the kind covers an icon and a menu of rows, even when the file declares none.
- A later change that lets a row do more than record an event raises the kind's edition, per UTERM-063 and ADR-14 P10.

Leaves undone: a signed version's new commands meet no review, as new commands do under UTERM-024. The review shows
every command of the version the user reviewed.

Rationale: a row records an event in the run's own buffer and grants nothing. A version could already show any row
text through items under an approved command. Identity trust never reviews code, so what a new row does, the code could
do without it. Making the row-name set the scope would ask again on a change that grants nothing, which trains the
habitual approval UTERM-024 names as the harm. A bound on the declared command count bounds nothing, since one
command's list fills any number of entries, and the row cap already bounds them. Converged in 1 pass.

**Decided by:** proposal-reviewer (autonomous), 2026-11-30

## Design Decisions (Open)

None.

## Risks

- **New ScriptWire messages, the `:menu-bar` kind and its stored approvals, Janet functions, and an event input and
  value field are published contracts** — likelihood: high, impact: medium. Mitigation: ScriptWire refuses an unknown
  message by name. An older build refuses a file that names the kind and keeps a stored approval of it unread. See
  "Version skew". A Janet name never changes meaning, and a rename adds a name. The changes land in place at version 0,
  per UTERM-063. A later change in what a row can do raises the kind's edition.
- **An icon passes for a system icon or another app's** — likelihood: medium, impact: medium. An SF Symbol can look
  like Wi-Fi or battery, and macOS shows no owner on hover. Mitigation: the icon is an SF Symbol in a closed set of
  tints, so no bitmap can copy another app's icon. The menu's header names the controller in text uniterm draws, and
  the tooltip and accessibility label are uniterm's. Until the user hovers or opens the menu, the icon itself names no
  owner.
- **macOS hides the icon with no notice** — likelihood: medium, impact: medium. A crowded menu bar, a notched display,
  or the user's "Allow in the Menu Bar" setting in macOS 26 hides the item. Apple says an app cannot read that setting.
  A menu-only controller has no member pane, so its rows are not in the palette either. A hidden icon then leaves Stop
  or Rerun reachable nowhere. Mitigation: M1 checked the crowded bar on the real screen. macOS places the icon's window
  off every screen, and uniterm posts a status line naming the controller whose icon macOS hid. M3 checked only a crowded
  bar that moved the icon off screen. The user runs the notch case that stays on screen and the "Allow in the Menu Bar"
  setting, which need the user's own display and settings. M3's As built block lists them. Apple's forum answer says an
  app cannot read that setting. Where uniterm cannot tell, the user still revokes the run from Controllers &
  Permissions, and a controller that also opens panes can declare its commands for the palette. Amended 2026-12-06; see
  Decision Log.
- **The design rests on accepted proposals that are not built** — likelihood: medium, impact: medium. UTERM-024,
  UTERM-026, UTERM-028, UTERM-032, UTERM-043, and UTERM-075 may change as they are built. Mitigation: each is a
  dependency or an impact here. A change to its event shape, liveness, suspension state, or source key updates this
  proposal before it is built.
- **UTERM-024 is built before this proposal** — likelihood: medium, impact: low. This proposal amends UTERM-024's
  read gate, its `each-command` rule, and its event shape. Mitigation: the amendments are written into UTERM-024 itself,
  with a Decision Log entry there, so whoever builds UTERM-024 first builds them.
- **A tinted icon reads poorly on one menu bar appearance** — likelihood: medium, impact: low. On the palette route, a
  tinted icon is a non-template image, so macOS does not adapt it, and a color can lose contrast on a light or dark bar. Mitigation:
  each name maps to a dynamic system color that uniterm redraws on an appearance change. M1 captured the light bar, and
  M2 captured the open-menu state. The user captures the dark bar and the wallpapers, as M3's As built block lists. No
  result is recorded yet. Amended 2026-12-06; see Decision Log.
- **macOS shows the setting under an unexpected name** — likelihood: low, impact: low. Forum reports say the menu bar
  list can name a helper bundle instead of the app. The item is created by the app process, not the script helper, so
  it should list as uniterm. The user checks this, as M3's As built block lists. No result is recorded yet. Amended
  2026-12-06; see Decision Log.
- **ADR fit** — likelihood: low, impact: high. This is the first controller-owned surface outside every window and
  pane. Its fit rests on reading ADR-14 P8's list of powers as not exhaustive. Mitigation: UTERM-024's commands and
  UTERM-022's `ask-user` are powers P8 does not name, and neither amended ADR-14. "Lifetime follows the run's
  authority" ties the item to the grant, and "The bound on the icon" and "How many icons" meet P15.
- **A row's action runs while the user's attention is elsewhere** — likelihood: medium, impact: low. The user chose
  the row, so the action is the user's request, as with a palette row. Accepted: the row names its controller, per
  "How the menu names its controller".

## Milestones

### M1: The icon

**Status:** DONE

Amended 2026-12-05; see Decision Log.

- A check on the real screen records whether uniterm can tell that a crowded menu bar hid its icon. The result is in
  the As built block. Where it can tell, hiding the icon posts a status line naming the controller whose icon macOS
  hid. The notched display and the "Allow in the Menu Bar" setting are M3's
- Before any tint code, a check on the real screen records whether `contentTintColor` tints a template symbol in a
  status item, and whether a palette-configured non-template symbol shows its color there. It covers the menu bar's
  appearance at the time of the run. The result, and the mechanism it picks per "Tint", is in the As built block. The
  other appearance, and light and dark wallpapers through the translucent bar, are M3's
- A controller that holds `:menu-bar` shows its icon in the menu bar, with no pane control. A declared run without the
  kind, and a caller with no declared run, are refused before any effect, and the error says to declare `:menu-bar`
- A `controller.json` or a direct client's declaration that names `:menu-bar` is refused, and the error says that kind
  of program cannot use the menu bar yet
- A run past the per-source cap or the app-wide cap is refused at once, and the error names the cap. A stopped
  controller's icon counts against both, and so does a held put-up, from the call on
- A symbol name the running macOS does not have is refused, and the error names it
- Changing the symbol or the tint updates the icon in place
- Ending the run, revoking it, closing the source window, breaking a tab run's link while its window stays open, and a
  peer that execs another program each remove the icon at once. A run that asks again as external shows no icon until
  it puts one up again
- A change that arrives after revocation does nothing
- A restored layout shows no icon
- The icon's tooltip and accessibility label name the controller by its kind and verified ID, as the menu's header
  does, for a windowless declared run too
- An untinted icon is a template and follows the menu bar's color. A tinted icon shows its named color, and redraws
  when the menu bar's appearance changes. The icon's accessibility value names its tint. The icon on a dark menu bar
  is M3's, and the icon while the menu is open is M2's, since M1 has no menu
- A run with no window shows its icon. Its icon leaves at once when the window it later opens closes
- Putting up the icon and each change spend one turn from the source's bucket. A burst past the budget shows only its
  newest state, at the next refill, and every call in it succeeds. Two runs from one source that both go over budget
  each end on their own newest state. A put-up, remove, put-up burst shows at most one
  put-up per refill. A new run from the same source draws on the same bucket. The burst and refill are named constants
- A script's removal applies at once and cancels a held put-up, which frees its cap slot. A held state is dropped, and
  its slot freed, when the run's authority ends
- A change to an icon that already has a held state merges into that state, even when a turn is free, and keeps the
  icon's place in the apply order. No icon's held state waits behind another's indefinitely
- An older helper and a newer app refuse each other's changed messages by name, before any effect
- A build without `:menu-bar` keeps a stored approval of it unread, and every other approval keeps working

**As built:**

- The tint check on the real menu bar picked the palette route. On a light menu bar, a template symbol with
  `contentTintColor` set to red added no red pixels, and a palette-configured non-template symbol added 228. The test
  attaches a capture of each. It runs on whichever appearance the system has, so it never changes the user's settings.
- uniterm can tell that a crowded menu bar hid its icon. macOS places the icon's window off every screen, and posts no
  notification that the icon's window observers see. uniterm checks each live icon every 2 seconds, and on the window
  notifications it gets. The status line is bounded as program lines are, one per interval with a folded count.
- The notched display, the "Allow in the Menu Bar" setting, the settings list's name for the item, the dark menu bar,
  and the wallpapers through the translucent bar need the user's display and settings. They moved to M3. See Decision
  Log.
- The open-menu check moved to M2, since M1 has no menu. The icon has a tooltip, an accessibility label, and a tint
  value, and nothing else to click.
- `:menu-bar` holds no rows in M1. A declaration that gives it `:commands` is refused as one that takes none, and M2
  reads them.
- The caps are 3 icons for a source and 10 for the app. The bucket is the program budgets' size, 6 turns refilling one
  every 10 seconds. A call that sets the state the icon already holds spends nothing. The reply is `{:outcome shown}` or
  `{:outcome held}`, and a removal answers `removed` or `none`.
- A source window's close removes the icon of a run in it at once, without waiting for its connection to close.
- The tints are `:red`, `:orange`, `:yellow`, `:green`, `:blue`, and `:purple`.

### M2: The menu

**Status:** DONE

Amended 2026-12-05; see Decision Log.

- Choosing a row records a UTERM-024 event with the `:menu-bar` input, and the controller's read returns it
- The menu names the controller in text uniterm draws, and the controller cannot style or remove it
- Entries work while another app is in front, and choosing one brings nothing forward. An entry is live by the same
  observed suspension state the palette uses
- A menu event omits `:pane` and `:window` on the wire, and its `:input` is `:menu-bar`
- uniterm's header sits at the top and names a windowless declared run by its kind and verified ID. The bottom line
  reads "Revoke <name>", carries the reach subtitle the badge shows, and revokes this run only. Both carry uniterm's app
  icon. A script entry carries no subtitle and no image but an SF Symbol
- Ending the run, revoking it, closing the source window, breaking a tab run's link, and a peer exec each remove the
  drop-down, and choosing a stale entry after each records nothing
- A rendered drop-down shows the script's title with its value on the right, grey status lines, section headings, a
  pick-one group with a checkmark and a symbol per entry, a list, and actions. Its look is reviewed against the
  battery icon's drop-down
- `set-menu-bar-menu` replaces the script's whole part, while the drop-down is closed and while it is open. Before the
  first call, the drop-down holds only uniterm's lines. A tight loop of calls applies at most one layout per run-loop
  turn, and the main thread never stalls on it
- An element's kind comes from its struct key. A struct with two kind keys, a bare string other than the separator's
  spelling, an action or group or list that names no declared `:menu-bar` command, and a layout past the row cap are
  each refused, and the drop-down stays as it was. `set-menu-bar-menu` spends no turns
- Choosing an action records its command's event with no value field. Choosing a group or list entry records the
  command's event with the entry's value, exactly as set. A value over its byte bound is refused, never cut
- Choosing a pick-one entry moves no checkmark. The checkmark moves only when the script's next layout selects the
  entry, and AppKit never moves it on its own
- Nothing from the drop-down appears in the palette
- Every string the script shows is neutralized and bounded, as UTERM-024 requires of palette titles: the title and its
  value, status lines, headings, and every entry's title
- Each entry of a pick-one group or a list counts as one row against the row cap
- A layout holds at most one title element, which shows directly under uniterm's header. A second title is refused,
  and the drop-down stays as it was
- A pick-one group whose selected value matches none of its entries shows no checkmark
- The stopped line carries uniterm's app icon, as the header and Revoke line do
- An entry under `:menu-bar` that has `:keys` is refused, and so is a declaration with more commands than the bound
- A name declared under both `:controller-commands` and `:menu-bar`, with a different title in each, shows each title
  in its own place. Choosing it in either place, or pressing its key, runs the same `each-command` handler, and the
  event's `:input` names the place. A name repeated within one kind is refused
- A stalled controller never delays opening the drop-down
- uniterm's header and Revoke line keep their order while the drop-down is open, whatever the script changes
- A controller that holds only `:menu-bar`, and no `:controller-commands`, reads its events and can use `each-command`
  handlers for its commands
- Under a trusted identity, a signed version that adds, removes, or retitles `:menu-bar` commands runs without review.
  A version that adds the kind asks again. The stored permission is the bare kind. The review says the kind covers an
  icon and a drop-down
- A stopped controller's icon stays dimmed, tinted or not, and spends no turns for it. A run that stops and continues
  itself flips the dim at most once per interval. Its drop-down shows uniterm's header, the stopped line, and Revoke,
  and the script's whole part, title and status lines included, steps aside. The line names `fg` only for a run with a
  terminal
- A held state that applies while the run is stopped keeps the dim
- A tinted icon shows its named color while the drop-down is open, on the menu bar's appearance at the time of the
  run, and a capture of the real menu bar shows it
- A pending read fails as ended on run end, revocation, or a lost binding

**As built:**

- Commands are kept for two places, the palette and the menu bar. `:menu-bar` carries its commands in a declaration,
  and its stored form is the bare kind, so a trusted identity covers every version's commands. The palette, the keys,
  and the stale-command checks see only the palette's commands. The read's command list is the union of both places,
  each name once. A menu choice is checked against the menu bar's commands alone, so a palette-only name cannot be
  chosen from the menu, and a menu-only name never reaches the palette.
- Allow Once makes a declared `:menu-bar` stand for the run, so a menu-only run registers its commands and reads.
  M1's per-call prompt for the kind is reached only when a review left the kind out.
- A menu event has `:name`, `:input` `:menu-bar`, and no `:pane` or `:window`. It has `:value` only for an entry. The
  wire reply omits each absent field. The Janet reader returns the same struct, with `:value` a string.
- `set-menu-bar-menu` is wire call 26. The shim refuses a keyword where a value or a selection is a string, since the
  JSON writer would turn `:41` into `"41"`. The app reads the layout as a closed set of elements and refuses the
  first broken rule. The call replies `{:outcome replaced}` and spends no turns.
- The row cap is 64, with each entry counted in place of its group or list. Text and a value are at most 256 bytes, and
  a layout at most 32 KiB as JSON. The presenter neutralizes text and cuts it to the palette's 120 scalars.
- The newest layout applies once for each run-loop turn, in every common run-loop mode, so it applies while a menu is
  open. The layout belongs to the run. A script's removal keeps it, and the end of the run's authority drops it.
- The stop dim spends no turns. A stop must hold 1 second before the icon dims, and the dim flips at most once every 5
  seconds. The presenter fades the icon to 40 percent for either tint route and says stopped to the tooltip and the
  accessibility value. The stopped line names `fg` only when `proc_pidinfo` finds a controlling terminal for the run.
- uniterm's header and Revoke line are items made once for each icon. The script's items come and go between them. The
  Revoke line revokes the run through the call the Controllers window uses. A title shows directly under the header
  whatever its place in the layout, as a view with the value on the right.
- `:separator` and the string `"separator"` read alike on the wire, since the JSON writer spells a keyword as a string.
- The real-screen captures are in `.build/menu-bar-captures/`, named `m2-`. The tinted icon drew 228 red pixels
  closed and 236 with its drop-down open, on a light menu bar. The stopped icon drew none at 40 percent, against 228
  running. The open-menu capture on a dark bar is M3's. The battery item's drop-down is captured beside ours.
- The drop-down's width is bounded. The header and the Revoke line are drawn from the controller's name in parts. The
  script-chosen name is cut in the middle past 24 scalars, and the verified ID past 52. The kind word and the PID
  are never cut, and the worst case stays under the palette's 120 scalars. An ordinary ID, such as
  `dev.example.watcher`, is drawn whole. The full name is the tooltip and the accessibility label of both lines and
  of the icon.
- The stopped line does not repeat the name, since the header above it names the controller. The palette keeps the
  forms that carry the name.
- A choice made during the 1 second a stop must hold before the icon dims is dropped while the rows still show. The
  host judges a choice by the observed stop state the palette uses, and the drop-down follows it after the dwell.
- A group or list with no entries counts as one row against the cap.
- Version skew: an older app refuses call 26 by name before any effect. An M1 build refuses `:commands` under
  `:menu-bar`, since it takes none. `:pane` and `:window` are absent from a menu event on the wire, so an older reader
  never sees one.
- The UI test cannot read a checkmark through the accessibility tree, so the checkmark is proved in the package test on
  the real `NSMenu` and in the capture.

### M3: Real-screen checks left to the user

**Status:** DONE

Amended 2026-12-05; see Decision Log.

These checks need the user's own display and System Settings. M3 needs M1 and M2, since its last step reads M2's
open-menu captures. No test can run them, and no test changes the system's
appearance or settings. Each result goes in the As built block. Steps 1 to 3 use the committed example
`examples/menu-bar/menu-bar-icon.janet`. Run it from a uniterm tab at the root of the repository with `uniterm run
examples/menu-bar/menu-bar-icon.janet`. The first run asks in Window > Pending Requests, so choose Allow for This Run.
A red hammer shows in the menu bar until Control-C ends the script.

- On a display with a notch, the user runs the example after filling the menu bar with other status items until the
  hammer would sit under the notch. The user looks for the hammer, and for a status line that starts with "macOS hid the
  menu bar icon of Menu Bar Icon Example". The line is longer, since it goes on to name the controller by kind and ID. The As built block records whether the hammer was hidden under the notch, and
  whether the line appeared. The user can also run `make test-app-select
  UI_TESTS='MenuBarUITests/testAnIconMacOSHidesPostsAStatusLineNamingTheController'` on that display and read its
  capture
- With the example's icon up, the user turns off uniterm's switch under "Allow in the Menu Bar" in System Settings >
  Menu Bar. The user looks for the hammer to leave, and for the same status line. The As built block records whether
  the line appeared. It records that uniterm cannot read the switch, if none did
- With the example's icon up, the user opens System Settings > Menu Bar and finds the item in its list. The As built
  block records the name the list shows for it, and whether that name is uniterm's
- With macOS set to the appearance the M1 run did not have, the user runs `make test-app-select
  UI_TESTS='MenuBarUITests/testOnlyAPaletteSymbolShowsItsTintOnTheRealMenuBar'` and reads its captures. The As built
  block records the pixel counts it prints and whether the palette symbol's color reads clearly on that bar. The user
  repeats it with a light wallpaper and a dark wallpaper under the translucent bar
- On the same appearance, the user runs `make test-app-select UI_TESTS='MenuBarUITests'` and reads three captures. From
  `testATintedIconKeepsItsColorWhileTheDropDownIsOpen` the As built block records the red pixel counts it prints, closed
  and open, and whether the icon's color reads clearly while its drop-down is open. From
  `testTheDropDownRendersLikeASystemMenu` it records whether the drop-down reads like the Battery item's, beside that
  capture, on this bar. From `testAStoppedControllersIconDimsAndItsMenuSaysSo` it records whether the dimmed icon and the
  stopped drop-down read clearly on this bar

**As built:**

- Step 1, the notch, was run on 2026-12-06 on this machine's built-in 16-inch Liquid Retina XDR display, 3456 x 2234.
  The display has a notch. The appearance was light. The run was `make test-app-select
  UI_TESTS='MenuBarUITests/testAnIconMacOSHidesPostsAStatusLineNamingTheController'`, and it passed.
- The `crowded-light` capture shows the bar filled with filler items. The red hammer is not visible anywhere on the
  bar. The test asserts that the icon's frame has a minX below 0. That means the icon sits off every screen. It does
  not sit under the notch.
- The status line "uniterm: macOS hid the menu bar icon of Synthetic Menu Icon, declared file ... (PID ...)" appeared
  in the terminal pane's status bar. On this run, macOS moved the icon off screen and uniterm posted the line.
- This run did not see an icon that macOS leaves at an on-screen position behind the notch. Whether uniterm detects
  that case is left to the user.
- The M1 and M2 captures and this run were all light. M1's and M2's As built blocks record light bars, such as "on a
  light menu bar" in M2. On 2026-12-06 the coordinator read `defaults read -g AppleInterfaceStyle` and `defaults read
  -g AppleInterfaceStyleSwitchesAutomatically`. Neither key exists. So macOS here is set to Light, and not to Auto.
  Every dark-appearance capture is therefore still open.
- Left to the user, with no record of any of these being done:
  - The notch case that stays on screen. Run the example from a uniterm tab at the repository root with `uniterm run
    examples/menu-bar/menu-bar-icon.janet`, and choose Allow for This Run in Window > Pending Requests. Fill the menu
    bar with other status items until the hammer would sit under the notch. The user looks for the hammer, and for a
    status line that starts with "macOS hid the menu bar icon of Menu Bar Icon Example". The UI test's synthetic run is
    named "Synthetic Menu Icon", so its line differs.
  - The "Allow in the Menu Bar" switch. The user puts the example's icon up as in the first item. That means `uniterm
    run examples/menu-bar/menu-bar-icon.janet` from a uniterm tab at the repository root, then Allow for This Run in
    Window > Pending Requests. Control-C ends the script. With the icon up, the user turns off uniterm's switch under
    "Allow in the Menu Bar" in System Settings > Menu Bar. The user looks for the hammer to leave. The user also looks
    for the same status line. The result is whether the line appeared, or that uniterm cannot read the switch.
  - The item's name in the list. The user puts the example's icon up the same way, with `uniterm run
    examples/menu-bar/menu-bar-icon.janet` and Allow for This Run. Control-C ends the script. With the icon up, the
    user opens System Settings > Menu Bar and finds the item. The result is the name the list shows. The result also
    says whether that name is uniterm's.
  - The tint and the wallpapers, in the dark appearance. The user sets macOS to Dark. The user runs `make
    test-app-select UI_TESTS='MenuBarUITests/testOnlyAPaletteSymbolShowsItsTintOnTheRealMenuBar'`. The user reads its
    captures. The result is the pixel counts it prints. The result also says whether the palette symbol's color reads
    clearly on that bar. The user repeats the run with a light wallpaper. The user repeats it again with a dark
    wallpaper. Each run is under the translucent bar.
  - The open menu, the drop-down look, and the stopped icon, in the dark appearance. The user runs `make
    test-app-select UI_TESTS='MenuBarUITests'`. The user reads three captures.
    From `testATintedIconKeepsItsColorWhileTheDropDownIsOpen` the result is the red pixel counts, closed and open. It
    also says whether the icon's color reads clearly with its drop-down open. From
    `testTheDropDownRendersLikeASystemMenu` the result is whether the drop-down reads like the Battery item's. The
    user reads it beside that capture. From `testAStoppedControllersIconDimsAndItsMenuSaysSo` the result is whether
    the dimmed icon reads clearly on this bar. It also says whether the stopped drop-down reads clearly.
- On 2026-12-07 user28 ran the hand checks `uterm-076-m3-allow-in-menu-bar-switch` and `uterm-076-m3-notch-hides-icon`
  and `uterm-076-m3-settings-list-name` on "Record the user's review of the reworked menus, strip, and history labels",
  in the Debug build on macOS 26.7.3, and they passed. The settings list names the entry uniterm.
- On 2026-12-07 user28 ran the helper checks `uterm-076-m3-drop-down-other-appearance` and
  `uterm-076-m3-tint-other-appearance` on macOS 26.7.3, and they passed. The hammer stays red in a menu bar of the other
  appearance, and its drop-down matches the system's.

## Decision Log

- 2026-11-30: Filed from two ideas in `spec/ideas.md`: "Menu bar extra: a script-driven icon" and "Menu bar extra:
  menu items that run a script's actions". The user chose a menu bar extra driven by Janet scripts, built after
  UTERM-024 with menu rows as one more place to invoke its commands.
- 2026-11-30 (new-proposal): "Lifetime follows the run's authority" and "Version skew" are settled from accepted
  ADR-14 and ADR-03, and from UTERM-063, which leave no other choice.
- 2026-11-30: ADR candidate (cuts across the system): a controller-owned surface outside every window and pane lives
  only as long as the run's grant, and names its controller in text uniterm draws. Declined on 2026-11-30: its lifetime
  half applies ADR-14 P5, P6, and P11, and no other proposal describes a surface outside every window, so its naming
  half has one place today and does not cut across.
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
- 2026-11-30: Review start: 2 milestones, 4 settled decisions, 7 risks, no `**Live after:**` lines or row gates, at
  "Apply UTERM-076's third critique pass". Out of scope: a setting, and the app's main menu. The user asked for an
  autonomous review of every open question.
- 2026-11-30: Premise check: no uniterm code shows anything outside a window. There is no status item, no user
  notification, and no Dock menu, and a terminal's OSC 9 and 777 notifications reach only the in-window status bar. The
  stated problem exists. Corrected two citations: `App/Main.swift:19`, and `ScriptConsent.swift:728` with `:744-758`
  for how `ask-user` treats undeclared and declared callers.
- 2026-11-30 (autonomous): The power that gates it: a new `:menu-bar` kind carrying its own rows, with no pane control.
  Undeclared callers are refused. It amends UTERM-024's read gate and its `each-command` rule, both review-made
  decisions. "Version skew" amended to match: it had said the permission side depended on this question, and named
  options that reuse `:controller-commands` or add no kind.
- 2026-11-30 (autonomous): Scope: Janet controllers from declared files only. Drivers, packages, and direct clients are
  refused with a message naming why.
- 2026-11-30 (autonomous): How many icons: one per run, with a per-source cap and an app-wide cap. A suspended icon
  counts against both.
- 2026-11-30 (autonomous): The icon's source: SF Symbol names only, as templates. An unknown name is refused.
- 2026-11-30 (autonomous): How the extra fits ADR-14: a separate power with no target, as UTERM-024's commands are. No
  ADR Deviations entry.
- 2026-11-30 (autonomous): A run with no window: allowed, since a declared file started outside uniterm is admitted with
  no window. "Lifetime follows the run's authority" amended to name the run's authority ending as the cause. It had
  read "They leave at once when the run ends, when the grant is revoked, or when the source window closes", which left
  out a run with no source window.
- 2026-11-30 (autonomous): What may change at run time: rows are declared in the file, and run-time items carry a value
  under a declared command. The user's file-only confirmation and UTERM-029 stand. UTERM-024's event gains a value
  field.
- 2026-11-30 (autonomous): The bound on the icon: hold the newest over-budget state per source, over showing, symbol,
  and tint, in an app-wide bucket. A script's removal is free and cancels a held put-up.
- 2026-11-30 (autonomous): Tint: named colors mapped to dynamic system colors, through `contentTintColor`. Holds only
  if M1's first check passes. Otherwise it reopens before tint code, with no tint or non-template drawing as candidates.
- 2026-11-30 (autonomous): When a menu row is live: while the run holds its grant and is not suspended, from any app.
  Choosing a row brings nothing forward.
- 2026-11-30 (autonomous): What a menu choice records: input `:menu-bar`, with no pane and no window on the wire.
- 2026-11-30 (autonomous, addition): How the menu names its controller: a uniterm-drawn header, and a "Revoke <name>"
  row for this run only. The Revoke row is a new entry point for revocation.
- 2026-11-30: Filed a bug found in round 3. Chrome names a declared file started outside uniterm by its declared name
  alone, with no verified ID. M2's header check waits on its fix.
- 2026-11-30 (autonomous, addition): While the controller is stopped (was "suspended"): the icon stays, dimmed by
  uniterm with its own flip bound and no turns spent, and the menu shows a stopped line and Revoke. Struck the Resume
  branch, since uniterm suspends only REPL helpers, which cannot hold `:menu-bar`.
- 2026-11-30 (autonomous): Names: `:commands` entries under `:menu-bar` in UTERM-024's shape, one call per aspect that
  replaces it whole, and string item values. A command in both kinds has one title, written once. This resolves two M2
  checks that contradicted each other: a row naming a palette command, and a repeat check spanning both kinds.
- 2026-11-30: Added the open question "What a remembered `:menu-bar` approval covers", found in round 4.
- 2026-11-30 (autonomous): What a remembered `:menu-bar` approval covers: the bare kind. Rows and items are data and
  never widen it, as UTERM-024 treats commands and titles.
- 2026-11-30 (autonomous, override pending): Coherence review, full pass. "Menu rows invoke UTERM-024 commands" says
  the proposal builds on UTERM-024 "as accepted", but the design amends UTERM-024's read gate, its `each-command` rule,
  and its event. The filed proposal's Impacts listed only the event's pane and liveness. Recommended reading it as
  building on UTERM-024 with the amendments in Impacts. Removed a sentence in "The power that gates it" that claimed
  those Impacts were listed when the user decided, which was false.
- 2026-11-30 (autonomous): Coherence review, full pass, fixes:
  - "The bound on the icon": each icon keeps its own held state, since two runs from one source could otherwise lose
    one's state. A held put-up takes its cap slot at the call.
  - "What may change at run time": a command that is also a palette command keeps its file title, and showing or
    enabling its row changes only the menu. It had said a retitle "retitles it in both places", which would add a
    run-time palette title to UTERM-024.
  - "Lifetime follows the run's authority": names the run's authority ending, whatever ends it. It had named a
    windowless run losing its binding, which cannot happen, since such a run has no binding.
  - "Tint": an offscreen probe on macOS 26.7.3 rendered no tint from `contentTintColor` on a template symbol in a
    status item, and rendered red from a palette configuration drawn as a non-template image. The screen was not
    captured, so this is unconfirmed. M1's first check now picks the mechanism on screen: the template route when it
    works, else the palette route with a redraw on appearance change. It had applied tint through `contentTintColor`
    only, conditional on M1's first check. "The icon's source" amended to match: it had said "The image is a
    template". The probe ran outside the sandbox and put a status item in the menu bar for under a second.
  - Dependencies gain UTERM-075 and the chrome-name bug. UTERM-026's `:window` stays an Impact only.
  - "Version skew" adds the line for builds from before UTERM-067.
  - Renamed "suspended" to "stopped" where the text meant a stop by the shell or a signal.
  - Routed to M1: the tooltip names kind and verified ID, the caps count held put-ups, and the lifetime cases. Routed
    to M2: `:keys` under `:menu-bar`, items past the row cap, and showing and enabling a shared command's row.
- 2026-11-30 (autonomous): Coherence review, re-check pass: converged with no design-level defect. Routed to M1 an
  on-screen tint check before tint code, freeing a cap slot when a held put-up ends, and merging into an icon's held
  state in place. Routed to M2 every lifetime cause for the menu, and the dim on a tinted icon.
- 2026-11-30 (autonomous): Growth check fired on "a menu row may share a palette command's name", which has gathered
  five special cases: an omitted title, one title per command, a refused run-time title, show and enable that change
  only the menu, and a title shown while the palette kind is not standing. No more cases were added. The question goes
  to the review gate.
- 2026-11-30 (autonomous): Risk review. Rated each risk on the evidence. "macOS hides the icon with no notice" stays
  at medium and medium. It goes to the review gate as accept or mitigate, since whether uniterm can detect a hidden
  item is unchecked. Added the risks for UTERM-024's amendments recorded only here, a tinted icon's contrast, and
  the chrome-name bug's open decision. No risk is high in both likelihood and impact.
- 2026-11-30: At the review gate, the user took the recommendation on "Menu rows invoke UTERM-024 commands". It had
  read "It comes after UTERM-024 and builds on it as accepted." It now builds on UTERM-024 with the amendments in
  Impacts, which acceptance writes into UTERM-024.
- 2026-11-30: At the review gate, the user showed the battery icon's drop-down and said it is the only thing they care
  about. Recorded as "The drop-down can be as rich as a system icon's". The settled design gave a script only a flat
  list of clickable lines. "What may change at run time", "Names", and "How the menu names its controller" reopen
  under it, with the gate questions on shared names, run-time entries, and the Revoke row. They are resolved in
  converge mode.
- 2026-11-30: The user chose the drop-down from a mock of a build watcher's. Recorded as "What a drop-down is built
  from", which replaces "What may change at run time". That had read: "rows are commands declared in the file under
  `:menu-bar`. At run time the script may show, hide, retitle, enable, and disable them. It may also add, change, and
  remove item rows under a declared command." The file now declares only the clickable commands, and one call sets the
  script's whole part. "How the menu names its controller" amended to match the mock: uniterm's header on top, the
  script's title below it, and uniterm's lines marked with its app icon. It had said controller rows carry no image.
  Both are now the user's.
- 2026-11-30: The user chose "Pick-one groups": the checkmark moves only when the script selects the entry.
- 2026-11-30: The user confirmed "While the controller is stopped": the icon greys out. Amended so the script's whole
  part of the drop-down steps aside, its title and status lines included. It had said "The controller's rows step
  aside".
- 2026-11-30 (autonomous): "Names" amended to three calls: `set-menu-bar-icon`, `set-menu-bar-menu`, and
  `remove-menu-bar-icon`. `set-menu-bar-menu` replaces `set-menu-bar-row` and `set-menu-bar-items`.
  The rule on names shared with the palette moved to the open question "A name in both the palette and the drop-down".
- 2026-11-30: The user chose "A name in both the palette and the drop-down": a name may appear under both kinds, each
  with its own title, and both send the same event. The user said a controller's titles are its author's, outside
  uniterm's standards, and asked to narrow ADR-17 to uniterm's own wording, which was done. This answers the growth
  question on shared names: the requirement is kept, with none of its special cases.
- 2026-11-30 (converge): Re-check of the drop-down changes converged with no design-level defect. Routed to M2: every
  shown string bounded, each group and list entry counted as a row, one title element under uniterm's header, no
  checkmark for an unmatched selection, and uniterm's app icon on the stopped line.
- 2026-11-30 (addition): The user chose to mitigate "macOS hides the icon with no notice". M1 checks whether uniterm can
  tell its icon is hidden, and where it can, posts a status line naming the controller.
- 2026-11-30: Review gate: the user took the UTERM-024 override; overturned the flat list of rows with "The drop-down
  can be as rich as a system icon's", settled from a mock; chose the checkmark rule and the dimmed stopped icon; chose a
  name shared between the palette and the drop-down, each with its own title; narrowed ADR-17; and chose to mitigate the
  hidden-icon risk.
- 2026-11-30: No decision earns an ADR. The one candidate was declined, as its entry above records.
- 2026-11-30: Accepted by the user. At the user's direction, the UTERM-024 amendments in Impacts were written into
  UTERM-024, with a note on its "Palette only" decision.
- 2026-11-30: Scheduled as M1-M2 in queue.md.
- 2026-11-30: The chrome-name bug is fixed. The user chose that a declared file started outside uniterm reads
  "<name>, external declared file <id> (PID n)". Removed it from Dependencies, and removed the risk that its decision
  could reopen "How the menu names its controller". The header bullet there now quotes the format.

- 2026-12-05 (work-queue run, best guess): "Tint" amended. M1's check on the real menu bar picked the palette route. A
  template symbol with `contentTintColor` added no red pixels. A palette-configured non-template symbol added 228. The
  text had said the check would pick the route, and called the palette route "likely".
- 2026-12-05 (work-queue run, best guess): M3 split from M1, and a check moved to M2. A check only the user can perform
  never holds a milestone. The notched display, the "Allow in the Menu Bar" setting, and the settings list's name for
  the item need the user's hardware and settings. M3 depended on M1 alone, since its checks needed only M1's icon, and it
  names a committed example script to run. It now depends on M1 and M2, since the open-menu checks on the other appearance
  moved into it. See the 2026-12-05 entry on M2's captures. The dark menu bar and the wallpapers need a change of the system's
  appearance. A test that changed it was refused by the run's permission check, and a test has no business changing a
  user's settings. M1's text had said the tint check "covers light and dark menu bars, and light and dark wallpapers",
  and the hidden-icon check covered all three cases. Both now cover what a test could capture. The "while the menu is
  open" check moved to M2, since M1 has no menu. The Risks that named M1 for these checks name M3 or M2.
- 2026-12-05 (work-queue run, best guess): uniterm tells a hidden icon by its window lying off every screen, checked
  every 2 seconds. The Risks entry had asked whether uniterm can tell at all.
- 2026-12-05 (work-queue run, best guess): constants. A source holds 3 icons and the app 10. The bucket is the program
  budgets' size. A call that sets the state the icon already holds spends nothing. The tints are six. A hidden-icon line
  is a program line kind of its own, bounded like the others.

- 2026-12-05 (work-queue run, best guess): M2 command model. Commands are kept for two places, so a drop-down command
  never reaches the palette or the keys. `:menu-bar` carries its commands in a declaration, with the bare kind as its
  stored and approved form. Checks that compare permissions by equality match it by kind, so a trusted identity covers
  every version's commands. The read's command list is the union of both places.
- 2026-12-05 (work-queue run, best guess): Allow Once makes a declared `:menu-bar` stand. A menu-only run registers its
  commands at admission, and a read of its events needs the kind to stand. M1 asked per call under Allow Once. A run
  now asks per call only when a review left the kind out. "The power that gates it" amended to say so.
- 2026-12-05 (work-queue run, best guess): "Names" showed an event as `{:command ... :input :menu-bar :value "41"}`.
  Every helper and doc spells the key `:name`, so the event reads `{:name ...}`. "Names" amended.
- 2026-12-05 (work-queue run, best guess): the script's part of the drop-down belongs to the run. A script's removal of
  its icon keeps it, and the end of the run's authority drops it. A layout set before any icon shows with the icon.
  "Names" amended.
- 2026-12-05 (work-queue run, best guess): constants. The row cap is 64, counting each entry of a group or list in place
  of its element. Text and a value are at most 256 bytes, and a layout at most 32 KiB. The stop dwell is 1 second and
  the dim flips at most once every 5 seconds. A title shows first under the header whatever its place in the layout.
- 2026-12-05 (work-queue run, best guess): the dim is the icon at 40 percent for either tint route, since a palette
  image is not a template and the button's disabled look alone left it at full strength.
- 2026-12-05 (work-queue run): UTERM-043 M2's check on the palette's use of the observed stop state, which waits on
  this proposal, is met here. UTERM-043 is not edited by this run.
- 2026-12-05 (autonomous, override pending): the header and Revoke names are bounded in the drop-down. "How the menu
  names its controller" says the header names the controller "as pane chrome does". Pane chrome was checked. The
  badge's Revoke lines and the tab menu's Revoke line draw the full name, and only the tab menu's go-to lines cut it, at
  the palette's 120 scalars. So the full name is what pane chrome draws, and the bound departs from the user's text.
  The built bound keeps the width near a system menu's, and the full name stays as the tooltip and accessibility label.
  The decision's text is unchanged, and a **Pending override:** line recommends the bound. The code keeps it until the
  user answers.
- 2026-12-05 (work-queue run, best guess): the stopped line in the drop-down omits the controller's name, since the
  header directly above names it. The palette keeps the forms that carry it.
- 2026-12-05 (work-queue run, best guess): a choice made during the 1 second a stop must hold before the icon dims is
  dropped while the rows still show. It follows the observed stop state the palette uses, which the host reads at once.
- 2026-12-05 (work-queue run, best guess): the string `"separator"` reads as `:separator`, since the JSON writer spells a
  keyword as a string and the app cannot tell them apart.
- 2026-12-05 (work-queue run, best guess): an SF Symbol name is at most 128 bytes, for the icon and for an entry. No
  symbol name uniterm has met comes near it.
- 2026-12-05 (work-queue run, best guess): M3 gains the open-menu checks on the other appearance, and depends on M1 and
  M2. M2's captures are of the menu bar's look at the time of the run, and a test cannot change it.
- 2026-12-05: The user accepted the Pending override on "How the menu names its controller", and its line is removed.
  Before, the header and the Revoke line drew the full name, as pane chrome does. Now they draw it bounded: the
  script's name past 24 scalars and the verified ID past 52 are cut in the middle, and the kind word and the PID always
  show. The full name stays in the tooltip and the accessibility label. Full names made the drop-down about 790 pt
  wide, against the Battery menu's 308 pt.
- 2026-12-06 (row review fix): The Risks text for M3 is amended to say who runs the checks. Before, "macOS hides the icon
  with no notice" said "M3 checks the notched display and the 'Allow in the Menu Bar' setting". "A tinted icon reads
  poorly" said "M3 captures the dark bar and the wallpapers". "macOS shows the setting under an unexpected name" said
  "M3 checks this". M3's As built block says the user runs those checks and no result is recorded yet. M3 checked the
  notch only for a crowded bar that moved the icon off screen. Now the three Risks name the user as running the checks,
  and point to M3's As built block. No decision text changed.

## References

- ADR-03: restored state never runs a program
- ADR-07: failure isolation
- ADR-08: UI responsiveness
- ADR-10: the app is unsandboxed, helpers are sandboxed
- ADR-13: outside wires stay compatible across versions
- ADR-14: a controller controls what it opened, within authenticated identity and explicit scope
- Apple Developer Forums thread 788101, on the macOS 26 "Allow in the Menu Bar" setting:
  https://developer.apple.com/forums/thread/788101
