# UTERM-033 M1: reclaim a restored group

<!-- session-report owner: 57e28f08-52e3-47e1-a3ad-8cb8b8c1b516 -->

This is the fourth row of the `/work-queue next 3` run whose state lives in
`20261206-uterm-076-m3-real-screen-checks.md`. The user added it to the run on 2026-12-06. It starts after the snip
marker that follows UTERM-039, and it lands in one batch with UTERM-048 M1. It has no dependencies.

The user decided on 2026-12-06 that the adoption row says, for each member whose body passes keys to controller
commands, that keys pressed there reach that controller's declared commands.

## M1: Adopt a restored group

Commit: "Let a controller adopt the group its earlier run left, with the user's approval". The bug it found is filed in
"File the missing tab grant for adopted restored panes".

### What was built

- The layout envelope is now version 5. A saved group carries `"controller": {"artifact", "kind", "id", "value"}`,
  spelled as the policy file spells a selector. A version 4 file upgrades with no records. An older build keeps a
  version 5 file aside, byte for byte. A record that cannot be read, or names a driver, reads as none.
- A group records its owner's verified selector when it is created and on Give Group, and only for a live, verified,
  non-direct run acting from the group's source pane. Otherwise the record is cleared. It survives the run ending.
- `uniterm/adopt-group`, ScriptWire call 27, no arguments, pane-control power. Refusals before any lookup: an external
  caller, an undeclared or direct-client run, a disconnected source, and a run that already owns a group at its source.
  A waiting request from the same run is busy. Every other outcome is `{:outcome ...}`: `none-waiting`,
  `cannot-adopt`, `denied-earlier`, `allowed` (with members), `denied`, or `withdrawn`.
- A Pending Requests row with Allow and Deny only. It names the controller by its selector, labels an unsigned file's
  declared name and ID as claimed, escapes member titles, and says for each member whose body passes keys to
  controller commands that its keys reach that controller.
- Allow rechecks everything, adopts, and enables each member's saved mode through the chrome path. It never enables
  the source, and starts no exec driver.
- Badge lines for a waiting request, a group that cannot be adopted, and a record that does not match. Give Group is
  hidden for every run waiting on the group.
- `ControllerKeyPassing.bodyPassesControllerKeys`, answered by the text viewer from its saved description.

### Checks

| Check | Result |
| --- | --- |
| `make lint`, `make check` | pass |
| full `make test-package` | pass, before and after the fix round, about 14 minutes |
| `make build`, `xcodebuild build-for-testing` | pass |
| `make test-app-select` RestoredGroupAdoptionUITests, PendingRequestsUITests, PaneControlUITests, LayoutUITests, PresentationUITests, coordinator, first try | did not start: macOS asked for UI automation authentication, and nobody answered within 60 seconds |
| same, second try | 24 of 26 passed; both new tests failed (see below) |
| same, after the fix round | 26 of 26 passed |
| `proposals.py freeze` | no UTERM-004 hunks |

The coordinator viewed the screenshots. The restored member's badge menu shows the waiting line naming the run. After
Allow, the window holds the source terminal and the restored text viewer, both remote-controlled, and no new pane.

The two first-run UI failures:

1. The deny test's script died at its layout after Deny, with "does not fit". A fresh layout wraps the source inside
   the restored group, and the source then gets only a slice of the row. The product follows the existing layout
   rules, which apply without adoption too. The test now stacks the new pane in a column, and its script names the
   call and error kind when one fails.
2. The allow test captured the badge menu before it had a frame. It now waits for the menu's frame.

### Best guesses and deviations

The rulings in the plan, each logged in the proposal as `(autonomous)`:

1. Direct clients never match a record. They, a REPL, and a question-only session get the undeclared refusal.
2. The undeclared refusal and the "already owns a group at its source" refusal are new code with fixed text.
3. An external caller is refused before any lookup with the existing "open a pane first" text.
4. A group an exec driver made records nothing, though drivers now have verified selectors, since the exec wire has
   no adopt call.
5. A suspended run may adopt. Its request is not withdrawn on suspension.
6. A source disconnected while the request waits withdraws it. This is an addition, and it only narrows.
7. An unreadable record is dropped and not written back. This departs from ADR-18 P2, which is proposed.
8. The skew check's "changed message" half rests on the existing strict-decode tests, since M1 changes no message.
9. Two ADR-09 references stay inside text that credits the user. The others now read ADR-14.

Deviation from the plan: the record conversion lives in WindowKit's `GroupRecords.swift`, not ControllerTrust, to keep
LayoutKit free of a new dependency.

### Bugs found

- An adopted, or Given, restored terminal or browser pane gives the controller no tab, so tab-scoped commands answer
  not found. Give Group has the same gap today. Which tabs a hand-over gives is a design call. Filed as
  `spec/bugs/20261206-adopted-restored-members-give-the-controller-no-tab.md`, with options and a workaround.
- Filing a request never refreshed the badges. Found by the new tests, and fixed in the milestone.

### Review

- adr-impact: no accepted-ADR conflict. ADVISORY under ADR-18, which is proposed: the dropped unreadable record,
  recorded in the proposal. ADVISORY under ADR-17, which is proposed: one action read "take back" in one place and
  "adopt" in two. Fixed to "adopt". The badge's existing "Keys taken by" line names a different fact, and stays.
- Reviewer, five findings:
  1. A withdrawal left a stale waiting line on the stored badge. Fixed, with a test that fails without the fix.
  2. New badge lines put a controller's claimed name in raw, and a newline could fake a line. Fixed with the escape
     helper, and a test.
  3. Give Group hid only the first waiting run. Fixed for every waiting run, with a test.
  4. Proposal lines over width. Fixed.
  5. A long test literal. Split.

## Row review

- Reviewer: no findings. Every M1 check matches a test or the code. The bug file describes a limitation the proposal
  leaves open, not an unmet check. The proposal was ready to freeze. A References line for ADR-18 was added.
- adr-impact: no accepted-ADR conflict, deviation, or uncovered decision. ADVISORY under ADR-18, which is proposed,
  for the dropped unreadable record, as the proposal records.
- UTERM-033 is now `implemented`, the index says so, and the row moved to `history.md`, in "Mark UTERM-033
  implemented and move its row to history".

## Status

M1 is DONE and UTERM-033 is implemented. Open for the user: the filed bug on tab grants for adopted restored panes,
and the ADR-18 tension if ADR-18 is accepted.
