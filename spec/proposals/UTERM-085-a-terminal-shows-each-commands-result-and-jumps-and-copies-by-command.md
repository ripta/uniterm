# UTERM-085: A Terminal Shows Each Command's Result, and Jumps and Copies by Command

**Status:** implemented
**Created:** 2026-12-21
**Updated:** 2026-12-23

## Dependencies

- UTERM-001, for the terminal applet, the terminal surface protocol, and the status bar segment that shows a failed
  exit code
- UTERM-002 and UTERM-013, for the command registry and the rule for which keys an applet may bind

## Impacts

- UTERM-012 (deferred) — narrowed. "A command's result shows beside it" and "Copying by command" take over where a
  command starts and ends, its exit code, and copying a command or its output. UTERM-012 keeps in-place folding and the
  split of stdout from stderr. Its "Finding block boundaries" question is answered here.
- UTERM-001 — "two segments: its working directory and the exit code of a failed command". "What the status bar
  segment shows" keeps that segment, and changes where its value comes from. "What a command without marks shows, or
  with marks that are wrong" narrows it: a remote shell reached from a tab whose shell has its token no longer shows
  its failed exit codes there. UTERM-001 is implemented and frozen, so it gets a "Superseded in part by UTERM-085"
  marker once this proposal is accepted.
- UTERM-001 — the scrollback restore it gained on 2026-11-26: "Each shell tab now saves its scrollback as plain text at
  quit", narrowed. "Whether marks survive a restore" also saves a marks file beside the text, replays marks and command
  lines with it, and saves a replay that is not yet shown. UTERM-001 gets the marker on that decision too.
- UTERM-067 — its store inventory, "Each file stands alone and holds plain text" for terminal scrollback, narrowed. A
  tab with commands has a marks file beside its text, which is read only with that text. UTERM-067 is implemented and
  frozen, so it gets a "Superseded in part by UTERM-085" marker.
- UTERM-002 — the command palette. "What a command without marks shows, or with marks that are wrong" gives the
  command registry a reason for an unavailable command, which the palette row shows for any applet's command.
- UTERM-013 — "A disabled remap or uniterm item consumes the key. A disabled applet item lets the key go on to the
  view, since an applet's key is not reserved.", narrowed. A command that gives a reason for being unavailable decides
  for itself what its key does, remapped or not. "What a command without marks shows, or with marks that are wrong" says
  which.
- UTERM-061 — "Applet commands declare no reason text", narrowed. Such a command now may, and its row shows the reason
  also when the walked pane's own check is what dims it.

## ADR Deviations

- ADR-08, no carve-out, left to the user: a quit saves every shell tab on the main thread. Each tab's work has a named
  bound, the scrollback limit for the walk and 1 MiB and 8 MiB for the writes. The number of tabs has none, so the
  wait at quit has none. This proposal adds the walk for the marks and the marks file, which take a tab with 29,042
  commands from about 6 ms to about 70 ms. The wait at quit predates it, and is filed as
  `bugs/20261210-quit-writes-every-tabs-scrollback-on-main-thread.md`. That bug's fix is the user's call.
- ADR-18 (proposed), P1 and P2, advisory: data a build cannot read costs no readable data, and is kept as written. A
  marks file gives no commands when it is unreadable, of another version, over 8 MiB, for a text of another length, or
  does not fit its text. The restore then removes it with its text, so this build deletes it. One command that does not
  fit drops every command in the file, against P1. An older build never opens a marks file, and its sweep of old files
  removes it unread. The marks describe a text that the restore consumes, so marks kept past it would describe nothing.
  ADR-18 is not accepted, and its guarantee starts at version 1 of uniterm, so it does not bind yet.

## Summary

Each shell command in a terminal tab's scrollback carries a badge with its exit code and how long it ran. Commands jump
to the previous or the next prompt. Two more commands copy a command's text, and copy its output. A new patch to the
pinned Ghostty reports where each command sits in the grid, and uniterm draws the badges itself. Nothing folds: a
command's output stays in the scrollback as Ghostty drew it.

## Motivation

Scrollback mixes many commands into one stream. Three things are hard in it today:

- Seeing which command failed, and how long each one took. uniterm shows a failed exit code only for the last command
  of the selected tab, as a status bar segment (`TerminalApplet/TerminalApplet.swift:1830`). The next command replaces
  it. libghostty reports each command's duration with its exit code, and uniterm drops it
  (`TerminalApplet/TerminalApplet.swift:1584`).
- Finding where a command's output starts. The user scrolls by eye.
- Copying one command's output. Copy works only on a selection the user makes
  (`TerminalSurface/GhosttySurfaceView.swift:682`).

UTERM-012 asked for these as part of shell blocks, with each block folding in place. Folding is blocked on Ghostty.
Ghostty's surface owns the grid and draws it, and at the pinned v1.4.0 neither its C API nor its binding actions hide
rows. The rest of UTERM-012 does not need folding. It needs only to know where each command is.

Ghostty already knows. With shell integration on, the shell marks each prompt, each command line, and each command's
output with OSC 133. uniterm's generated config turns shell integration on. Ghostty keeps the marks in its grid: each
row says whether it holds a prompt, and each cell says whether it is prompt, input, or output
(`src/terminal/page.zig`, `Row.semantic_prompt` and `Cell.semantic_content`). It uses them for its own
`jump_to_prompt` action and for clicks at a prompt. It tells the host only that a command finished, with an exit code
and a duration and no position (`include/ghostty.h`, `ghostty_action_command_finished_s`). So uniterm cannot say which
rows a command covers.

## Design Decisions (Settled)

### What this proposal builds

A terminal tab running a shell with shell integration gets three things:

- A badge for a command in the scrollback, with its exit code and its duration
- Commands that scroll to the previous and to the next prompt
- A command that copies a command's text, and a command that copies a command's output

**Decided by:** user, 2026-12-21

### A patch reports where commands are, and uniterm draws the badges

A new patch in `ThirdParty/ghostty-patches` exposes, through libghostty's C API, where each command's prompt, input,
and output are. It reads the marks Ghostty already keeps. uniterm draws the badges itself, in AppKit, over the terminal
surface. Ghostty's renderer is not changed.

uniterm already carries ten patches against the pin. They apply in order at build time, and their digest is part of the
build's cache key (`scripts/build-ghostty.sh:142`, `:315`). Each one's behavior is pinned by an integration test in
`Tests/TerminalSurfaceTests`.

**Decided by:** user, 2026-12-21

### Nothing folds, and stdout stays merged with stderr

A command's output is never hidden or collapsed. A terminal sees stdout and stderr as one stream, and this proposal
copies that stream as one. Both stay with UTERM-012, which stays deferred.

**Decided by:** user, 2026-12-21

### Programs cannot read command marks

No script, controller, or exec driver reads a command's exit code, duration, text, or output through this proposal.
ScriptWire, the Janet host API, and the exec driver wire do not change. The pane inspector's "Last failed exit code"
field is a panel for the user and stays as it is. `spec/ideas.md` records program access as a possible later proposal,
under "Scripting: read a terminal's commands and their results".

**Decided by:** user, 2026-12-21

### The new calls go through the terminal surface protocol, and every key is uniterm's

ADR-01 says only the terminal surface module talks to libghostty, and no libghostty type appears outside it. So the
patched call, the jump, and the two reads are additions to the terminal surface protocol, and the badge views read
uniterm's own types. ADR-04 says no key comes from libghostty. So jump and copy are commands in the terminal applet's
command set (`TerminalApplet/TerminalCommands.swift:11`), with keys that follow UTERM-013. The jump goes through the
patch's command iterator, a call in the terminal surface protocol, since it reports the command it lands on. That is an
API call, not a key binding. Amended 2026-12-21; see Decision Log.

**Decided by:** new-proposal (ADR-01 and ADR-04), 2026-12-21

### How a command keeps its exit code and duration

Ghostty does not store either one. It times a command on the surface and sends both with the finished action, then
forgets them (`src/Surface.zig`, `command_timer`). A badge needs them for every command on screen, not only the last.

Ghostty writes the marks on its IO thread, under the terminal's lock. It times a command on the surface, from messages
that thread posts. It also turns an end mark with no exit code into 0 before the finished action
(`src/termio/stream_handler.zig`), so the finished action cannot tell a command that exited 0 from one whose shell sent
no code.

- The patch stores them in Ghostty's grid, beside the mark, and the query returns them with the rows. They move with
  the rows through trim and reflow. The patch then changes what a row stores, and reflow copies a row's fields one by
  one (`src/terminal/PageList.zig`), so the patch changes reflow too.
- uniterm stores them, keyed by a number the patch gives each command. The patch counts commands per surface, sends the
  count with the finished action, and returns it with each command's rows. The number has to stay with its command
  through trim and reflow. In the grid, that changes the same code as the option above, for one value instead of two.
  In a table like the next option's, it does not.
- The patch keeps a table of commands outside the grid, each holding a tracked pin, its exit code, and its duration.
  Ghostty already moves a tracked pin through reflow. When the pin's row is trimmed, erased, or reset, Ghostty
  moves the pin to the top of the screen and marks it as garbage (`src/terminal/PageList.zig`), so a trimmed command
  leaves the table. The grid's layout does not change.
  Reflow scans every tracked pin for each row it moves (`src/terminal/PageList.zig`, `reflowRow`), so a resize with
  thousands of commands in a full scrollback compares rows times commands while it holds the terminal's lock.
- uniterm stores them in order of arrival, and matches them to commands by counting prompts from the bottom. Needs no
  stored identity, and it is the only option whose patch writes nothing in Ghostty. Leaves undone: a prompt with no
  result shifts the count. In zsh, an empty Enter sends an end mark with no command before it
  (`src/shell-integration/zsh/ghostty-integration`), so the empty prompt shows the result of the command above it.
- The patch writes a number for each command into the row of its prompt, and keeps a table keyed by that number with
  the exit code and the times. Row has 23 bits of padding (`src/terminal/page.zig`, `Row`). A page clone copies the
  whole row, and reflow needs one more field in `copyRowMetadata`. No tracked pins.

**Decision:** a number in the row, and a table in the patch. The patch gives each command a number when its prompt
starts, and writes it into every row the command covers, from its prompt to the row before the next prompt, in bits
Row leaves free. So a command whose prompt was trimmed keeps its number on the rows still in scrollback, and the query
finds the command of any row on screen without walking up to its prompt. The number takes 22 of Row's 23 free bits. The
last one marks a row the shell reached after the end mark, so it is not output. A number is never reused in a surface,
and numbering stops when the 4,194,302 numbers run out. Amended 2026-12-22; see Decision Log. The patch
keeps a table keyed by that number. Each entry holds the exit code read from the end mark itself, absent when the mark
has none, and the start and end times, taken where the marks are written, under the terminal's lock. It also holds the
command line the shell sent with its start mark, in zsh, fish, and elvish. Bash sends none. Reflow carries
the number in `copyRowMetadata`, and gives a blank row it writes late the number of the row before it. The query
returns each command's rows with its number, its code, and its duration,
under one lock.

A command starts at its prompt. A program can move the cursor up and write over an older command's rows, which then
carry the newer number above its prompt. Those rows never count as the command's start, so the query, a read by number,
and a walk over the commands all begin at the prompt. When the prompt itself was trimmed, the first row still there
stands in for it, and the query says the command's first row is not in view.

