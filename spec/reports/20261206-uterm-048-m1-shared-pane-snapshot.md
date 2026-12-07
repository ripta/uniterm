# UTERM-048 M1: the shared pane snapshot

<!-- session-report owner: 57e28f08-52e3-47e1-a3ad-8cb8b8c1b516 -->

This is the fifth row of the `/work-queue next 3` run whose state lives in
`20261206-uterm-076-m3-real-screen-checks.md`. The user added it to the run on 2026-12-06. It lands in one batch with
UTERM-033 M1. It has no dependencies, and it waits on neither of the bug fixes UTERM-048 M2 needs.

## M1: The shared snapshot

Commit: "Build list-panes from one pane snapshot that reads only what it reports".

### What was built

- `PaneSnapshot`, a `Sendable`, `Equatable` value with a field mask, built by `MainWindowController.snapshot(of:
  reading:)`. It holds window state, contract fields, the description with its verbatim and undo-only parts, the tabs
  by ID, and raw tab owners. Each read sits behind its mask bit. It calls only getters and `describe()`, sends no
  lifecycle event, and mints no identity.
- An accessor for a field that was not read traps in debug builds and answers a safe default in release.
- `ListPanesProjection`: the one read-scope gate, the masks for `list-panes` and for adopt-group member records, and the
  record builders. Only the projection mints identities and cleans text with `reported`.
- `list-panes` and adopt-group's member records now project from the snapshot, with output unchanged.
- The owner words come from raw-value `ownerKind` helpers that Find shares.
- `PlaceIdentities` gains `issuedCount` and `isIssued(_:)`, which mint nothing.

### Checks

| Check | Result |
| --- | --- |
| characterization tests on the old code | pass |
| `make lint`, `make check` | pass |
| full `make test-package` | pass, before and after the fix round |
| `make build`, `xcodebuild build-for-testing` | pass |
| `make test-app-select UI_TESTS='ScriptRunUITests ReplUITests RestoredGroupAdoptionUITests'`, coordinator | 21 tests, 0 failures |
| `proposals.py check` | only the coordinator's queue finding |

Scope: as planned, widened by RestoredGroupAdoptionUITests, since adopt-group's member records moved onto the
snapshot. The fix round changed no UI code, so the UI classes were not rerun.

### Best guesses

The rulings in the plan, each logged in the proposal as `(autonomous)`:

1. M1's check text named script tab numbers, which no longer exist. It now names the opaque identities that only the
   projection mints.
2. adopt-group's member records build from the same snapshot, so one builder serves both.
3. The snapshot holds tab owners raw. The read-scope gate read stays in the projection. Both are explicit additions.
4. Controllers sit in the snapshot raw, behind their own bit. Their identity rows are M2's.
5. UTERM-033's per-pane state stays out of the snapshot, and M1's As built lists it for M2 to decide: a group's saved
   controller record, a pending adoption request, and a saved control intent. Per the project's rule on hidden state
   flow, this goes to the user.
6. Stale text M1 did not touch, such as M2's risk about the directory bug that UTERM-050 now owns, is noted, not
   amended.
7. Every unread-field accessor traps only in debug, and answers a safe default in release.

### Review

- adr-impact: consistent with ADR-02, ADR-03, ADR-05, ADR-13, ADR-14, ADR-17. One candidate below the bar: a read of
  a pane mints no script identity, and only the projection does. Not recorded. Raise it if M2 makes components depend
  on it.
- Reviewer: no change in `list-panes` output, and no read outside the mask. Five findings:
  1. `control` and `tabs` trapped in release, while the rest asserted only in debug. Fixed: uniform debug trap and safe
     release default.
  2. The As built overstated the trap. Fixed.
  3. Production key-set constants no code read, and a test that derived its expectation from them. Fixed.
  4. Unused test bindings. Fixed.
  5. No read-count proof for a hidden adopt-group member. Added.

## Row review

- adr-impact: no conflict, deviation, supersession, or uncovered decision.
- Reviewer: the range meets M1's checks, fits UTERM-033's adopt-group code, and leaves M1 ready for M2. Two findings,
  fixed in "Prove list-panes mints identities only for what it reports":
  1. The non-minting accessors on the identity table served only a test that could not fail, since the snapshot takes
     no identity table. Both are gone. A `list-panes` test now counts the table's draws and shows the listing issues
     identities for exactly the panes and tabs it returns, and none for a pane the caller may not address.
  2. The hidden adopt-group member's title-read test was coupled to how often window chrome reads titles. It now
     counts reads only across building the member records.
- Best guess in that fix: the window set's identity table became an internal `var`, so a test can swap in a table
  with a counting draw before a window opens. A window takes the table when it opens. The alternatives were an init
  parameter, which an internal type cannot default on a public init, or a counting accessor only tests read.
- Checks: `make lint`, `make check`, `make build`, and the five touched package test classes, 89 tests, all pass.
- The row moved to `history.md`. UTERM-048 stays `accepted`, since M2 to M5 remain.

## Status

M1 is DONE. Open for the user: the per-pane state UTERM-033 added, which M2 must decide whether the panel shows.
