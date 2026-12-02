# UTERM-026 M1–M4 presenter view and screen control

The user approved the work-queue plan on 2026-12-01. UTERM-024, UTERM-025, UTERM-032, and the ScriptWire prerequisite UTERM-063 M2 are implemented. This row has no deployment gate.

## Run state

| Milestone | Status |
| --- | --- |
| M1 Pane zoom | DONE |
| M2 Presenter view | DONE |
| M3 Live-move spike | DONE |
| M4 Pop Out Pane | DONE |
| Row review | QUEUED |
| Final review | QUEUED |

The run started on branch `agent/petunia` at the commit below. Specs and code live in the same repository.

- 8< --- snip ---

## Approved plan

- M1 adds reversible window-local pane zoom, keeps applets running, and wires the remappable user action and permission-gated controller commands. Test non-key-window focus with a host fixture. Exercise Zoom Slide from the real notes window in M2, where both ship.
- M2 extends placement and controller authority to a notes window and updates the presenter for notes and Zoom Slide. Physical display placement, mirroring, and shared Spaces get hands-on verification.
- M3 exercises live reparenting of a terminal and a text viewer, then records rendering, input, and focus results in the proposal.
- M4 builds on the validated live move and preserves the node ID in the new window under ADR-02. Settle bindings, undo, and close behavior using M3 evidence. A failed spike requires the user's decision before dropping M4.

Run formatting, lint, project checks, relevant package and UI tests, and proposal consistency and freeze checks at each milestone. Run the full UI suite at the row review. Independent code and ADR reviews cover each milestone, the row, and the final range. Approval covers implementation choices within the proposal and local commits on the current branch. Each milestone's As built block records its outcome.

The queue planner's GitHub evidence check completed. It reported FIRED for the later launcher clean-run recount and remapped shortcut failure checks, and WAITING for the app timeout check. None gates this row.

## M1 verification and review

The 265 selected package tests and the focused PaneTreeUITests zoom remap, hide, and restore case passed. Formatting, lint, proposal consistency, and diff checks passed. The default project check command hit SIGKILL launching the private WebKit scanner. The same scanner passed through explicit Bash on clean HEAD and the working tree. All project check recipes passed with `make check SHELL='/bin/bash -x -o pipefail'`. Playback continuity and focus after a real sheet closes remain hands-on checks. The implementation uses named string outcomes and a shared zoom record. The literal presenter notes-window Zoom Slide check moves to M2, with the equivalent host fixture in M1. The code review found stale amendment dates, which were corrected.

ADR review raised the repeatability of controller zoom under ADR-14 P15. The coordinator initially treated a rate budget as required and paused the run. The user directed the run to continue. On review, the effect is scoped to one authorized member in the caller's window, a window can hold one zoom, and the user can end it with Zoom Pane, a split, a close, or a focus move. These effect boundaries support the approved design under P15's target-bound option. The rate budget remains outside this milestone. The named M1 stash was applied and retained as a backup.

The freeze check reported pre-existing hunks attributed to other work in UTERM-001, UTERM-002, UTERM-004, UTERM-005, UTERM-007, UTERM-009, UTERM-013, UTERM-047, and UTERM-069.

M1 commit subject: Let a pane fill its window and return

## M2 verification and review

The presenter uses file-only grants for placement and one run-owned notes window. A two-window host fixture covers event metadata, zoom, and ownership cleanup. The presenter uses the system-reported primary display. Actual placement, mirroring, shared Spaces, and cross-window keyboard focus require hands-on verification.

The 191 targeted package tests, both presenter GUI tests, formatting, lint, explicit-Bash project checks, and proposal and diff checks passed. The first GUI shortcut attempt lost foreground focus to WezTerm. The rerun and exact-source rerun passed. Both review regressions failed before their fixes and passed afterward. The parser now rejects a stray closer after an escaped opening backtick. Placement failures identify a frame move or full-screen transition that may already have happened and retain the authority refusal without any compensating window action. All 77 focused package tests passed in the fix round. The ADR review found no conflict or new candidate.

M2 commit subject: Show a presenter deck and its notes in separate windows

## M3 verification and review