The table of tracked pins keeps Ghostty's row layout, but its cost grows with every command in scrollback on every
resize. A number in the row costs the same at any count, and gives a read under one lock the identity it needs. Storing
the code and the duration in the grid needs a per-page store that trim, reflow, and clear must carry, for nothing the
table lacks. A number sent with the finished action reads a missing code as 0. Counting prompts from the bottom shows
the wrong result after an empty Enter. Converged in one pass of critique.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### Where a badge sits, and which commands get one

Nothing in uniterm draws at a cell's position today. The only view over the surface is the link preview, pinned to a
corner (`TerminalApplet/TerminalLinkPreview.swift:100`). uniterm keeps the cell size only for the text caret, and
ignores Ghostty's scrollbar action, which reports the scroll position (`TerminalSurface/GhosttyCallbacks.swift:156`).

Where:

- At the right edge of the command's first row, over the terminal's own text. It covers whatever text reaches the edge
  of that row.
- In a gutter column beside the grid, which takes width from every terminal pane, with or without marks.
- On the row under the command, drawn between rows. Ghostty's grid has no space between rows, so this needs the
  renderer changed. It is listed to be ruled out.

Which commands:

- Every finished command shows its exit code and its duration.
- Only a failed command shows a code, and only a command that ran longer than a threshold shows a duration. A row of
  quick, successful commands stays bare.
- Every finished command shows a small mark, and the code and duration show on hover or in a tooltip.

The decision below settles VoiceOver, and sends what a running command shows and how a duration reads to the mockup.

**Decision:** a result stripe in a narrow gutter, with the details at the end of the row when it has room. Every
terminal pane has a gutter at its left edge, of a fixed width, so the grid never reflows when marks first arrive. Each
finished command gets a stripe there, beside its rows, colored by its result. A failed command also shows its exit
code, and a command that ran past a threshold shows its duration, after the last text on the command's first row. That
text never covers the terminal's own text. When the row has no room, as when a command line fills it and wraps, only
the stripe shows. The stripe's tooltip and its VoiceOver label always carry the code and the duration. The query
reports where the first row's text ends. The mockup settles the gutter's width, the colors, the threshold, how a
duration reads, and what a command that is still running shows.

Right prompts from zsh, powerlevel10k, and starship sit at the right edge of the prompt row, stay in scrollback, and
often show the shell's own status. A badge over the row's edge would hide them on every command. A badge at the row's
end alone has no place when the command line fills the row. A gutter whose details show only on hover hides what a
glance should give. In the open upstream discussion of command blocks, a Ghostty maintainer prefers the same minimal
success and failure line, as Konsole draws. Converged in one pass of critique.

Where the mockups did not say, M2 settled these. Amended 2026-12-22; see Decision Log. A failed command's details read
as a cross mark, the code, and the duration, such as `✗ 2 · 48s`, and leave the duration out under the threshold. A
duration shows tenths under ten seconds and whole seconds from there, so `4.2s` and `48s`, and is cut, never rounded.
The details start two cells past the row's last text. The label says the command line, or "Command" when the shell gave
none, and a running command's says how long it has run, since it has no code yet.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### Which keys and names the commands take

Ghostty's own defaults for the jump on macOS are Cmd-Up and Cmd-Down, as in Terminal.app, and Cmd-Shift-Up and
Cmd-Shift-Down (`src/config/Config.zig`). uniterm cleared them with the rest of Ghostty's bindings.
UTERM-013 says which keys uniterm reserves. ADR-17, still proposed, asks that one action read the same in the menu, the
palette, and a shortcut.

- Keys for the two jumps only, and no key for the copy commands
- Keys for all four
- No keys. The commands are in the palette and the menu, and the user binds what they want

**Decision:** keys for the two jumps only. "Jump to Previous Prompt" and "Jump to Next Prompt" take Cmd-Up and
Cmd-Down, as in Terminal.app and in Ghostty's own macOS defaults. uniterm's Focus Pane commands use Cmd-Option and the
arrows (`WindowKit/Commands/StandardCommands.swift:151`), and nothing in uniterm binds Cmd-Up or Cmd-Down. "Copy
Command Line" and "Copy Command Output" take no default key, as the Copy Screenshot commands take none. A user can give
any of the four a key through macOS App Shortcuts, which uniterm honors (`WindowKit/MainWindow.swift:258`). Each
command has one title, which the menu and the palette both show, as ADR-17 asks. "Copy Command" alone would read in
the palette as copying a palette command.

The terminal applet gives a default key to an action with a platform convention, such as New Tab and the text size
commands, and none to an action without one. The jumps have one. The copies do not. Converged in one pass of critique.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### Whether the patch is offered to Ghostty

- Keep the patch in uniterm's series only. It is then reapplied, and fixed where it no longer applies, at every pin
  bump.
- Offer it upstream once it has shipped here. An accepted patch leaves the series at a later pin bump. This publishes
  code under the user's name, so the user makes the offer.
- Shape the patch to go upstream, and leave the offer to the user. See the decision.

**Decision:** the patch is shaped to go upstream, and whether to offer it is the user's. The patch has two parts. A core
part in `src/terminal` iterates commands, forward or backward from a pin, in the shape Ghostty's lead maintainer
sketched in the open discussion of command blocks (ghostty-org/ghostty discussion 7607). A thin part exposes it, and the
table, through libghostty's C API for uniterm. Both parts stay in uniterm's series. Joining that discussion, and
offering the core part once it has shipped here, publish under the user's name. Ghostty asks for a vouch, a disclosure
of AI use, and a contributor who understands the code fully (`CONTRIBUTING.md`, `AI_POLICY.md`). So the user decides
whether and when. Nothing in this proposal waits on it.

Keeping the patch shaped like nothing upstream would take leaves its whole diff to carry at every pin bump. A new
discussion would duplicate the one already open. Converged in one pass of critique.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### What the status bar segment shows

The selected tab's status bar shows the exit code of its last failed command
(`TerminalApplet/TerminalApplet.swift:1830`).

- It stays as it is. The badge and the segment both show a failure.
- It also shows the last command's duration.
- It goes away, since the badge shows the same code beside the command. A tab whose view is scrolled away from the
  failed command then shows nothing about it.
- It stays as it is, and reads the last finished command's result from the patch's table, the source the badges read.

**Decision:** the segment stays as it is, fed from the patch's table. It still shows the exit code of the selected
tab's last failed command, and the pane inspector's field still shows the same value. The value now comes from the
table the badges read, not from Ghostty's finished action. That action caps a code to a byte, so a code of 256 reads
as 1 there and 256 on a badge (`src/termio/stream_handler.zig`). It is also sent only while Ghostty's one timer runs
(`src/Surface.zig`), so an end mark from a program's output can keep the real command's result from it. One source
keeps the segment and the badge from disagreeing.

The segment still shows a failure the view has scrolled away from, or one a program on the alternate screen hides.
Dropping it narrows UTERM-001 for no gain. A duration there would change after every command, and the stripe already
carries it beside the command. Converged in one pass of critique.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### Which command the copy commands and the jump act on

Ghostty already selects a command's output on a triple-click with Cmd or Ctrl held (`src/Surface.zig`,
`src/terminal/SelectionGesture.zig`). uniterm passes a click's modifiers to the surface
(`TerminalSurface/GhosttySurfaceView.swift:822`). If nothing in uniterm takes that click first, a Cmd-triple-click and
then Copy already copies a command's output today. That has not been run. M1 runs it and records the result. The
gesture needs the pointer, has no menu item or palette row, and selects before it copies. It runs Ghostty's own
selection, so no rule this proposal settles for Copy Output applies to it. It stays an extra path beside the Copy
Output command, which this proposal builds either way.

- The jump moves from the top of the view, as Ghostty's `jump_to_prompt` does. Copy acts on the command nearest the
  top of the view.
- Copy acts on the command under the pointer, from a context menu on the terminal. The palette and a key have no
  pointer, so they need another rule.
- Copy acts on the last finished command. The jump moves from the top of the view.
- A badge is a button. Clicking it offers Copy Command and Copy Output for that command.

These combine. The question is which ones ship, and what the palette and a key act on.

The terminal has no context menu today. A right-click goes to Ghostty, which selects the word under the pointer and
leaves the click for the app's menu (`src/Surface.zig`), and uniterm shows none
(`TerminalSurface/GhosttySurfaceView.swift:839`). A jump to a prompt already on the screen leaves the view at the
bottom, not with that prompt at the top (`src/terminal/PageList.zig`, `scrollPrompt`).
- A context menu on a command's rows and on its stripe offers both copies for that command. The palette, the menu,
  and a key act on the command the last jump landed on while the view stays there, and on the last finished command
  otherwise. The jump's target is marked while it stands.

**Decision:** a context menu for the pointer, and the jump's target for the keys. A right-click beside a command, on its
stripe in the gutter or on its rows in the terminal, opens a menu with Copy Command Line and Copy Command Output for
that command. On the rows, a program that reports the mouse takes the click instead. A prompt that has run nothing has
no menu. The palette, the menu bar, and a key act on the command the last jump landed on, while the view stays on it.
Otherwise they act on the last finished command. The jump's target is marked in the gutter while it stands, so a key
never acts on a jump target the user cannot see. With no target, a key acts on the last finished command, as a "last
command" copy does in other terminals. The jumps move from the target when there is one. With none, they move from the
top of a view that is scrolled up. From a view at the bottom, a jump back lands on the newest command that ran or runs,
past the idle prompt, and a jump forward does nothing.

The view stays on the target while the command's first row is in view. Once that row leaves the view, a program takes
the alternate screen, or a command starts in the tab, the target ends and does not return. A jump with no prompt further
that way does nothing, and keeps the target and the view as they are. The idle prompt is a stop like any other, and is
marked though it has no stripe. A command whose prompt was trimmed from scrollback is no stop.

The gutter is uniterm's own, so its right-click opens the menu under a program that reports the mouse too. A row no
command holds has no menu, and the click there does what it did before. Control-click stays a left press. Ghostty
selects the word under the pointer before the menu opens, as it does in Ghostty's own app. AppKit's AutoFill and
Services items are kept out of the menu. No VoiceOver action opens it, so the palette and the menu bar are the keyboard
path. Amended 2026-12-23; see Decision Log.

So the jump goes through the patch's command iterator, which reports the command it landed on. Ghostty's
`jump_to_prompt` reports nothing. "Nearest the top of the view" picks the wrong command after a jump to a prompt
already on the screen, and an old one when the view is at the bottom. "Last finished" alone leaves a key no way to
copy an older command after a jump. A stripe that is a button adds a second pointer path, for no case the context menu
misses. The terminal applet has no program-facing command schema, so no program can run these commands, and nothing
here aims at a command from the user's view on a program's behalf. The context menu and the target's mark are new
interactions, so they get a mockup. Converged in one pass of critique.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### How the patch hands over positions

Ghostty addresses a row by its place in the screen, and that place changes. Rows fall off the top when the scrollback
limit trims them. A resize reflows wrapped lines, so a command's rows renumber. `clear` and a full reset drop rows.
Inside Ghostty, a pin tracks a cell through all of these. A row number handed to the host does not.

Two patches are precedents. Patch 001 adds an action that pushes an event to the host. Patch 004 adds a C function the
host calls.

