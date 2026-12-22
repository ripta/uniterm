# UTERM-085: A Terminal Shows Each Command's Result, and Jumps and Copies by Command

**Status:** draft
**Created:** 2026-12-21
**Updated:** 2026-12-21

## Dependencies

- UTERM-001, for the terminal applet, the terminal surface protocol, and the status bar segment that shows a failed
  exit code
- UTERM-002 and UTERM-013, for the command registry and the rule for which keys an applet may bind

## Impacts

- UTERM-012 (deferred) — narrowed. "A command's result shows beside it" and "Copying by command" take over where a
  command starts and ends, its exit code, and copying a command or its output. UTERM-012 keeps in-place folding and the
  split of stdout from stderr. Its "Finding block boundaries" question is answered here.
- UTERM-001 — "two segments: its working directory and the exit code of a failed command". The open question "What
  the status bar segment shows" may change that segment. UTERM-001 is implemented and frozen, so it would get only a
  "Superseded in part by UTERM-085" marker, once this proposal is accepted.

## ADR Deviations

None.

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
- Copying one command's output. Copy works only on a selection the user drags
  (`TerminalSurface/GhosttySurfaceView.swift:687`).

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
command set (`TerminalApplet/TerminalCommands.swift:11`), with keys that follow UTERM-013. The jump may still be carried
out by Ghostty's `jump_to_prompt` binding action, sent through the call path `perform` already uses. That is an API
call, not a key binding.

**Decided by:** new-proposal (ADR-01 and ADR-04), 2026-12-21

## Design Decisions (Open)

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
  row, input range, and output range. uniterm calls it when it draws badges. Nothing is stored host-side, so nothing
  goes stale. The query for a command's text or output takes a row from the same answer.
- A query over the whole scrollback, called once per change. uniterm holds every command's rows and refreshes them on
  each scroll, resize, and finished command. It supports a list of all commands, which nothing here asks for.

Constraints: ADR-08 bounds the work on the main thread, so a query names its bound. A query over the visible rows is
bounded by the grid's height. The call reads Ghostty's terminal state, which its IO thread writes, so it takes the lock
Ghostty's own readers take. ADR-07 holds libghostty in-process, so the patch only reads.

### How a command keeps its exit code and duration

Ghostty does not store either one. It times a command on the surface and sends both with the finished action, then
forgets them (`src/Surface.zig`, `command_timer`). A badge needs them for every command on screen, not only the last.

- The patch stores them in Ghostty, beside the mark, and the query returns them with the rows. They move with the rows
  through trim and reflow. The patch then changes what Ghostty's grid stores, which is a larger patch to carry.
- uniterm stores them, keyed by a number the patch gives each command. The patch counts commands per surface, sends the
  count with the finished action, and returns it with each command's rows. Ghostty stores one number per command
  instead of two values.
- uniterm stores them in order of arrival, and matches them to commands by counting prompts from the bottom. Needs no
  stored identity. Leaves undone: a trimmed or cleared command shifts the count, so a badge can show another command's
  result.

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

Still to settle with it: what a command that is still running shows, how a duration reads at each scale, and what
VoiceOver reads for a badge. This is a new look, so a mockup comes before the build.

### What a command without marks shows

Marks come from the shell. Several cases have none, or have wrong ones:

- A shell with no integration: a shell Ghostty does not detect, or a tab in program mode
- A shell on a remote host, or a shell started inside another shell, where the inner one sends no marks
- A full-screen program on the alternate screen, such as `vim` or `less`
- A prompt theme that redraws the prompt, which can leave marks on the wrong rows

Options:

- Nothing. No badge shows, and jump and copy are unavailable, with the command's palette row saying why.
- Nothing, plus a one-time note in the tab that the shell sends no marks, with what to do about it.

Still to settle with it: whether jump and copy are unavailable or hidden while the alternate screen is up, and what the
copy commands do when the marks they find look wrong, such as an output range of no rows.

### Whether marks survive a restore

