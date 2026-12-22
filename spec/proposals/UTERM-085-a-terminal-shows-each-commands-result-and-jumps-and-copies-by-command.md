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
call, not a key binding, and it works without the patch. The patch is what lets the jump say it is unavailable in a
tab with no marks.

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
- Ghostty's render action, which uniterm ignores today (`TerminalSurface/GhosttyCallbacks.swift:156`). Ghostty sends it
  when its surface gets a redraw message (`src/Surface.zig`, `redraw`). Not traced: what sends that message, and
  whether it comes for every frame whose marks changed. M1 traces it first.
- A new action from the patch that says the marks changed. It is a second addition to the C API, and the one trigger
  known to cover a command's start and a prompt redrawn in place.

### How a command keeps its exit code and duration

Ghostty does not store either one. It times a command on the surface and sends both with the finished action, then
forgets them (`src/Surface.zig`, `command_timer`). A badge needs them for every command on screen, not only the last.

- The patch stores them in Ghostty's grid, beside the mark, and the query returns them with the rows. They move with
  the rows through trim and reflow. The patch then changes what a row stores, and reflow copies a row's fields one by
  one (`src/terminal/PageList.zig`), so the patch changes reflow too.
- uniterm stores them, keyed by a number the patch gives each command. The patch counts commands per surface, sends the
  count with the finished action, and returns it with each command's rows. The number has to stay with its command
  through trim and reflow. In the grid, that changes the same code as the option above, for one value instead of two.
  In a table like the next option's, it does not.
- The patch keeps a table of commands outside the grid, each holding a tracked pin, its exit code, and its duration.
  Ghostty already moves a tracked pin through reflow, and marks it as garbage when its page is trimmed
  (`src/terminal/PageList.zig`, `trackPin`), so a trimmed command leaves the table. The grid's layout does not change.
  Not traced: what thousands of tracked pins cost, since Ghostty updates every one on a page operation. A cap at the
  commands still in scrollback would bound it.
- uniterm stores them in order of arrival, and matches them to commands by counting prompts from the bottom. Needs no
  stored identity, and it is the only option whose patch writes nothing in Ghostty. Leaves undone: a trimmed or cleared
  command shifts the count, so a badge can show another command's result.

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

### What a command without marks shows, or with marks that are wrong

Marks come from the shell. Several cases have none, or have wrong ones:

- A shell with no integration: a shell Ghostty does not detect, or a tab in program mode. macOS's own `/bin/bash` is
  one. libghostty gives it no integration (`TerminalSurface/ScrollbackReplay.swift:58`), so a user whose login shell is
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

Still to settle with it: whether jump and copy are unavailable or hidden while the alternate screen is up, and what the
copy commands do when the marks they find look wrong, such as an output range of no rows.

### Whether marks survive a restore

A restored shell tab replays its saved scrollback as plain text above the first prompt
(`TerminalApplet/TerminalApplet.swift:1320`). The save reads text only (`TerminalSurface/TerminalSession.swift:285`).
So with no rule for it, restored scrollback has no marks: no badges, and no command to jump to or copy above the first
new prompt.

- Marks do not survive. Restored text is plain, as it is today. The layout file does not change. Leaves undone:
  Ghostty's `selectOutput` treats the restored text above the first prompt as one output that runs from the top of the
  screen, so the copy commands need a rule for it.
- The save keeps each command's place, exit code, and duration, and the restore brings the badges back. This changes
  the terminal's saved payload, so ADR-06 asks for a version step, and unread marks are kept as they are. The replay
  is printed into the pty by a launcher (`TerminalSurface/ScrollbackReplay.swift:52`), so marks written into the
  replay would mark rows. Two things stand in the way. The replay's filter drops every control character, ESC
  included (`ScrollbackReplay.swift:42`). A replayed start and end pair would also run Ghostty's timer, so each
  restored command would send a finished action with a duration near zero, and overwrite the status bar's exit code.
  A replay would write prompt marks only, or the patch would hold those actions back, and the saved codes and
  durations would reach uniterm another way.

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

### What "copy output" copies

- Plain text of the output range, with soft-wrapped lines joined, as `scrollbackText` reads text today
- The same, with trailing blank lines trimmed

Constraints: an output can be as large as the scrollback, and ADR-08 bounds the main thread, so the read needs a size
bound or a path off the main thread. A command whose output was partly trimmed from scrollback copies what is left, and
the question is whether the user is told. The user's own copy never asks, per the clipboard policy
(`TerminalSurface/TerminalSession.swift:92`).

### Which keys and names the commands take

Ghostty's own defaults for the jump on macOS are Cmd-Up and Cmd-Down, as in Terminal.app, and Cmd-Shift-Up and
Cmd-Shift-Down (`src/config/Config.zig`). uniterm cleared them with the rest of Ghostty's bindings.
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

- Keep the patch in uniterm's series only. It is then reapplied, and fixed where it no longer applies, at every pin
  bump.
- Offer it upstream once it has shipped here. An accepted patch leaves the series at a later pin bump. This publishes
  code under the user's name, so the user makes the offer.

## Risks