- An event per mark. The patch sends an action when a prompt starts, when a command starts, and when it ends, each with
  a screen row. uniterm keeps the table. Leaves undone: the rows go stale on trim, reflow, and clear, and uniterm has no
  signal for any of the three.
- A query for the rows on screen. The patch adds a C function that returns, for the visible rows, each command's prompt
  row, input range, and output range. uniterm calls it when it draws badges, and stores nothing between calls. A copy
  then reads the text with `ghostty_surface_read_text`, at a row from that answer. Leaves undone: the two calls take
  Ghostty's lock one after the other, and `ghostty_surface_read_text` reads whichever screen is active
  (`src/apprt/embedded.zig`). Output that scrolls between them trims rows, so the read lands on later rows. A program
  that takes the alternate screen between them is read instead. Either way another command's text is copied, and
  nothing says so.
- A query for the rows on screen, plus one call that finds a command and reads it. The query returns an identity for
  each command. The second call takes that identity, and returns the command's text or output under a single lock,
  always from the primary screen. Ghostty has the pieces: `Screen.selectOutput` and
  `PageList.highlightSemanticContent` (`src/terminal/Screen.zig`, `src/terminal/PageList.zig`). No row number crosses
  to uniterm for a read. This needs an answer to "How a command keeps its exit code and duration" that gives a command
  an identity: the per-command number, or the table of tracked pins. Under the other answers the call could take only
  a place in the view, and a view that scrolls between the badge's draw and the click resolves to another command.
- A query over the whole scrollback, called once per change. uniterm holds every command's rows and refreshes them on
  each scroll, resize, and finished command. It supports a list of all commands, which nothing here asks for.

Constraints: ADR-08 bounds the work on the main thread, so a query names its bound. A query over the visible rows is
bounded by the grid's height. The call reads Ghostty's terminal state, which its IO thread writes, so it takes the lock
Ghostty's own readers take. ADR-07 holds libghostty in-process, so a fault in the patch is a crash of the app.

A query also needs something to tell uniterm when to ask again. Ghostty sends its scrollbar action only when the
scroll position or the row count changes (`src/renderer/generic.zig`), and sends the finished action when a command
ends. Nothing reaches the host when a command starts, or when a shell redraws a prompt in place. So a
query option also picks its trigger:

- The signals uniterm already gets: the scrollbar action, the finished action, a resize, and a cell size change. Leaves
  undone: in a tab whose screen has not filled, the row count does not change, so no scrollbar action comes. A command
  that has started, and a prompt the shell redraws in place, send nothing. The badges stay as last drawn.
- Ghostty's render action, ruled out. uniterm ignores it today (`TerminalSurface/GhosttyCallbacks.swift:156`). Ghostty
  sends it when its surface gets a redraw message (`src/Surface.zig`, `redraw`). Only the OpenGL renderer sends that
  message (`src/renderer/opengl/Frame.zig`). uniterm draws with Metal, so on macOS the render action never comes.
- A new action from the patch that says the marks changed. It is a second addition to the C API, and the one trigger
  known to cover a command's start and a prompt redrawn in place.
- A check in the patch's terminal-side code, at the end of each batch of output, each resize, and each scroll of the
  view (`src/termio/Termio.zig`, `processOutputLocked`, `resize`, `scrollViewport`). It compares the commands on
  screen, as numbers and rows, and the table's version, with the last check, and sends the patch's action only when
  they changed. It covers every way a row moves, with no list of terminal operations to keep.
- The same comparison, made in Ghostty's renderer where it sends the scrollbar action. Ruled out: the settled decision
  that a patch reports positions says Ghostty's renderer is not changed.

**Decision:** a query for the rows on screen, one call that reads a command by its number, and a change check in the
patch. Amended 2026-12-22; see Decision Log. The query returns each command on screen with its number, its rows, its
exit code, and its duration. A second
call takes a command's number and returns its command line or its output, always from the primary screen, so no row
number crosses to uniterm for a read. The trigger is the patch's own check, run under the terminal's lock at the end of
each batch of output, each resize, and each scroll of the view. A scroll of the view includes the wheel, a scroll to
the bottom on a key press, a selection dragged past the edge, a search, and a scroll to a row or to the selection. A
clear and a reset from a key binding run it too. It sends one action when anything the query reports about the commands
on screen changed, or when the table did. That covers which command holds each row, whether a row is prompt, command
line, or output, whether a command's first row is in view, and how far the text on that row reaches once the command
has started. A change of the column count counts by itself. It leaves out how far a line reaches while it is typed at a
prompt, and a running command's duration. When a program takes the alternate screen it sends one action, and one more
when the program gives it back. In between it sends none. uniterm also asks again at two signals of its own. One is a
change of the cell size, which moves every row and may leave each with the command it had. The other is Ghostty's
finished action, since a command that ends on the alternate screen sends no action of the patch's. uniterm asks again
at most once a frame.

A list of the operations that move rows would need checking at every pin bump, and it already missed the reflow a
resize does on Ghostty's IO thread after uniterm's own resize call returns. Ghostty's render action never comes on
macOS. The signals uniterm already gets say nothing when a command starts or a prompt is redrawn. An event per mark,
a read at a row, and a query over the whole scrollback each go stale, copy the wrong text, or walk every row. Reached
after two passes of critique. The first pass ranked the same check in Ghostty's renderer first; the second found it in
the IO thread, which keeps the user's decision.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### What a command without marks shows, or with marks that are wrong

Marks come from the shell. Several cases have none, or have wrong ones:

- A shell with no integration: a shell Ghostty does not detect, or a tab in program mode. macOS's own `/bin/bash` is
  one. libghostty gives it no integration (`TerminalSurface/ScrollbackReplay.swift:59`), so a user whose login shell is
  `/bin/bash` gets no badge, jump, or copy in any tab
- A shell on a remote host, or a shell started inside another shell, where the inner one sends no marks
- A full-screen program on the alternate screen, such as `vim` or `less`
- A prompt theme that redraws the prompt, which can leave marks on the wrong rows
- Marks inside a program's output. Ghostty reads OSC 133 from every byte the pty sends, and cannot tell the shell from
  a program. A `cat` of a recorded session or a CI log that holds marks adds commands that never ran, with the exit
  codes the file gives. A recorded end mark also clears Ghostty's one timer, so the real command's end finds no timer
  and sends nothing (`src/Surface.zig`, `command_timer`). A file written to deceive can draw a prompt and a command
  with a clean exit, and Copy Command then copies the file's text. The status bar segment trusts the same marks today

Options for a tab with no marks:

- Nothing. No badge shows, and jump and copy are unavailable, with the command's palette row saying why.
- Nothing, plus a one-time note in the tab that the shell sends no marks, with what to do about it.

Options for marks from a program's output:

- No rule. A badge and a copy trust every mark, as the status bar segment does today. Leaves undone: output can forge
  a command and its result.
- The patch takes marks only while the shell is at its prompt, and drops the ones that arrive between a command's start
  and its end. Leaves undone: the shell's own end mark arrives in that window too, so the rule must still let it
  through, and a forged end mark looks the same.
- A badge and the copy commands say what they are: a result the terminal's contents reported, not one uniterm
  verified. Nothing is filtered.

- A tab with no marks: the commands are unavailable, and say why on every path. The command registry gains a reason
  for an unavailable command, which the palette row shows, and which a key pressed on it posts.
- Marks from a program's output: a token per session. uniterm gives each shell a random token at launch, through the
  base environment patch 008 already sets. Ghostty's shell integration scripts, patched, put the token on every mark
  and drop the variable, so the shell's children do not inherit it. Once a tab's first mark with its token arrives,
  the patch drops every mark without it before Ghostty's grid sees it. Until then, marks without a token are taken as
  today, so nushell, whose Ghostty integration writes no marks, and a prompt framework that writes its own, still work.

The decision below settles both: on the alternate screen, and for a command with no rows to copy.

**Decision:** say why a command is unavailable, and take marks only from the tab's own shell.

- A tab with no marks shows no stripe. The jump and copy commands are unavailable there. uniterm's command registry
  gains a reason for an unavailable command. The palette row shows it, and a key pressed on the command posts it, except
  while the alternate screen is up, when the key reaches the program. A held key posts it once. A key the user remapped
  follows the same rule, and no other item on that key runs. A command held back by something outside its applet, such
  as a sheet, gives no reason, and its key does what it did before. In the open palette, Cmd-Up and Cmd-Down stay with
  the search field, which moves its caret. An example: "This shell has sent no prompt marks. zsh, fish, and a bash newer
  than macOS's own send them." A tab that runs a program says that it runs a program, not a shell. A shell that has not
  drawn its first prompt yet cannot be told from one that never will, so the shell's reason says only what has happened.
  Today a key on an unavailable applet command passes through to the pane (`WindowKit/MainWindow.swift:274`), and the
  palette says only that it "is not available now" (`WindowKit/MainWindowController+Commands.swift:51`). This reaches
  every applet's commands.
- Marks from a program's output are dropped where the shell's integration runs, through a token per session. The patch
  gives each shell a random token at launch, in that session's own environment, and only once Ghostty has set up the
  shell's integration. So a program tab, `/bin/bash`, and nushell never get one. Ghostty's shell
  integration scripts, patched, put the token on every mark and remove the variable, so what the shell starts from then
  on does not inherit it. Whatever runs before Ghostty's script can see the token. Examples are `/etc/zshenv` in zsh,
  the `conf.d` files of the user, the system, and earlier vendors in fish, and what `rc.elv` starts before it loads
  Ghostty's module in elvish. An elvish that never loads the module never removes the token. In a bash with `promptvars`
  off, the prompt variables hold the token itself, so the script takes away their export. A program that sees the token
  can write marks that count as the shell's. It already runs as the user. A file shown with `cat` still cannot, since a
  file does not hold the token. Once a tab's first mark with its token arrives, the patch drops every mark without it,
  before Ghostty's grid sees it. So a forged mark changes no badge, no copy range, and no jump. Until that first mark,
  marks without a token are taken as today. A shell with no token, such as nushell or a prompt framework that writes its
  own marks, keeps today's behavior and its exposure.
- While the alternate screen is up, the jumps and the copies are unavailable, and say why. So Cmd-Up reaches the
  program, and no copy acts on a command the user cannot see.
- A copy whose command has no rows to copy writes nothing to the clipboard, and says why.
- With marks, but no jump target and no command that has finished, the copies are unavailable, and say so. Amended
  2026-12-23; see Decision Log.

Leaves undone: a remote shell, reached through `ssh` from a tab whose shell has the token, sends marks without it.
They are dropped, so that shell gets no badges, and the status bar segment no longer shows its failed exit codes, as it
can today. A program that reads the token from the shell's own prompt string, such as one that prints `$PS1`, can
forge marks in that session. It already runs as the user.

Trusting every mark lets a `cat` of a log forge a result, end the real command's output early in a copy, and put
its own text behind Copy Command Line. A label on every badge fixes none of it. Taking marks only at the prompt fails
to the first forged end mark. A reason only in the palette leaves a key silent, and a note in the tab repeats in every
macOS `/bin/bash` tab or appears once and is gone. Converged in one pass of critique.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### What "copy output" copies

- Plain text of the output range, with soft-wrapped lines joined, as `scrollbackText` reads text today
- The same, with trailing blank lines trimmed