A restored shell tab replays its saved scrollback as plain text above the first prompt
(`TerminalApplet/TerminalApplet.swift:1320`). The save reads text only (`TerminalSurface/TerminalSession.swift:285`).
So with no rule for it, restored scrollback has no marks: no badges, and no command to jump to or copy above the first
new prompt.

- Marks do not survive. Restored text is plain, as it is today. The layout file does not change.
- The save keeps each command's place, exit code, and duration, and the restore brings the badges back. This changes
  the terminal's saved payload, so ADR-06 asks for a version step, and unread marks are kept as they are. It also needs
  a way to put marks back on replayed text, which has not been checked.

### Which command the copy commands and the jump act on

- The jump moves from the top of the view, as Ghostty's `jump_to_prompt` does. Copy acts on the command nearest the
  top of the view.
- Copy acts on the command under the pointer, from a context menu on the terminal. The palette and a key have no
  pointer, so they need another rule.
- Copy acts on the last finished command. The jump moves from the top of the view.
- A badge is a button. Clicking it offers Copy Command and Copy Output for that command.

These combine. The question is which ones ship, and what the palette and a key act on.

### What "copy output" copies

- Plain text of the output range, with soft-wrapped lines joined, as `scrollbackText` reads text today
- The same, with trailing blank lines trimmed

Constraints: an output can be as large as the scrollback, and ADR-08 bounds the main thread, so the read needs a size
bound or a path off the main thread. A command whose output was partly trimmed from scrollback copies what is left, and
the question is whether the user is told. The user's own copy never asks, per the clipboard policy
(`TerminalSurface/TerminalSession.swift:92`).

### Which keys and names the commands take

Ghostty's own defaults for the jump are Cmd-Up and Cmd-Down, which uniterm cleared with the rest of its bindings.
UTERM-013 says which keys uniterm reserves. ADR-17, still proposed, asks that one action read the same in the menu, the
palette, and a shortcut.

- Keys for the two jumps only, and no key for the copy commands
- Keys for all four
- No keys. The commands are in the palette and the menu, and the user binds what they want

### What the status bar segment shows

The selected tab's status bar shows the exit code of its last failed command
(`TerminalApplet/TerminalApplet.swift:1830`).

- It stays as it is. The badge and the segment both show a failure.
- It also shows the last command's duration.
- It goes away, since the badge shows the same code beside the command. A tab whose view is scrolled away from the
  failed command then shows nothing about it.

### Whether the patch is offered to Ghostty

- Keep the patch in uniterm's series only.
- Offer it upstream once it has shipped here. An accepted patch leaves the series at a later pin bump. This publishes
  code under the user's name, so the user makes the offer.

## Risks

- **Every Ghostty upgrade must carry an eleventh patch.** The patch reads Ghostty's grid internals, which change
  between releases. Likelihood: high, impact: medium. Mitigation: the patch only reads, through the iterator and the
  range function Ghostty's own jump and click use, so it follows code Ghostty keeps working. Its integration test fails
  at the pin bump when the patch no longer applies or no longer answers.
- **Carrying patches against the pin has no ADR.** ADR-07 bounds libghostty by its exact pin and says nothing about
  patches. Each proposal that added one decided for itself. Likelihood: certain, impact: low. Accepted: the practice is
  ten patches old, and this proposal adds one more of the same kind. A rule for patches is its own decision.
- **Marks are wrong for some shells and prompts.** A theme that redraws its prompt, or a shell that sends marks in an
  odd order, puts a badge on the wrong row or copies the wrong range. Likelihood: medium, impact: medium. Mitigation:
  the open question "What a command without marks shows" settles what uniterm does with marks that look wrong. M1
  records how the marks hold up under the shells and prompts the user runs.
- **A badge drifts from its row.** The badge is an AppKit view, and the row is drawn by Ghostty's renderer on its own
  thread. During a scroll or a resize the two can disagree for a frame. Likelihood: medium, impact: low. Mitigation: M2
  checks the badge against the row through scrolling and resizing, and the user's checks look at it in motion.
- **A badge covers text.** A badge over the grid hides whatever the row holds there. Likelihood: depends on the open
  question "Where a badge sits", impact: low. Mitigation: that question weighs it, and a mockup comes before the build.
