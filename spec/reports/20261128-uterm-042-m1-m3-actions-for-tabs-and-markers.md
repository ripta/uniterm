# UTERM-042 M1-M3: actions for tabs and their markers

Started 2026-11-28, as the second row of a `/work-queue next 8` run. The run's state is in
[the UTERM-023 M1 report](20261128-uterm-023-m1-the-command-starts-clean.md). Every commit is in this repo, on
`agent/petunia`.

The row depends on UTERM-041 M2, which is DONE. Its base is "Move UTERM-023 M1's finished row to history".

## Best guesses from the plan

- M1 asks for a failing test first of `20261121-revoked-controller-stays-on-badge`. That bug was fixed on 2026-11-22,
  so its test pins the fix and is recorded that way.
- M2's tab menu is a host-supplied menu provider, per "The menu builds from host state".
- M2's checks that need UTERM-019's unsent-input question or UTERM-062's map Save are tested through the host API
  with fixture applets where the code exists. Otherwise the check moves by amendment to the milestone that builds what
  it needs. A user-decided decision is never reworded.
- A driver's number is its `GroupOwner.id`, unique within its window.

## UTERM-042 M1

### What was built

- A pane's badge lists one "Revoke <name>" item per controller, drivers included. Each item has a reach subtitle and
  sits beside "Revoke All Controllers". The palette lists the same entries for the target pane.
- Revoking one controller ends only its grant, in every window, per ADR-14 P6. A driver keeps its own pane's channel.
  Other controllers are untouched.
- A driver reads "<program> (driver N)" everywhere: the badge, the chip, suspension lines, status producer names, and
  permission subjects.
- "Revoke Controller" is "Revoke All Controllers" in the badge, the palette, and the File menu. Its ID is unchanged.
- An entry whose controller already ended changes nothing and posts a notice.

### Implementer best guesses

- `20261121-owner-end-withdraws-other-owners-launches` cannot happen. A pane belongs to exactly one group's members,
  so `owner(of:)` always names the group whose end releases it. The reviewer traced `PaneTree.releasing` and agreed.
  The nested tests pin the behavior and could not fail first. No owner was added to launch requests. If wrong, launch
  requests would carry their owner. The bug file is still open for triage to close.
- `20261121-revoked-controller-stays-on-badge` was fixed on 2026-11-22. Its test pins the fix. M1's two "a failing
  test shows" checks were amended to say so.
- A driver's reach line names "this window" and its applet type, since windows have no visible numbers.
- The two-driver test uses two slides panes, since no map pane takes a driver yet.
- UTERM-028's "Revoke Controller" mentions stay. One describes UTERM-004's shipped wording. The other is a dated log
  entry.

### Review

- Reviewer: no correctness or security defects.
  - PLAUSIBLE, fixed: the nested-launch test never revoked the inner owner from the outer pane. It is now two tests
    that cover both orders.
  - PLAUSIBLE, fixed: the driver test asserted only "this window". It now asserts the full reach line with the type
    name.
  - PLAUSIBLE, fixed: a driver in another pane read "Its grant ends everywhere" after "in this window". It now reads
    "Its grant ends in every window." The fallback with no type reads "Driver in this window."
  - CONFIRMED, fixed: two comments past the wrap width, and a bug link broken across lines in the As built block.
  - Noted: no UI test covers a per-controller revoke entry, since a UI test cannot start a live controller. The package
    tests own that contract.
- adr-impact: consistent with ADR-14 P6, P7, P8, and P11, ADR-17 P1 and P2, and ADR-04. No candidates.

### Checks

- `make fmt-check lint check`: pass. `make build` and UI `build-for-testing`: pass.
- Touched package classes: 190 tests before the review, and 83 after it, all passing.
- `make test-app-select UI_TESTS='PaneControlUITests CommandPaletteUITests'`: the first run had 16 tests and 1 failure,
  `CommandPaletteUITests/testCommandTAfterDismissOpensATabInThePriorPane`. It failed in its first `waitForTerminal`
  (`UnitermUITestCase.swift:221`): no terminal appeared within 15 s of launch, before the palette was shown. That
  path does not run this milestone's code. The test passed alone in 2.7 s. The ordered rerun after the review fixes
  passed all 16 tests. The cause is unresolved. A passing rerun proves nothing, so this is recorded as an unowned
  failure of the launch's first terminal.
- `caffeinate -dimsu make test-package`: 3506 tests, 10 skipped, 0 failures, in 306 s.
- Test cost: the new package tests finish in about 1 s each.

### Left to the user

- A visual check of the subtitled per-controller items on a real controller's badge.