Constraints: an output can be as large as the scrollback, and ADR-08 bounds the main thread, so the read needs a size
bound or a path off the main thread. A command whose output was partly trimmed from scrollback copies what is left, and
the question is whether the user is told. The user's own copy never asks, per the clipboard policy
(`TerminalSurface/TerminalSession.swift:92`).
- The same text, read on the main thread under one lock and capped at a fixed size, copying the last part past the cap.
- The same text with nothing trimmed.

**Decision:** the plain text of the output, with soft-wrapped lines joined, trailing blank lines trimmed, and no final
newline, read off the main thread in chunks. Each chunk takes the terminal's lock, finds the command again by its
number, and resumes where the last chunk ended. A command trimmed during the read is found gone. An output partly
trimmed before or during the read copies what is left, and uniterm says so. There is no cap beyond the scrollback. The
output runs to the line before the next prompt, as Ghostty's own selection of an output does. If M1 finds that a shell
prints job notices after its end mark, the patch also records the end mark's row, and the output ends there.

A read also ends where the output stood when the copy began, at the lowest row of the screen that had text. Without
that, a copy of a command that prints faster than it is read never ends, and what it gathers grows without bound. A
command that prints on during a copy therefore copies what it had printed when the copy was asked for, though a row
that is still being written can gain text before it is read. Once the scrollback drops every row the copy had to read,
the command reads as gone. A copy that a newer one replaced, or whose tab closed, writes nothing and says nothing.
Amended 2026-12-23; see Decision Log.

A read under one lock on the main thread stalls the app for an output as large as the scrollback, and a cap copies a
truncated output by design. Keeping trailing blank lines copies the blank line a prompt framework prints before each
prompt, which Ghostty's own selection leaves out. Converged in one pass of critique.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### Whether marks survive a restore

A restored shell tab replays its saved scrollback as plain text above the first prompt
(`TerminalApplet/TerminalApplet.swift:1320`). The save reads text only (`TerminalSurface/TerminalSession.swift:285`).
So with no rule for it, restored scrollback has no marks: no badges, and no command to jump to or copy above the first
new prompt.

- Marks do not survive. Restored text is plain, as it is today. The layout file does not change. Leaves undone:
  Ghostty's `selectOutput` treats the restored text above the first prompt as one output that runs from the top of the
  screen, so the copy commands need a rule for it.
- The save keeps each command's place, exit code, and duration, and the restore brings the badges back. This changes the
  terminal's saved payload, so ADR-06 asks for a version step, and unread marks are kept as they are. The replay is
  printed into the pty by a launcher (`TerminalSurface/ScrollbackReplay.swift:53`), so marks written into the replay
  would mark rows. Two things stand in the way. The replay's filter drops every control character but tab and newline,
  ESC included (`ScrollbackReplay.swift:42`). A replayed start and end pair would also run Ghostty's timer, so each
  restored command would send a finished action with a duration near zero, and overwrite the status bar's exit code. A
  replay would write prompt marks only, or the patch would hold those actions back, and the saved codes and durations
  would reach uniterm another way.
- uniterm writes the replayed marks itself. The saved payload keeps each command's place, exit code, and duration. The
  launcher prints a mark for each, carrying the saved code and duration as options, around the saved text, whose
  filter is unchanged. The patch takes the duration from the mark when it has one. No seeding call and no hold-back.

**Decision:** the restore brings the commands back, through marks uniterm writes into the replay, kept in a file beside
the saved text. Amended 2026-12-23; see Decision Log. At quit, the save writes, beside each tab's saved text in the
scrollback store and under the same ID, a marks file with its own format version, `<ID>.marks.txt`, only for a tab with
commands. It holds the text's length, and for each command where its prompt, its typed text, and its output start and
end in the prepared text, with its exit code, its duration, and the command line its shell sent. The line is there
because fish and elvish mark no start of the typed text, so nothing else gives Copy Command Line their line after a
restore. The same lines are already in the saved text. Where rows of no command follow a command, such as what a later
session wrote before its first prompt, the file also holds where they start. The save reads the marks under the same
lock as the text, so output arriving between them shifts nothing. A command whose prompt is gone, or starts in the
middle of a line, is left out. That walk runs on the main thread over the whole primary screen, and the 1 MiB and 8 MiB
caps limit only what it gives back. Its bound is Ghostty's scrollback limit, which uniterm does not set, so the pinned
default of 50 MB of pages applies to each terminal. A quit pays it once for each tab, and so does closing a tab. A
restored session's start pays on the main thread too, before its shell starts, to prepare the text, mark it, and write
the replay file. That was about 75 ms with 29,042 commands. At launch, the 1 MiB and 8 MiB caps of a save bound it, and
the restore step has already read and decoded the marks file off the main thread. The file is at most 8 MiB, and a save
that would pass that drops the oldest commands. A marks file that is unreadable, of
another version, over the size, for a text of another length, or with a command that does not fit the text gives no
commands, and the text replays plain. The terminal's saved payload does not change. The marks also travel with a
restored tab that was never selected, and with a closed tab's undo entry, as its text does.

On restore, uniterm writes a mark for each command into the replay file, around the saved text, carrying the saved code,
duration, and line as options. A command line whose mark would pass libghostty's 2048-byte limit is left out. The patch
takes a duration only from a mark of the replay. The marks carry a nonce of the replay's own, not the session's token.
The nonce reaches the patch in the surface's configuration, so no environment holds it, and only the replay file, which
the launcher deletes before the shell starts, carries it. The patch takes marks with that nonce, and they never switch
the token filter on. Only the shell's own token does. So a replay changes nothing for a shell that will not send the
token. A replayed command starts no timer and reports no finish. The patch forgets the nonce at the replay's end, or at
the first mark without it. The text's filter does not change. The replay's contract narrows from "the saved text can
never act as an escape sequence" to "only marks uniterm generates from the saved marks file, and the mark that ends the
replay, can act". So a restored tab has its stripes, its jumps, and its copies back.

The replay ends with a mark of its own, also when there are no commands. What is written after it belongs to none of the
replayed commands, so a shell that marks nothing does not leave its output under the last one's stripe. Such rows stay
nobody's at later restores, through a mark of the replay where they start. Until the terminal has taken that mark, the
session's scrollback is the replay it was given, so a quit or a close right after a launch keeps the text and the marks.

An older build never opens the marks file and replays plain text, as today, and a new build that finds no marks file
does the same. A version step in the terminal's payload would instead make an older build refuse every shell pane
whole, its tabs and directories included. A host call that seeds the table, or holds Ghostty's actions back, races
the replay, since the launcher prints the text and then becomes the shell in one pty stream. Restoring plain text
leaves every relaunch with no stripe, jump, or copy for the history it brings back. Reopened after the
whole-proposal critique found the version step's downgrade loss, and converged in one more pass.

**Decided by:** proposal-reviewer (autonomous), 2026-12-21

### How the stripe, the details, and the jump's target look

The answers to the mockups of the gutter, the stripe, the details, the jump target's mark, and the context menu.

- The stripe runs beside all of a command's rows, in a gutter 8 points wide. It is green for exit code 0, red for a
  failure, and gray when the shell sent no code. A failed stripe is 5 points wide and the others are 3, so a failure
  does not rely on color.
- A duration shows at the end of the command's first row when the command ran for 2 seconds or more. It reads as
  `4.2s`, `1m 12s`, or `1h 03m`.
- A running command has a static blue stripe and no text.
- The jump's target is marked by an arrowhead in the accent color, in the gutter at the target's prompt row, over the
  stripe. The stripe keeps its result color.
- The context menu on a command's rows or its stripe holds Copy Command Line and Copy Command Output, and nothing else.

**Decided by:** user, 2026-12-22

### Which shells the patched scripts are tested in

fish and elvish are test tools, beside zsh and Homebrew's bash. They are installed in the UI test VM, by its setup
script, and in CI's package jobs. So every patched shell integration script is tested at each Ghostty pin bump.

**Decided by:** user, 2026-12-22

## Design Decisions (Open)

None.

## Risks

- **Every Ghostty upgrade must carry the patch, which reaches further into Ghostty than the ten before it.** It writes
  a number into a row's free bits, changes reflow's copy of a row's fields, keeps a table, drops marks without the
  session's token before Ghostty's grid sees them, and patches Ghostty's shell integration scripts. Each of these
  changes between releases. Likelihood: high, impact: medium. Mitigation: the core part follows the shape Ghostty's
  maintainer sketched for command blocks, so a later release is more likely to keep or absorb it. Row is a packed
  64-bit struct, so a release that claims the free bits fails to compile rather than corrupting the number. The patch's
  integration tests run each patched shell, and fail at the pin bump when the patch no longer applies or no longer
  answers. The patches' own tests run in CI when the pin, the build script, or a patch changes. Neither covers a path
  M1's As built block names as checked only by reading.
- **Carrying patches against the pin has no ADR.** ADR-07 bounds libghostty by its exact pin and says nothing about
  patches. Each proposal that added one decided for itself. Likelihood: certain, impact: low. Accepted: the practice is
  ten patches old, and this proposal adds one more of the same kind. A rule for patches is its own decision.
- **Ghostty claims Row's free bits.** A release that uses them leaves the number nowhere to live. Likelihood: low,
  impact: medium. Mitigation: the build fails at the pin bump, as above. The number then moves to a store beside each
  page, which trim, reflow, and clear carry.
- **Marks are wrong for some shells and prompts.** A theme that redraws its prompt, or a shell that sends marks in an
  odd order, puts a stripe on the wrong row or copies the wrong range. Likelihood: medium, impact: medium. Mitigation:
  the patched scripts write their own prompt mark, with the token, even under a prompt framework that writes one. M1
  records how the marks hold up under the shells and prompt themes the user runs.
- **A program's output forges a command.** Ghostty takes OSC 133 from any output, so a file shown with `cat` can add
  a command, end a real command's output early, or put its own text behind Copy Command Line. Likelihood: low for a
  file written to deceive, medium for a recorded session shown by accident, impact: medium. Mitigation: where the
  tab's shell sends its token, marks without it are dropped before Ghostty's grid sees them. The exposure stays as today
  for a shell with no token, such as nushell, and before the tab's first tokened mark.
- **A remote shell loses what it shows today.** A shell reached through `ssh` from a tab whose shell has its token
  sends marks without it, so it gets no stripes, and the status bar no longer shows its failed exit codes. Likelihood:
  medium, impact: low. Accepted: remote marks come only from integration the user installed on the remote host, and
  taking them would take forged ones too. (autonomous)
- **A multiplexer gets none of this.** A shell inside tmux, or another multiplexer, runs on the alternate screen, and
  the multiplexer does not pass its shell's marks on. So a tab whose shells all run under a multiplexer gets no stripe,
  jump, or copy. Likelihood: high, impact: high. No mitigation within this proposal. Accepted by the user on
  2026-12-21: the feature serves tabs whose shell runs directly, and a multiplexer's tabs behave as they do today.
- **A stripe goes stale.** The stripes redraw only when something tells uniterm to ask again. Likelihood: medium,
  impact: low. Mitigation: the patch's own check runs at the end of each batch of output, each resize, and each scroll
  of the view, and M1 and M2 check a stripe after each kind of change.
- **A stripe drifts from its row.** The stripe is an AppKit view, and the row is drawn by Ghostty's renderer on its own
  thread. During a scroll or a resize the two can disagree for a frame. Likelihood: medium, impact: low. Mitigation: M2
  checks the stripe against the row through scrolling and resizing, and the user's checks look at it in motion.