- **A query reads terminal state on the main thread.** A slow query stalls the app. Likelihood: low, impact: high.
  Mitigation: the query is bounded by the rows on screen, or its bound is named, per ADR-08. M1 measures it.

## Milestones

### M1: The patch reports where commands are

**Status:** NOT STARTED

- A patch in `ThirdParty/ghostty-patches` reports each command's prompt, input, and output, in the shape the open
  question "How the patch hands over positions" settles
- The terminal surface protocol carries the report as uniterm's own types, and `make check-ghosttykit-imports` passes
- An integration test runs commands in a real shell and reads back where each one is, through a resize that reflows
  them, through scrollback trimming, and after `clear`
- A command's exit code and duration reach the protocol with the command they belong to, by the rule the open question
  settles, and a test pins that a trimmed command does not shift them
- The query's cost on the main thread is measured against a full scrollback, and the number is recorded in the As built
  block
- The As built block records how the marks hold up under each shell and prompt theme tried, including one that redraws
  its prompt

### M2: A badge shows a command's exit code and duration

**Status:** NOT STARTED

- A mockup of the badge is shown to the user before the build
- A finished command shows its badge where, and when, the open question "Where a badge sits, and which commands get
  one" settles
- The badge stays on its command's row through scrolling, a resize, a text size change, and scrollback trimming
- A tab with no marks shows what the open question "What a command without marks shows" settles
- A restored tab shows what the open question "Whether marks survive a restore" settles
- The status bar segment shows what the open question settles
- VoiceOver reads a badge

### M3: Jump to the previous and the next prompt

**Status:** NOT STARTED

- Two terminal commands scroll to the previous and to the next prompt, from the palette, the menu, and any key the open
  question settles
- Each command is unavailable, and says why, in a tab with no marks
- The jump never writes to the shell, and never moves the keyboard focus

### M4: Copy a command, and copy its output

**Status:** NOT STARTED

- Two terminal commands copy a command's text and its output, for the command the open question "Which command the copy
  commands and the jump act on" settles
- The copied output is what the open question "What copy output copies" settles, and a test pins it for wrapped lines
  and for an output partly trimmed from scrollback
- A very large output copies within the bound that question settles, without stalling the app
- Each command is unavailable, and says why, in a tab with no marks

### M5: The user's checks

**Status:** NOT STARTED

Checks that only a person can judge.

- The user looks at badges in a real session, at rest and while scrolling and resizing, and confirms the look
- The user runs the jump and the copy commands in the shells and prompt themes they use, and confirms each acts on the
  command they expect

## Decision Log

- 2026-12-21: Drafted from a feasibility check of UTERM-012 against the pinned Ghostty v1.4.0. Folding is blocked
  there, and the rest of UTERM-012 needs only command positions. The user chose to build that part now, on a patch that
  reports positions, and to keep folding deferred.
- 2026-12-21: Programs cannot read command marks. The user kept that out of scope, and asked for a note that it may
  come later. The note is in `spec/ideas.md`.
- 2026-12-21: UTERM-012 is narrowed to folding and the split of stdout from stderr, and stays deferred. The user chose
  this over leaving it as written and over superseding it.

## References

- ADR-01: only the terminal surface module talks to libghostty, and each new capability is a protocol addition
- ADR-04: no key comes from libghostty, and terminal actions are the terminal applet's
- ADR-07: libghostty runs in-process, bounded by its exact pin
- ADR-08: work on the main thread is bounded
- ADR-06: a change to an applet's saved payload, which applies only if marks are saved
- UTERM-012: shell blocks, which this proposal narrows
- Ghostty at the commit in `ghostty.pin`: `include/ghostty.h`, `src/Surface.zig`, `src/input/Binding.zig`,
  `src/terminal/page.zig`, and `src/terminal/PageList.zig`
- OSC 133, semantic prompts:
  https://gitlab.freedesktop.org/Per_Bothner/specifications/blob/master/proposals/semantic-prompts.md