Two real offscreen AppKit windows hosted the same terminal and Markdown views before and after each move. Native destination key dispatch drove fresh Ghostty output and expanded a disclosure control in the retained WebKit document. Both moved views needed explicit first-responder assignment. The 28 tests in the affected classes, formatting, lint, project, proposal, and diff checks passed. Independent code and ADR reviews found no issues. M4 uses the evidence to preserve the pane ID and applet, transfer live applet-owned tab history, and handle foreground focus and host rebinding.

M3 commit subject: Verify terminal and Markdown views can move between windows

## M4 verification and review

The first session ended during M4, before its review. A run resumed on 2026-12-02 with a new plan approval. A fresh implementer continued from the partial work in the tree.

Pop Out Pane is a user-only View menu command with no default key. It moves the focused pane, live, into a new window. The pane keeps its ID, its applet, its tabs, and its sessions. Every authority over the pane ends: controllers acting from it, launch grants, the driver run, pending permission questions, and control mode. Session roots are re-keyed to the new window, oldest first. Files a script sent to the pane follow it. A moved Questions pane ends its open forms, and its tabs stay. A move is not a close, so it writes no reopen entry. Popping out a window's only pane closes the emptied window.

The code review confirmed two binding gaps in the first pass. A moved Questions pane kept forms its old window could no longer end. Files a script had sent to a moved pane were deleted on the next script request. Both are fixed with tests. The review also found an unordered session-root handoff, a missing test for the menu and key, authority tests that would miss the regressions they named, an unbounded wait in a test, and doc and comment gaps. All were fixed. The implementer showed each new test failing with its fix removed.

The ADR review found no conflict, deviation, or supersession. It noted that the node-ID candidate lacked a Decision Log candidate entry. Three candidates are now recorded as Declined: node IDs scoped to a window, a move carrying no authority, and the user's remap deciding a command's key.

The reach check found an access boundary, so M4 ran the full suites. The full UI suite passed 303 tests. The full package suite found two failures outside the M4 code.

- `ScriptStrictDecodeTests` failed every time. The M1 commit made call tags 20 and 21 live, and the test still used 20 as an unknown tag. This run caused it, so it was fixed first in its own commit, "Keep the strict-decode test's unknown call tag clear of live calls". The fix passed with the call-table and codec tests.
- A `DebuggerTests` worker-pause test failed once. It passed when run alone and on the next full run. It is the flake already listed in `spec/flaky-tests.md`, and the sighting is logged in "Log a third local sighting of the DebuggerTests worker-pause flake". The change reaches nothing the inspector uses.

The second full package run had no other failure. Scoped checks passed: 2082 targeted package tests, 19 tests in `WindowsUITests` and `PaneTreeUITests`, formatting, lint, `make check`, and the proposal check. The coordinator relied on the implementer's reading of the UI screenshot. It shows the moved shell keeping its variable in a new key window. The project has no per-file test cost target.

Best guesses for review:

- A moved pane's forms end as a revocation ends them, not as a user dismissal. ADR-11 rests this.
- The exec declaration moves idle, because it is saved data. The driver does not move.
- A move ends every grant rather than re-keying it. ADR-14 P2 and P10 rest this.

Left to the user: popping out a rendered Markdown viewer through the menu. A sibling test in the same file uses helper message type 22 as an unknown value and will go stale when type 22 is added. It passes today and is not filed.

M4 commit subject: Pop out a pane into a window of its own

## Row review

A holistic code review and an ADR review covered the whole row, from the run base to the M4 commit.

The ADR review found no conflict. It asked for two record fixes. The ADR-14 P15 reading behind controller zoom and window placement was recorded only in this report. It is now a Decision Log entry: each power is bounded by its targets. The entry "a move of a pane carries no authority with it" cited ADR-14 P3 and P10. It now cites P2, P7, and P11.

The code review found these, and all were fixed with tests that failed first where a defect existed:

- A moved Questions header said the asking pane "closed" when it only moved. It now says the pane that asked is no longer in this window.
- No test observed the window reference that a command event carries. The windowless forms of the call are removed, so dropping the window is a compile error.
- A script connection could keep acting for a pane after the pane moved, if the move's steps ran in another order. A connection's binding now names the pane it was made in. A real-host test and a real-window test pin it. One existing form test now expects a refusal rather than an ended wait, since the caller no longer acts for that pane.
- A disconnected caller saw the opened window's title and zoom in `list-windows`. It now sees only its binding, as for the source window.
- The presenter printed an error on every step after its slide pane popped out, and dropped notes silently after its notes pane popped out. It now ends with one message in the first case, and posts one notice and keeps stepping in the second. A popped-out source terminal is revoked, as built.
- Popping out a zoomed pane already ended the zoom. Tests now pin it for a user zoom and a controller zoom.
- The scripting docs and Janet docstrings for `list-windows`, `list-panes`, `open-window`, and `place-window` were stale or thin, and `docs/scripting.md` lacked the new calls, the event's window field, and the presenter's notes and permissions. All were updated.
- The test cited for "no script call names a window command" proved little. A sweep that sends every registered window command through the shared dispatch replaces it. The As built claim now rests on what pins it.
- The Decision Log is back in date order, and the M3 spike tests and several doc comments gained their reasons.

The changes reach script authority, so the round ran the full suites. The full package suite passed 5027 tests, and the full UI suite passed 303. The scoped runs, formatting, lint, `make check`, and the proposal check also passed. The `DebuggerTests` flake did not recur. New decoder-helper crash reports come from tests that make the helper abort on purpose. One xctest crash report at 01:54 came from a fail-before run of a draft test, and the final test has no such index.

The reviewer asked whether DONE fits M1, M2, and M4 while their bullets hold checks only the user can run. The work-queue rule settles it: such checks move into a milestone of their own by amendment. The next round does that.

## Independent review of M1–M3

The user asked for this review. A different harness implemented M1 through M3. A fresh reviewer read only their committed range, unanchored on earlier reviews. It found no confirmed correctness or security defect in that code. It found weak proof: missing tests for controller unzoom, for the consent gate on the three new screen powers, for slide-mode note stripping, and for the paths that end zoom. Several presenter tests would pass with the behavior broken. It also flagged a fit check that a fresh window skips, and a presenter UI test that depends on the display arrangement. Those two need a trace. A doc comment on the wrong overload was fixed in the row review round, since it touched the same protocol. The rest goes to the next round.

Row review commit subject: Fix what the presenter and pop-out row review found

## M1–M3 review fixes

Each finding was checked against UTERM-026's decisions and the ADRs before any behavior changed. No user decision changed.

Two traces confirmed defects, and both are fixed with tests that failed first:

- A fresh presenter window skipped the fit check that an existing window applies. It could open with panes below their minimum size. The layout is now refused before the window registers, with the same reply an existing window gives, and the run keeps its one window.
- The presenter UI tests moved the window onto the host's second display and into full screen when one was attached. They now launch with a debug-only setting that gives the presenter one display.

The third trace, that each window keeps its saved layout on its own, holds. A test now pins it.

The rest added proof that the code already met its checks. Each new test failed under a mutation of the code it pins.

- The consent gate and approval wording for `:pane-zoom`, `:window-open`, and `:window-placement` are tested per kind. Dropping a kind from the file-only set fails a test.
- Controller unzoom, ownership refusals, and the zoom report's origins are tested.
- The paths that end zoom are tested, and two UI tests cover the keyboard after a controller zoom. Removing only the explicit end of zoom in `remove` or `layOut` is not caught, since moving focus already ends zoom there.
- Three presenter tests that passed with the behavior broken now check the group release, the frame move, and every display and zoom message.
- Slide-mode note stripping is tested. It now drops only the notes placeholder `<!--um-notes-->` rather than every empty comment, so an author's own empty comment keeps its meaning. The earlier `<!---->` form never reached `main`. A presentation saved from this branch's own builds would show an extra break after relaunch.
- Default throwing stubs for opening and placing a window are gone from the window API, so a conformer must implement them.

New milestone M5 holds the 10 checks only the user can run. They cover playback while hidden, focus after a real sheet, physical display placement, full screen, mirroring, shared Spaces, three or more displays, the Cmd-` return after Zoom Slide, and a Markdown pop-out. M1, M2, and M4 keep DONE, and their As built blocks point at M5. UTERM-026 stays accepted until M5 is done.

The full package suite passed 5048 tests, and the full UI suite passed 305, with no crash reports. Scoped UI runs, lint, `make check`, and the proposal check passed. A needless `try` in `DeclaredFileTests` was removed.

Best guesses for review:

- M5 holds the hand checks, rather than reopening M1, M2, and M4.
- A presenter window has a fixed pane area, and a layout that does not fit is refused rather than growing the window.
- A disconnected run still owns its group, so it can end a zoom on a member it owns.