- **Every Ghostty upgrade must carry an eleventh patch.** The patch reads Ghostty's grid internals, which change
  between releases. Likelihood: high, impact: medium. Mitigation: the patch finds commands through the prompt iterator
  that Ghostty's own `jump_to_prompt` uses, so that part follows code Ghostty keeps working. The range function it
  would use for a command's output, `highlightSemanticContent`, is what Ghostty's own Cmd-triple-click uses to select
  a command's output, through `Screen.selectOutput` (`src/Surface.zig`, `src/terminal/SelectionGesture.zig`). The
  libghostty-vt C API calls it too. So both follow code Ghostty ships. Every option but one for "How a command keeps its
  exit code and duration" also has the patch write state in Ghostty. The patch's integration test fails at the pin bump
  when the patch no longer applies or no longer answers.
- **Carrying patches against the pin has no ADR.** ADR-07 bounds libghostty by its exact pin and says nothing about
  patches. Each proposal that added one decided for itself. Likelihood: certain, impact: low. Accepted: the practice is
  ten patches old, and this proposal adds one more of the same kind. A rule for patches is its own decision.
- **Marks are wrong for some shells and prompts.** A theme that redraws its prompt, or a shell that sends marks in an
  odd order, puts a badge on the wrong row or copies the wrong range. Likelihood: medium, impact: medium. Mitigation:
  the open question "What a command without marks shows, or with marks that are wrong" settles what uniterm does with
  them. M1
  records how the marks hold up under the shells and prompts the user runs.
- **A program's output forges a command.** Ghostty takes OSC 133 from any output, so a file shown with `cat` can add
  a command with a clean exit code, hide the real command's result, or put its own text behind Copy Command.
  Likelihood: low for a file written to deceive, medium for a recorded session shown by accident, impact: medium.
  Mitigation: the open question "What a command without marks shows, or with marks that are wrong" settles the rule.
  Until it does, this risk is open.
- **A badge goes stale.** The badges redraw only when something tells uniterm to ask again, and Ghostty sends nothing
  when a command starts or a prompt is redrawn in place. Likelihood: medium, impact: low. Mitigation: the open question
  "How the patch hands over positions" names the trigger, and M2 checks a badge after each of those events.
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
- The As built block records what sends Ghostty's redraw message, and whether Cmd-triple-click selects a command's
  output in uniterm today
- A prompt the shell draws again, as after a resize, does not count as a new command
- A command that trim, `clear`, or a reset removed is never returned, at its old place or at the top of the screen
- When the settled answers give a command an identity, it is never used again in its tab, so one taken before a `clear`
  or a reset reads as gone
- Whatever the patch stores per command is measured at the scrollback limit, and the number is recorded in the As built
  block
- The query's cost on the main thread is measured against a full scrollback, and the number is recorded in the As built
  block. A tab with no marks and a full scrollback stays within the bound, and does not walk every row
- The As built block records how the marks hold up under each shell and prompt theme tried, including one that redraws
  its prompt

### M2: A badge shows a command's exit code and duration

**Status:** NOT STARTED

- A mockup of the badge is shown to the user before the build
- A finished command shows its badge where, and when, the open question "Where a badge sits, and which commands get
  one" settles
- The badge stays on its command's row through scrolling, a resize, a text size change, and scrollback trimming
- A command whose shell reported no exit code shows no code, and never reads as a failure
- A badge is right after a command starts, after it ends, and after the shell redraws its prompt in place
- Output that scrolls without pause asks for positions at most once a frame, and the main thread stays within its bound
- A tab with no marks, and a tab whose output held marks, show what the open question "What a command without marks
  shows, or with marks that are wrong" settles
- A restored tab shows what the open question "Whether marks survive a restore" settles
- The status bar segment shows what the open question settles
- VoiceOver reads a badge

### M3: Jump to the previous and the next prompt

**Status:** NOT STARTED

- Two terminal commands scroll to the previous and to the next prompt, from the palette, the menu, and any key the open
  question settles
- Each command is unavailable, and says why, in a tab with no marks
- A jump in a tab with no marks does not walk the whole scrollback
- The jump never writes to the shell, and never moves the keyboard focus

### M4: Copy a command, and copy its output

**Status:** NOT STARTED

- Two terminal commands copy a command's text and its output, for the command the open question "Which command the copy
  commands and the jump act on" settles
- The copied output is what the open question "What copy output copies" settles, and a test pins it for wrapped lines
  and for an output partly trimmed from scrollback
- A very large output copies within the bound that question settles, without stalling the app
- Output that scrolls, and a program that takes the alternate screen, while a copy runs never put another command's
  text on the clipboard
- Finding a command for a copy does not walk the whole scrollback on the main thread
- Text printed after a command ends and before the next prompt, such as a job notice, is in or out of that command's
  output by a rule a test pins
- A copy on restored text above the first prompt does what the open question "Whether marks survive a restore" settles
- Each command is unavailable, and says why, in a tab with no marks

### M5: The user's checks

**Status:** NOT STARTED

Checks that only a person can judge.

- The user looks at badges in a real session, at rest and while scrolling and resizing, and confirms the look
- The user runs the jump and the copy commands in the shells and prompt themes they use, and confirms each acts on the
  command they expect. A tab running macOS's `/bin/bash` shows what a tab with no marks should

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