- **A query reads terminal state on the main thread.** A slow query stalls the app. Likelihood: low, impact: high.
  Mitigation: the query reads only the rows on screen, since every row carries its command's number, per ADR-08. M1
  measures it against a full scrollback.
- **The change check slows output.** It runs on Ghostty's IO thread at the end of each batch of output, under the lock
  the renderer also takes. Likelihood: low, impact: medium. Mitigation: it reads only the rows on screen, and M1
  measures output throughput with and without it.
- **A long copy holds up output.** Each chunk of Copy Command Output takes the terminal's lock. Likelihood: low,
  impact: low. Mitigation: the chunks are bounded, and the read runs off the main thread.
- **The marks file and its text disagree.** A save that writes the text and fails on the marks, or a file changed by
  hand, can leave marks that do not fit. Likelihood: low, impact: low. Mitigation: marks are offsets in the prepared
  text, a command cut by the text's size limit is left out, and any misfit or a missing marks file replays plain text.

## Milestones

### M1: The patch reports where commands are

**Status:** DONE

Amended 2026-12-22; see Decision Log.

- A patch in `ThirdParty/ghostty-patches` reports the commands on screen, each with its number, its prompt, command
  line, and output rows, its exit code, and its duration, and reads a command's line or output by its number from the
  primary screen
- The terminal surface protocol carries the report as uniterm's own types, and `make check-ghosttykit-imports` passes
- An integration test runs commands in a real shell and reads back where each one is, through a resize that reflows
  them, through scrollback trimming, and after `clear`
- A command's exit code and duration reach the protocol with the command's number, and a test pins that a trimmed
  command does not shift them
- An end mark with no exit code leaves the code absent, never 0
- An end mark with no open command, such as the one zsh sends after an empty Enter, makes no entry and changes no other
  command's result
- Marks written while the alternate screen is up make no entry
- Every row a command covers carries its number, so a command whose prompt was trimmed is still found by its rows
- A blank row inside an output keeps its command's number after a resize that reflows it, and a row made by a linefeed
  or a scroll carries the open command's number, never a stale one
- One prompt starts exactly one command. A continuation prompt, a right prompt, or bash's second prompt mark for the
  same prompt starts none
- The table drops each entry whose number no row still carries, after trim, `clear`, or a reset
- The patched shell scripts write their own prompt mark, with the token, even when a prompt framework's mark is already
  in the prompt
- A trackpad or wheel scroll sends the patch's action, as a scroll of the view by any other path does
- Output throughput with the patch's change check is measured against the same output without the patch, and both
  numbers are recorded in the As built block
- The patch's command iterator sits in Ghostty's core, apart from the C API part that exposes it to uniterm
- The patch's action comes after a command starts, after it ends, after a prompt is redrawn in place, after a resize
  reflows the screen, and after lines move without a change in the row count. It comes once when a program takes the
  alternate screen, once when the program gives it back, and never in between
- The As built block records whether Cmd-triple-click selects a command's output in uniterm today
- The As built block records, for each shell tried, whether a job notice prints before or after the shell's end mark
- A prompt the shell draws again, as after a resize, does not count as a new command
- A command that trim, `clear`, or a reset removed is never returned, at its old place or at the top of the screen
- A command's number is never used again in its tab, even when the counter's range runs out, so one taken before a
  `clear` or a reset reads as gone
- Each shell started in a tab gets its own token, its marks carry it, and nothing the shell starts after the patched
  script has run inherits it, also when a prompt variable is exported. Whatever runs before the script can see it, and a
  test pins examples of that in fish and in elvish
- Once a tab's first mark with its token arrives, a mark without it, such as one in a file shown with `cat`, changes
  no command, no copy range, and nothing in Ghostty's grid. Before that, a mark without a token is taken as today
- Whatever the patch stores per command is measured at the scrollback limit, and the number is recorded in the As built
  block
- The query's cost on the main thread is measured against a full scrollback, and the number is recorded in the As built
  block. A tab with no marks and a full scrollback stays within the bound, and does not walk every row
- The As built block records how the marks hold up under each shell and prompt theme tried, including one that redraws
  its prompt

**As built:**

- The patch is three files: the core in `src/terminal`, the C API over it, and the shell integration scripts.
- Throughput, in the VM, two rounds of seven `cat` runs each. A 216 MB file of 72-byte lines took 0.92 s and 0.89 s at
  the median with the patch, and 0.90 s in both rounds without it. 8 million lines of up to 7 digits took 0.54 s and
  0.52 s with it, and 0.53 s in both rounds without it. The unpatched side is the build before this work.
- The query's cost on the main thread, at the median of 2,000 calls: under 0.1 µs with a full scrollback and no
  marks, 3.7 µs with one command over a full scrollback, and 5.9 µs with 29,015 commands in it and 11 on screen. The
  slowest single call took 22 µs. Finding a command by number took 0.8 µs, and reading a 406 KB output took 7.5 ms.
- The scrollback limit kept 29,015 commands of two rows each. The table holds 56 bytes per command, about 1.6 MB there,
  plus the command line the shell sent. The number takes no space of its own in a row.
- Cmd-triple-click selects a command's whole output in uniterm today.
- A notice for a job that ended while another command ran prints before the end mark in zsh, bash, and fish, so it is
  the last line of that command's output. In elvish it prints after the next prompt's mark, so it belongs to that
  prompt. A notice after an empty Enter belongs to no command's output in any of the four.
- Themes tried: starship in zsh, bash, fish, and elvish, and powerlevel10k with its transient prompt, which redraws each
  prompt, and with its own shell marks. In each, two commands and a reflow kept their numbers, exit codes, and output,
  and the reflow's redraw started no command.
- With starship in bash, a command line typed after a resize reads back with the prompt's last line in front, as
  `❯ /bin/echo again`. starship puts a real newline in `PS1`, and Ghostty's script marks only `\n`. Copy Command Line
  must handle this.
- When a theme rebuilds a multi-line `PS1` as zsh starts to edit, the prompt's earlier rows may lack the new number.
- elvish prints its message for a failed command after the end mark, so the message is not in the output.
- An elvish whose `rc.elv` does not load Ghostty's module never sends a mark with the token, so its marks stay
  unfiltered.
- `make test-ghostty-patches` applies the patches and runs every Zig test that a patch adds, 33 today, plus Ghostty's
  own check of its C header. It takes the names from the patches, and fails when one of them did not run. Ghostty's
  other tests stay out, since one image test fails without the patches too. CI runs it in the offline Ghostty job,
  where it takes about two minutes.
- These callers of the change check are checked only by reading: a selection dragged past the edge, and a key binding
  that sends text or an escape sequence and so scrolls to the bottom. Ghostty's option to scroll to the bottom on
  output moves the view with no check. uniterm never sets that option.
- A search for a command looks past at least 256 rows that carry other numbers before it gives up. A program that writes
  over old rows, followed by a very narrow resize, could spread a command further than that.
- In a bash with `promptvars` off, the script puts the token's value in the prompt, and marks where a command's
  output starts without its hook. Before that, the prompt printed the names of the variable and the hook. An exported
  `PS0`, `PS1`, or `PS2` loses its export there, and a user who relies on it finds it gone in every program the shell
  starts. bash has no place to give the export back before a command runs, as the zsh script does. With `promptvars` on,
  bash's default, the export stays.
- Ghostty's reflow lost the start of a prompt when the second row of a wrapped command line moved up to the first. The
  patch keeps it. Without that, a wider pane made such a command look as if its first row had been trimmed.
- A command drawn over the top of the screen, above rows of an older one, takes over the row its output ends on only
  when the next prompt is drawn. Until then, a read of its output ends with the older text on that row.
- macOS's `clear` does not erase scrollback. Ghostty moves the screen into it, and the commands there stay readable. A
  clear that erases scrollback, and a reset, remove them.
- A copy of a prompt that Ctrl-L pushes into scrollback carries no number.
- An output's trailing blank rows are part of what a read returns. Trimming them is left to the copy.

### M2: A badge shows a command's exit code and duration

**Status:** DONE

Amended 2026-12-23; see Decision Log.

- A mockup of the gutter, the stripe, and the badge is shown to the user before the build
- A finished command shows its stripe, and its details when its first row has room, as "Where a badge sits, and which
  commands get one" settles
- A command line that fills its first row shows only the stripe, and no badge ever covers text
- The gutter, the stripes, and the badges pass clicks and drags through to the terminal, except the right-click that
  opens a command's context menu. A click or a drag from the gutter carries no Command, so it opens no link there, and
  a Command-triple-click there selects a line
- The gutter's width never changes the grid's column count when marks first arrive
- The stripe stays on its command's rows through scrolling, a resize, a text size change, and scrollback trimming
- A command whose shell reported no exit code shows no code, and never reads as a failure
- A stripe is right after a command starts, after it ends, after the shell redraws its prompt in place, and after a
  command ends while the view is scrolled away from it
- Output that scrolls without pause asks for positions at most once a frame, and the main thread stays within its bound
- A tab with no marks shows no stripe, and a file shown with `cat` that holds marks adds no stripe in a tab whose shell
  has its token
- The status bar segment and the pane inspector read the last failed exit code from the patch's table, and a code above
  255 reads the same there as on the badge
- VoiceOver reads a stripe's command, exit code, and duration
- A screenshot of a pane shows the gutter and the stripes as the pane does

**As built:**

- The mockups were shown to the user and answered before the build. "How the stripe, the details, and the jump's target
  look" records the answers.
- The change check needed no patch work here. M1 already reports a one-row scroll and the alternate screen each way.
  It reports nothing for a command that ends while the alternate screen is up. uniterm asks again at the finished
  action for that.
- An exit code of 256 is tested with a fake session on the applet side. The patch's own test stores 256.
- Commands are asked for at most once a frame. Under 10 s of constant output that added a command every few
  milliseconds, 20 stripes on screen, asking and redrawing took 0.99 ms at the median, 1.9 ms at the 99th percentile,
  and 2.2 ms at most, in the VM. Constant output inside one command sends no report after the first.
- VoiceOver is checked only as far as the accessibility tree. Each stripe is an element whose label says the command
  line, the exit code, and the duration. Nobody has listened to it, so that is left to the user.
- A gutter press sends the pointer's position first. The surface's own press handlers send none, and a press from
  beside the view would otherwise land where the pointer was last seen.
- A failed code's details, a right-click on the gutter, and the window padding follow the Decision Log's entries of
  2026-12-22.
- A click, a drag, and a wheel from beside the view are pinned against a real session.
- A click or a drag from the gutter carries no Command. It lands in the first column, where a Command-click opened a
  link at once, with its target never shown. So it opens no link, and a Command-triple-click there selects a line, not
  a command's output.
- A drag that starts on the gutter in a mouse-reporting program is covered only by the forwarding itself.
- A stripe after scrollback trimming, and after a prompt is redrawn in place, rests on M1's session tests. A stripe is
  drawn from the rows those tests read, and M2 adds no test of its own for either.

### M3: Jump to the previous and the next prompt

**Status:** DONE

- Two terminal commands scroll to the previous and to the next prompt, from the palette, the menu, Cmd-Up, and Cmd-Down
- uniterm's command registry carries a reason for an unavailable command. The palette row shows it, and a key pressed
  on the command posts it. Commands of other applets that give no reason behave as today
