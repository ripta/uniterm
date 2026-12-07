# UTERM-039 M1: a controller's browser tabs are not capped

<!-- session-report owner: 57e28f08-52e3-47e1-a3ad-8cb8b8c1b516 -->

This is the third row of the `/work-queue next 3` run whose state and plan best guesses live in
`20261206-uterm-076-m3-real-screen-checks.md`. At the user's request, a snip marker sits right before this row and
another follows it, so this row lands alone. It has no dependencies.

## M1: Drop the cap

Commit: "Let a controller open as many browser tabs as the user can".

### What was built

- `controllerTabLimit` and its `busy` refusal are gone from the browser's remote `open`. The type's doc comment no
  longer lists a tab cap.
- `testAGrantMayOpenMoreThanSixteenTabs` replaces `testAGrantMayHoldOnlyAFixedNumberOfTabs`. It opens 17 tabs from
  one grant with a literal count, advances the opening budget's clock before each open, and checks that each open
  adds a tab. Another grant still opens beside it, and a tab the grant did not open still answers `notOwned`.
- `docs/scripting.md` no longer says a program holds at most 16 tabs in a pane.
- UTERM-005 and UTERM-037 carry "Superseded in part by UTERM-039" markers and Decision Log entries. UTERM-039's
  stale line citations are updated.

### Checks

| Check | Result |
| --- | --- |
| `make lint`, `make check` | pass |
| `make test-package-select PACKAGE_TESTS='BrowserRemoteTests BrowserBudgetTests'` | pass |
| the new test against HEAD's code | fails: `XCTAssertNil failed: "busy" - open number 17 was refused` |
| `proposals.py freeze` | no hunks for UTERM-005 or UTERM-037 |

Scope: as planned. No UI test mentions the cap.

The first run against the old code failed with an `InvalidTransition` error thrown out of a helper, which did not
show the refusal. The coordinator sent it back. The loop now reports each refusal directly, and the old code fails at
the 17th open with `busy`, as the bug describes.

### Best guesses

1. `docs/scripting.md` dropped the cap sentence, which the proposal had missed.
2. The citation for the page's own script-opened tab limit now points at the doc comment above the script new-window
   check in `BrowserApplet.swift`.

### Review

- adr-impact: consistent with ADR-14, ADR-15, and ADR-07. UTERM-075's opening budget bounds how often a controller
  opens tabs, so ADR-14 P15 holds.
- Reviewer: no findings above style. Two lines over width, in UTERM-005's marker and UTERM-039's M1 bullet. Fixed.
  UTERM-005's marker now sits on its own line.

## Row review

- Reviewer: no findings. The test change made after the milestone review is sound. The proposal was ready to freeze.
- adr-impact: no conflicts, deviations, or uncovered decisions.
- UTERM-039 is now `implemented`, the index says so, and the row moved to `history.md`, in "Mark UTERM-039
  implemented and move its row to history". A snip marker follows it, so this row lands alone.

## Status

M1 is DONE and UTERM-039 is implemented.
