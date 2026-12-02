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