- Each jump is unavailable in a tab with no marks, and says why
- While the alternate screen is up, the jumps are unavailable, and Cmd-Up and Cmd-Down reach the program, in a tab with
  marks or without. Off it, a key pressed on an unavailable jump posts the reason
- Whether the alternate screen is up is read when the key is pressed, through the terminal surface protocol
- A key the user remapped through App Shortcuts does on the alternate screen what a test pins
- A jump lands only on numbered prompts, never on a prompt a mark without the token drew
- A jump in a tab with no marks does not walk the whole scrollback
- The jump never writes to the shell, and never moves the keyboard focus
- A jump reports the command it landed on, which stays marked as the target until the view moves off it or a command
  starts
- A jump to a prompt already on the screen moves from that prompt on the next jump, not from the top of the view

Amended 2026-12-22; see Decision Log.

**As built:**

- The jump is a call in the patch's core iterator part and one in its C API part. It moves the view under the
  terminal's lock, runs the change check, and leaves the selection alone.
- A jump's cost on the main thread, in the VM: under 20 µs over a full scrollback with its prompts at the bottom, and
  0.2 to 0.3 ms from the top of the scrollback across 200,000 lines printed before the first prompt. Such a run is
  skipped by searching pages, so the walk down never reads it row by row.
- With no marks, the patch answers before it reads a row. The test pins the answer, and the early return is checked only
  by reading.
- From a view at the bottom with no target, Cmd-Up reaches a command already on the screen.
- The patch counts the commands started, and uniterm ends the target when the count moves. So a target ends also when
  the command that started is out of view.
- A full screen program gets Cmd-Up and Cmd-Down only when it asks for the kitty keyboard protocol. A program that does
  not reads nothing from a Command key, as before.
- A key remapped through App Shortcuts onto a jump reaches such a program on the alternate screen, and posts the reason
  off it in a tab with no marks. One remapped onto a key of uniterm's runs nothing of uniterm's there. Declining the key
  was not enough, since AppKit then offers it to the menu, so the window hands it to the view itself.
- A new tab's shell reads as one with no marks until its first prompt. Nothing the session reports tells the two apart.
- The reason for a shell tab with no marks names zsh, fish, and a newer bash, as the settled example does. elvish marks
  its prompts too, when its `rc.elv` loads Ghostty's module.
- The arrowhead is drawn in the pane, so a screenshot holds it, and VoiceOver reads it as the jump target. Nobody has
  listened to it, so that is left to the user.

### M4: Copy a command, and copy its output

**Status:** DONE

- A mockup of the context menu and of the jump target's mark is shown to the user before the build
- Copy Command Line and Copy Command Output act on the command the context menu was opened on, or from the palette,
  the menu, and a key on the jump's target while the view stays on it, and on the last finished command otherwise
- A right-click on a terminal row that holds no command keeps Ghostty's own behavior
- The copied output is the plain text "What copy output copies" settles, and a test pins it for wrapped lines, for
  trailing blank lines, and for an output partly trimmed from scrollback, which copies what is left and says so
- A very large output copies off the main thread in chunks, without stalling the app
- A resize between two chunks neither repeats nor skips text
- A copy writes the clipboard only when nothing else wrote it since the copy began, and otherwise says why. A newer
  copy cancels one still running
- Closing the tab while a copy runs neither crashes the app nor writes the clipboard
- Writing the largest output to the clipboard is measured on the main thread, and the number is recorded in the As
  built block
- Output that scrolls, and a program that takes the alternate screen, while a copy runs never put another command's
  text on the clipboard
- Finding a command for a copy does not walk the whole scrollback on the main thread
- Text printed after a command ends and before the next prompt, such as a job notice, is in or out of that command's
  output by the rule a test pins, following what M1 recorded
- A copy never reaches restored text above the first restored prompt, or any row that no numbered command holds
- A copy of a command with no rows to copy writes nothing to the clipboard, and says why
- Each copy is unavailable in a tab with no marks, and says why
- While the alternate screen is up, the copies are unavailable, and say why

**As built:**

- The mockups of the context menu and the target's mark were shown to the user and answered before M2's build, and "How
  the stripe, the details, and the jump's target look" records the answers. No new mockup was shown.
- A copy reads through a gate that holds the surface. `close` shuts the gate, which waits for the piece being read,
  before it frees the surface. A piece takes the terminal's lock for itself only and sends the app no message, so
  `close` never waits on the main thread's own work. The filed hang on closing a flooded tab is unchanged.
- A copy reads in pieces of 512 rows off the main thread. One read runs at a time, since the patch keeps the place of
  one.
- The patch changed too. A read ends where the output stood when it began, which it tracks on the last cell with text on
  the lowest row then. Without that, a copy of a flooding command chases it. A wrapped line that goes on, and a line a
  resize splits into another page, end there too, and an output with no text yet reads as empty.
- The copier lets go of a finished copy's text, which can be as large as the scrollback.
- A very large output, in the VM, with `seq 400000` and the 57,996 rows that scrollback keeps (406 KB): 114 pieces, the
  slowest of which held the main thread 63 to 68 µs when read from it, 4.3 to 5.0 ms for the whole copy, a longest
  main-thread gap of 0.25 to 0.37 ms while it ran, and 0.12 to 0.19 ms to write the clipboard on the main thread.
- The row count does not bound the first piece of an output of only blank lines, which walks every row to find where the
  output starts, or a command line, which is read whole. In the VM, the first took 1.5 to 1.9 ms over a scrollback of
  blank lines, and a line of 400,000 characters read in 1.0 ms.
- A stripe's tooltip and accessibility label read the command line the same way, on the main thread, each time one is
  asked for. The line is read whole, so only Ghostty's scrollback limit bounds the read. The applet then cleans the
  whole line before it cuts it to 200 characters. That step was not measured.
- The bash script marks a line break that `PS1` holds as it is. The test types a command under a two-line `PS1` after a
  resize, and read `ready> /bin/echo again` before the change. starship itself was not run again, since the VM no longer
  has it.
- AppKit added AutoFill to the context menu. The menu takes no context menu plug-ins, which leaves the two copies.
- A key a user gives a copy through App Shortcuts follows the jumps' rule under a full screen program, since both use
  one reason. No test presses such a key.
- UI tests write a private pasteboard, which a debug build takes from `UNITERM_TEST_TERMINAL_PASTEBOARD`.
- Real-session tests drive a right-click and a Control-click under a program that reports the mouse, and both reach the
  program.
- The test of a very large output is a measurement. Its bounds catch only a gross stall, since the whole copy takes a
  few milliseconds. A test of the copier proves that every piece is read off the main thread.

### M5: A restored tab keeps its commands

**Status:** DONE

Amended 2026-12-23; see Decision Log.

- At quit, a marks file beside each tab's saved text holds each command's place in the prepared text, its exit code,
  its duration, and the command line its shell sent, read under the same lock as the text
- The terminal's saved payload does not change, and an older build restores every terminal pane as it does today
- No marks are saved when the saved text comes from the alternate screen
- A command cut off by the saved text's size limit comes back as unnumbered rows, and a command still running at quit,
  or the prompt at quit, is closed with no exit code
- The marks travel with a restored tab that was never selected, and with a closed tab's undo entry, as does the replay
  of a session that has not shown it yet
- The marks file is removed wherever its text is removed, and its name matches the store's sweep in this build and in
  older ones
- A marks file with a newer format version, or one that cannot be read or does not fit its text, gives a plain-text
  replay
- The replay prints only marks uniterm generates, those of the marks file and the one that ends the replay, written into
  the replay file, and the saved text's filter is unchanged
- The replay's marks carry the replay's own nonce, and never switch the token filter on. A tab whose shell sends no
  token, such as one whose `.zshrc` runs `exec fish`, keeps taking its shell's marks after a restore
- A restored tab shows each restored command's stripe with its saved exit code and duration, and the jumps and the
  copies reach it
- A replayed command changes nothing the status bar segment shows except through the table, and the segment shows the
  restored tab's last failed exit code

**As built:**

- The patches' core part builds the saved text itself, and records each command's places as it goes. A test pins that
  the text is what a selection of the whole screen reads. A tab with no marks, or with the alternate screen up, is saved
  through the read it used before.
- The C API gained the save call, a query for whether a replay is still coming, and a surface setting for the nonce.
- Fixed here: a tab closed before its session started lost its output, though a quit kept it. A quit or a close before
  the launcher had printed the replay lost it too. Each has a test that failed first.
- What a later session writes after a restored command, before its first prompt, stays no command's at every later
  restore. The first build gave those rows back to the command at the second restore. A review found it, and a test that
  failed first pins it.
- A command whose prompt was trimmed from scrollback, or cut by the saved text's size limit, comes back as rows of no
  command. So does a prompt with nothing drawn on it, such as one saved the instant before fish draws its prompt.
- An old idle prompt comes back as a numbered prompt with no stripe, and a jump stops on it.
- If the launcher finds its replay file gone and the shell sends no marks, the session keeps saving the replay as its
  scrollback. uniterm writes the file just before the launch, so nothing is known to cause this.
- The save's cost on the main thread for each tab, at quit and at a tab's close, in the VM, with a debug build of the
  Swift side and a release build of libghostty. It is the session's read, then the store's encoding of the marks and its
  two writes, measured apart. A quit pays both. A tab's close pays only the read, since it keeps the text and the marks
  in memory for a reopen and writes nothing. Over 58,000 rows with one command (406 KB), a quit took about 12 ms: the
  read is the same as the text read alone, and the writes take under 1 ms. Over the same scrollback with 29,042
  commands, a quit took about 70 ms at the median: 30 ms for the read, against 6 ms for the text alone, and 40 ms for a
  3.1 MB marks file and the text.
- A restored session's start pays on the main thread to prepare the text, mark it, and write the replay file, before
  the shell starts. That is about 10 ms over the one-command scrollback, and about 75 ms with 29,042 commands, of which
  marking takes 54 ms. At launch, the marks file is read and decoded before that, in the restore step, which runs off
  the main thread.

### M6: The user's checks

**Status:** DONE

Amended 2026-12-23; see Decision Log.

Checks that only a person can judge.

- The user looks at the stripes and badges in a real session, at rest and while scrolling and resizing, and confirms
  the look
- The user runs the jump and the copy commands in the shells and prompt themes they use, and confirms each acts on the
  command they expect. A tab running macOS's `/bin/bash` shows what a tab with no marks should
- The user relaunches uniterm and confirms a restored tab's commands look and act as they did before
- The user reviews screenshots of the stripes, the details, the jump's target, the context menu, and a restored tab, in
  light and dark
- The user hears VoiceOver read a stripe
- The user hears VoiceOver read the jump target's arrowhead
- The user runs Copy Command Line under their own starship prompt in bash, after a resize

**As built:**

- The milestone changes no product code.
- Two UI tests keep twelve screenshots, six states in light and dark, under the review id
  `uterm-085-m6-command-results-look`: the stripes and their details, the context menu, the target on a running command
  and on a failed one, a restored tab, and a restored tab with a command running, which holds all four stripe colors.
  The tests check that each state is present and judge nothing about the look. The drawn codes and durations are hidden
  from accessibility, so no assertion sees one. Only someone looking at the pictures does.
- Each is a capture of the window. The gray stripe is the command that was still running at the quit.
- The files are in `.build/reviews/uterm-085-m6-command-results-look/`, which git does not track. A later run of the
  tests keeps new ones in its result bundle.
- The steps for each check are in the session report.
- Still waiting for the user: the review of those screenshots, the look at rest and in motion, both VoiceOver checks,
  the jumps and the copies in their shells and prompt themes, Copy Command Line under starship in bash, a `/bin/bash`
  tab, and the relaunch. No one has confirmed the look.
- The hand-check bundle was not regenerated.

## Decision Log

- 2026-12-21: Drafted from a feasibility check of UTERM-012 against the pinned Ghostty v1.4.0. Folding is blocked
  there, and the rest of UTERM-012 needs only command positions. The user chose to build that part now, on a patch that
  reports positions, and to keep folding deferred.
- 2026-12-21: Programs cannot read command marks. The user kept that out of scope, and asked for a note that it may
  come later. The note is in `spec/ideas.md`.
- 2026-12-21: The critique's full pass found the draft's claim that the patch only reads to be wrong for most answers
  to the exit code question, and removed it. It added an option to "How the patch hands over positions" for a read
  under one lock, an option to the exit code question for a table of tracked pins, the case of marks inside a
  program's output with its risk, the redraw trigger with its risk, and what stands in the way of marks in a replay.
  It found nothing against a decision of the user's. (new-proposal)
- 2026-12-21: The critique's re-check corrected two of those changes. The redraw trigger is now a list of its own,
  since no option had named one. The read under one lock now takes a command's identity, since a place in the view can
  go stale before a click. It also corrected the first risk: Ghostty's Cmd-triple-click selects a command's output
  through the range function, so that function follows a feature Ghostty ships. That gesture may already work in
  uniterm, which the copy question now says. (new-proposal)
- 2026-12-21: The critique's last pass found that an option added in the pass before, leaving Copy Output to that
  gesture, dropped a feature the user decided on. The option is removed. A closing re-check of the removal
  found no defect, and the critique converged. (new-proposal)
- 2026-12-21: UTERM-012 is narrowed to folding and the split of stdout from stderr, and stays deferred. The user chose
  this over leaving it as written and over superseding it.
- 2026-12-21: Review start: 5 milestones, 5 settled decisions, 8 risks, no `**Live after:**` lines or row gates, at
  commit "Record the closing re-check of the command results proposal". Out of scope: folding, splitting stdout from
  stderr, and program access to command marks. The user asked for an autonomous review of every open question. The
  premise holds: uniterm shows only the last failed exit code, has no jump to a prompt, and copies only a selection.
  Cmd-triple-click may already select a command's output, which the copy question records. (proposal-reviewer)
- 2026-12-21: Corrected four citations, and traced the render action: only Ghostty's OpenGL renderer sends it, so it
  never comes on macOS. M1 no longer traces it. (proposal-reviewer)
- 2026-12-21: A command's exit code and duration live in a table in the patch, keyed by a number written into the
  prompt's row. Chosen over tracked pins, whose cost on every resize grows with the commands in scrollback. Checks for
  the bare end mark, the alternate screen, and a missing code went to M1. (autonomous)
- 2026-12-21: A badge is a result stripe in a fixed gutter, with the code and the duration after the first row's text
  when there is room. It never covers text, such as a right prompt. Checks for a full row and for clicks went to M2.
  (autonomous)
- 2026-12-21: The jumps take Cmd-Up and Cmd-Down. Copy Command Line and Copy Command Output take no default key. A check
  that Cmd-Up reaches a program on the alternate screen went to M3. (autonomous)
- 2026-12-21: The patch is split into a core command iterator shaped as Ghostty's maintainer sketched, and a thin C API
  part. Whether to offer the core part upstream is the user's, and nothing waits on it. (autonomous, addition)
- 2026-12-21: The status bar segment stays as it is, and reads the patch's table instead of Ghostty's finished action,
  so it never disagrees with a badge. (autonomous)
- 2026-12-21: The copies act on the command a context menu was opened on. The palette, the menu, and a key act on the
  jump's marked target while the view stays on it, and on the last finished command otherwise. The jump goes through the
  patch's iterator, which reports where it landed. The context menu and the target's mark are new on the terminal.
  (autonomous, addition)
- 2026-12-21: Positions come from a query for the rows on screen and a read by a command's number. The patch's own
  check, at the end of each batch of output, resize, and scroll, says when to ask again. Reached in two passes; the
  first ranked a check in Ghostty's renderer, which the user's decision rules out. (autonomous)
- 2026-12-21: A tab with no marks shows no stripe, and its commands say why they are unavailable. uniterm's command
  registry gains a reason for every applet's commands, built in M3. (autonomous, addition)
- 2026-12-21: Marks from a program's output are dropped where the shell's integration runs, through a token per session
  that patched shell integration scripts put on every mark. A remote shell under such a tab loses its badges and its
  failed exit codes in the status bar. (autonomous, addition)
- 2026-12-21: While the alternate screen is up, the jumps are unavailable and the copies act on the primary screen.
  (autonomous)
- 2026-12-21: Copy Command Output copies the plain text of the output, trailing blank lines trimmed, read off the main
  thread in chunks found by the command's number, and says when part was trimmed. (autonomous)
- 2026-12-21: A restore brings the commands back through marks uniterm writes into the replay, carrying the saved code
  and duration. The terminal payload takes a version step. Held until the token decision, since the replay reaches
  Ghostty as a program's output does. New milestone M5, and the user's checks move to M6. (autonomous, addition)
- 2026-12-21: Amended "The new calls go through the terminal surface protocol, and every key is uniterm's". It said:
  "The jump may still be carried out by Ghostty's `jump_to_prompt` binding action, sent through the call path `perform`
  already uses. That is an API call, not a key binding, and it works without the patch. The patch is what lets the jump
  say it is unavailable in a tab with no marks." The jump now goes through the patch's iterator, since it must report
  the command it lands on. The Impacts entries for UTERM-001 and UTERM-002 follow the settled answers. (autonomous)
- 2026-12-21: The whole-proposal critique found the command's number only on its prompt row, so a command whose prompt
  was trimmed could not be copied, and the query had to walk up to a prompt. The number now goes on every row the
  command covers. It also found the copies acting on the primary screen while a program held the alternate one, unseen.
  The copies are now unavailable there, as the jumps are. Checks for prompt frameworks, table pruning, wheel scrolling,
  output throughput, and screenshots went to M1 and M2. (autonomous)
- 2026-12-21: Amended the restore decision. It took a version step in the terminal's payload, which would make an older
  build refuse every shell pane. The marks now live in a file beside the saved text, and the payload does not change.
  The replay's marks carry the token only for a shell whose integration sends it, so a restore never switches the
  filter on for a shell that will not. The marks travel with a tab never selected and with a closed tab's undo entry.
  (autonomous, addition)
- 2026-12-21: Rewrote the Risks section for the settled design. The badge risks now name the stripe. "A badge covers
  text" is gone, since nothing draws over text. New risks: Row's free bits, a remote shell's lost status, a
  multiplexer, the change check's cost to output, a long copy, and the marks file. Each is rated on the evidence, and
  the higher rating is taken where the evidence does not settle one. (autonomous)
- 2026-12-21: Growth check. Over its last two passes, the review added special cases to the rule that drops marks from a
  program's output: the first tokened mark switches it on, the patched scripts write their own prompt mark under a
  prompt framework, the replay carries the token only for some shells, and a remote shell loses its marks. It added
  cases to the restore too: a tab never selected, a closed tab's undo entry, the alternate screen, and a cut command.
  Both stop here, as they stand, and go to the review gate. (autonomous)
- 2026-12-21: The closing re-check confirmed the other fixes, and found one design-level defect, left open for the user.
  A replay's tokened marks can still switch the token filter on for a shell that never sends the token. Scenario: a
  user's `.zshrc` runs `exec fish`. Zsh's integration loads first and removes the token, so a fresh tab never switches
  the filter on, and fish's own marks work. After a restore, the replay's tokened marks switch it on, so every later
  fish mark is dropped, with its stripes and the status bar's failed exit codes, for the life of the tab. The critique's
  fix gives replayed marks a separate nonce, which the patch accepts but which never switches the filter on. It is not
  applied, since the growth check stopped adding cases to the token rule. Checks for blank rows across a reflow, prompt
  marks, the alternate screen, remapped keys, and an unreadable marks file went to M1, M3, and M5. (autonomous)
- 2026-12-21: ADR candidate (cuts across the system): a command the user invokes and cannot run says why, on every path,
  for every applet. Declined on 2026-12-21: a command's reason is optional, so the claim does not hold for every
  command.
- 2026-12-21: Review gate: kept all. The user kept the restore, the reason on unavailable commands, and the terminal's
  context menu with the jump target's mark, and the patch's upstream shape, and accepted the multiplexer risk.
- 2026-12-21: Accepted by the user. Upstream Ghostty was checked first: its main branch, 757 commits past the pin, has
  no command iterator and no call that reports where commands are, so the patch is still needed.
- 2026-12-21: No decision earns an ADR. The token rule and the marks file shape one applet, and ADR-06 already covers
  stored payloads.
- 2026-12-21: Scheduled as UTERM-085 M1-M6 in queue.md.
- 2026-12-22: The user chose the look of the stripe, the details, the running state, and the jump target's mark from
  mockups, and what the context menu holds. The 2-second threshold and the static running stripe were chosen over a
  10-second threshold, a live count, and no stripe while running. The arrowhead was chosen over an accent stripe and a
  tint, which draws over text.
- 2026-12-22: The user chose to add fish and elvish to the UI test VM and to CI's package jobs, over the VM alone and
  over neither.
- 2026-12-22: Amended "How a command keeps its exit code and duration". It said a number is never reused, and did not
  say what happens when the numbers run out. It said "Reflow carries the number in `copyRowMetadata`", which loses the
  number of a blank row, since reflow writes that row later with no metadata. One of the 23 free bits now marks rows
  after the end mark, so a job notice printed there stays out of the command's output. That leaves 4,194,302 numbers.
  When they run out, later commands get no number, and the ones already numbered still read. (work-queue, best guess)
- 2026-12-22: Amended "How the patch hands over positions". It named three places for the change check: the end of each
  batch of output, each resize, and each scroll of the view. Several scrolls, a clear, and a reset run on the main
  thread and pass through none of the three places in the code, so the text now names them. (work-queue, best guess)
- 2026-12-22: Amended "What a command without marks shows, or with marks that are wrong". It said uniterm gives the
  token "through the base environment that patch 008 sets". That environment is one value for the whole engine, and
  reaches programs and shells with no integration. (work-queue, best guess)
- 2026-12-22: zsh, fish, and elvish send the command line on their tokened start mark, as `cmdline_url`. fish and elvish
  mark no start of the typed text, so their line cannot be read from the grid. zsh's line editor can redraw a line in
  ways that blur it. bash sends none, and its line is read from the grid. When neither source has it, the read says the
  line is unknown. A line past the shell's own limit, about 600 bytes in zsh and elvish and 1,800 in fish, is not sent.
  (work-queue, best guess)
- 2026-12-22: The patch sends nothing when a program takes the alternate screen. The query reports that it is up, and
  returns no commands then. (work-queue, best guess)
- 2026-12-22: A duration does not count time the Mac slept. (work-queue, best guess)
- 2026-12-22: Amended "How the patch hands over positions" and M1. The text said the action comes "only for the primary
  screen", and M1 said "never for the alternate screen". Nothing would then tell uniterm to take the stripes off a pane
  that `vim` has filled. One action now comes when the alternate screen comes up, and one when it goes. This replaces
  the entry above that says the patch sends nothing then. (work-queue, best guess)
- 2026-12-22: Amended "How the patch hands over positions" again. It said the action comes "when the commands on screen
  or the table changed", and the check compared only which command holds each row. A scroll of one row inside a command
  can take its prompt out of view and leave that the same. The check now compares what the query reports, except a
  running command's duration and how far a line reaches while it is typed. Typing would otherwise send an action for
  each letter. How far the first row reaches counts once the command has started, since a wider pane or an erase can
  move that and nothing else. A change of the column count counts too. (work-queue, best guess)
- 2026-12-22: Amended "How a command keeps its exit code and duration". It said an entry holds the exit code and the
  times. An entry also holds the command line, since three of the shells now send it. The text now also says where a
  command starts. A command that wrote over older rows was taken to start there, so a read of its output returned its
  prompt too. (work-queue, best guess)
- 2026-12-22: Amended "What a command without marks shows, or with marks that are wrong" and M1. They said the shell's
  children do not inherit the token, and M1 said no child process does. Whatever runs before Ghostty's script can see
  it, and the text now says so with examples. No cheap way closes that. The script cannot run before `/etc/zshenv` or
  another `conf.d` file, or in an elvish that never loads it. A bash with `promptvars` off also passed the token on
  inside an exported prompt. The script now takes that export away, over leaving such a prompt without marks. A token in
  the shell's arguments or in a file would be easier to read than one in its environment. The exposure is a program that
  already runs as the user writing marks into its own tab. (work-queue, best guess)
- 2026-12-22: Amended "Where a badge sits, and which commands get one". The mockups gave the duration's forms and the
  colors, and not how the code reads, how a duration between ten seconds and a minute reads, or what a label says for a
  running command, which has no code. The settled text now says each. (work-queue, best guess)
- 2026-12-22: The gutter holds the stripes 1 point from its left edge, with 1 point left below each, so two neighbors
  of one color read apart. uniterm now sets Ghostty's window padding itself, at Ghostty's defaults of 2 points and
  unbalanced, since the stripes are placed by it. A change of the text size reports the commands as changed, since the
  rows move with no change in which command holds each. A click, a drag, and a right-click on the gutter go to the
  terminal as they came, until M4 takes the right-click for the menu. (work-queue, best guess)
- 2026-12-22: Amended "How the patch hands over positions". It named the patch's own check as the only trigger. A change
  of the text size moves rows with no change the check sees. A command that ends while a program holds the alternate
  screen sends no action either, so the status bar and the inspector kept the old exit code. uniterm now asks again at
  both, with no change to the patch. (work-queue, best guess)
- 2026-12-22: A click or a drag on the gutter is sent to the terminal without its Command key. The gutter's press lands
  in the first column, so a Command-click beside a link there opened it in one gesture, which the rule that a click opens
  only a shown target forbids. (work-queue, best guess)
- 2026-12-22: Amended "Which command the copy commands and the jump act on". It said the palette, the menu, and a key
  act on the jump's target "while the view stays on it", and that the jumps move from the target when there is one. It
  did not say when the view stops staying, what a jump with nowhere to go does, or whether the idle prompt and a trimmed
  command are stops. The text now says each. The target ends with its first row, so that a copy never acts on a command
  whose start the user cannot see. (work-queue, best guess)
- 2026-12-22: Amended "What a command without marks shows, or with marks that are wrong". It did not say what a held
  key, a remapped key, a sheet, or the open palette does. A remapped key follows the default key's rule, over keeping
  uniterm's rule that a remap consumes its key, since that rule would take Command keys from a full screen program.
  The palette rule covers an applet's default key on Cmd-Up and Cmd-Down only. A remap and uniterm's own keys keep the
  palette's rules. (work-queue, best guess)
- 2026-12-22: The jumps sit in the Terminal menu, apart from Clear Screen by a separator. A tab with no session leaves
  them unavailable with no reason, as it does Clear Screen. The arrowhead's accent is the theme's blue, the color of
  uniterm's selection and of the focused pane's border, which is also a running stripe's color. The shapes and widths
  tell the two apart. (work-queue, best guess)
- 2026-12-22: Amended "Which command the copy commands and the jump act on". It said: "The jumps move from the target
  when there is one, and from the top of the view when there is none." With every prompt on the screen and the view at
  the bottom, the top of the view is above them all, so Cmd-Up did nothing. The same text already rejects the top of the
  view for copies, since it picks an old command there. A jump back from the bottom now lands on the newest command that
  ran or runs. (work-queue, best guess)
- 2026-12-22: Amended "Which command the copy commands and the jump act on" and M3. The target lasted while its prompt
  was in view, also after newer commands ran below it, so a keyed copy would have acted on the older marked command over
  the last finished one. A command that starts in the tab now ends the target. (work-queue, best guess)
- 2026-12-22: Amended "What a command without marks shows, or with marks that are wrong". Its example said "This shell
  sends no prompt marks.", which blames a shell before its first prompt, and a tab that runs a program has no shell. A
  shell tab now says it has sent none, and a program tab has its own wording. A remapped key on the alternate screen now
  runs no other item on the same key, since ADR-04 has a user's remap win over every default. (work-queue, best guess)
- 2026-12-23: Amended "What copy output copies". It set no end for the read of a running command. A command that prints
  faster than the copy reads would never end, and the text gathered would grow without bound. A read now ends where
  the output stood when the copy began, which the patch tracks, over a fixed cap on the text gathered, which cuts a
  large finished output too. (work-queue, best guess)
- 2026-12-23: Amended "Which command the copy commands and the jump act on". It said a right-click on a command's rows
  or stripe opens the menu, and did not say what happens under a program that reports the mouse, on a prompt that has
  run nothing, or with AppKit's own menu items. The click goes to the program in the terminal and opens the menu on the
  gutter. AppKit added AutoFill to the menu, which the choice that it holds the two copies only rules out.
  (work-queue, best guess)
- 2026-12-23: Amended "What a command without marks shows, or with marks that are wrong". It did not say what the copies
  do in a tab with marks and no finished command. They are unavailable with a reason, over running and then saying why,
  so the menu item dims and the palette row says so. (work-queue, best guess)
- 2026-12-23: With starship in bash, a command line typed after a resize read back with the prompt's last line in front.
  The bash script now marks a line break that `PS1` holds as it is, when `PS1` holds no `$(...)`, `${...}`, or backquote
  to break. Sending the line on the start mark, as zsh does, was not taken. bash's preexec hook reads the line from its
  history, which can hold an earlier line under `HISTCONTROL`, and would then copy the wrong command. (work-queue, best
  guess)
- 2026-12-23: Amended "What copy output copies". It did not say whether the copied text ends with a newline, and it
  does not. A pasted final newline would run the last line in a shell without bracketed paste, and the copy of a command
  line has none either. (work-queue, best guess)
- 2026-12-23: Amended "What copy output copies". It did not say what a copy says when a newer copy replaces it or its
  tab closes. It says nothing. The newer copy reports for itself, and a closed tab has nothing left to report on.
  (work-queue, best guess)
- 2026-12-23: Amended "Whether marks survive a restore". It said the marks file holds where each command's prompt,
  command line, and output start, with its code and duration, and that the replay prints only marks generated from that
  file. It now also holds where each ends and the command line the shell sent, since fish and elvish give a restored
  command no other source for Copy Command Line. It said the patch takes a mark's duration when it has one. It takes it
  only from a replay's mark, since nothing else writes one. It did not say how the nonce reaches the patch. It goes in
  the surface's configuration, as patch 010's size does, over an environment variable the patch would have to remove
  before the spawn. It did not say what happens at the replay's end. A closing mark forgets the nonce and gives what
  follows a number of its own, since a shell that marks nothing would otherwise write its output under the last restored
  command's stripe. The marks file also holds where such rows start, since a save after the restore would otherwise give
  them back to that command, and the next restore would put them under its stripe and, for a command closed by no row of
  its own, into its copied output. The walk's bound and the ADR-18 note were added too. It did not say what a quit saves
  before the replay is shown. The launcher had not printed it, so a quit or a close right after a launch kept nothing of
  the earlier output. That was traced with a test that failed first. It did not bound the file. (work-queue, best guess)
- 2026-12-23: Amended M5. Its checks named the place, code, and duration in the marks file, marks from that file alone
  in the replay, and a plain replay only for an unreadable or newer file. They now name the command line, the closing
  mark, a file that does not fit its text, and the replay of a session that has not shown it yet. A command still
  running at quit comes back with no code, so the status bar segment then shows none, as after any command whose shell
  reported none. (work-queue, best guess)
- 2026-12-23: Amended M6. Its checks now also name the review of the screenshots, both VoiceOver checks, and Copy
  Command Line under starship in bash. M2 and M3 left the VoiceOver checks to the user, and M4 left the copy under
  starship. The screenshot review comes from M6 itself, as in UTERM-084 M4. The last milestone now lists every check
  that waits. (work-queue, best guess)
- 2026-12-23: Amended M2. Its check said: "The gutter, the stripes, and the badges pass clicks and drags through to the
  terminal, except the right-click that opens a command's context menu". The gutter drops the Command key, as the entry
  of 2026-12-22 on that key says, and the check now names what that leaves out. (work-queue, best guess)
- 2026-12-23: Amended "Whether marks survive a restore". It named the main thread's cost of a save and said nothing of
  a restored session's start, which also works on the main thread. The text now states that cost and what bounds it.
  (work-queue, best guess)
- 2026-12-23: Widened the ADR Deviations. The ADR-18 entry said only: "A marks file of a newer version is read as no
  commands, and the restore then removes it with its text". Other doubts, a misfit command, and an older build's sweep
  lose data the same way. An ADR-08 entry records the wait at quit, left to the user. Impacts gained UTERM-001's
  scrollback restore and UTERM-067's store inventory. (work-queue)
- 2026-12-23: ADR candidate (cuts across the system): a copy that finishes later never overwrites what reached the
  clipboard after the user asked for it. Undecided. The inspector copy and the command copy follow it. By its code the
  screenshot copy does not, filed as `bugs/20261223-a-slow-screenshot-copy-may-overwrite-a-newer-clipboard.md`.

## References

- ADR-01: only the terminal surface module talks to libghostty, and each new capability is a protocol addition
- ADR-04: no key comes from libghostty, and terminal actions are the terminal applet's
- ADR-07: libghostty runs in-process, bounded by its exact pin
- ADR-08: work on the main thread is bounded
- ADR-06: a change to an applet's saved payload, which the marks file beside the saved text avoids
- UTERM-012: shell blocks, which this proposal narrows
- Ghostty at the commit in `ghostty.pin`: `include/ghostty.h`, `src/Surface.zig`, `src/input/Binding.zig`,
  `src/terminal/page.zig`, and `src/terminal/PageList.zig`
- OSC 133, semantic prompts:
  https://gitlab.freedesktop.org/Per_Bothner/specifications/blob/master/proposals/semantic-prompts.md
