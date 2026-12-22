# UTERM-077 M1: Reopen a Closed Pane When the Window Fits It

Work-queue run started 2026-12-20, row 1 of 1. This report carries the run state.

The pane tree judges room on the layout the window shows. A closed pane reopens whenever the window holds the tree's
minimum, a split checks the target's shown frame, and a drag, a close, or a same-axis split sets the changed split's
weights from the lengths it means.

## Run state

The run starts from "8< --- snip ---", on `develop`. The specs live in this repo, so the code commits are the specs
commits.

| Milestone | Run status |
|---|---|
| UTERM-077 M1 | DONE |

No row is held or blocked. `proposals.py next` skipped no row.

`make ci-waiting-evidence`, run once at plan time: the waiting row UTERM-060 M5 is still WAITING. The first-try
measurement check FIRED, at 50 of 50 pull request runs since 2026-12-12T01:19:18Z. The flaky-test Count lines are all
WAITING. GitHub would not serve 57 app job logs, listed by the command.

## M1: Room checks and weights follow the shown layout

Status: DONE. Commit: "Judge pane room on the layout the window shows", which carries the proposal and this report.

### What it does

- The pane tree's fit check asks only whether the tree's minimum fits the size, since the shown layout clamps every
  pane to its minimum. A reopen, a `layOut` plan, and the new-window check all use it.
- A reopen keeps every recorded weight. The equal-share fallback is gone, since it could never fit where the recorded
  weight did not.
- A split checks the target's shown frame: each half along the axis, and the shown extent across it, must hold the
  minimum. The tree's minimum is still checked after, for a window smaller than it.
- A drag, a close, and a same-axis split set each changed split's weights from the lengths the operation means, over
  their sum. A zero move changes nothing.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make lint`, `make check` | pass |
| `PaneModelTests`, in the VM | 102 tests, 0 failures |
| `WindowKitTests`, in the VM | 1678 tests, 1 skipped, 0 failures |
| `PlaceholderPaneReviewUITests`, `PaneTreeUITests`, in the VM | 17 tests, 0 failures |

The scope is the plan's, under the project's "Test Scope" rule, and nothing widened. The changed files sit inside the
planned paths. The rule names the scope, so no design-critic reach check ran. The UI run opened no session outside the
build and left no crash report.

This Mac has no Xcode, so the package tests ran in the VM through `scripts/run-ui-tests-in-vm.sh test-package-select`.
`make test-package-select` fails on the host without Xcode.

The regression tests failed on the unfixed code: 31 of 101 failed, each for the reason the bug gives. The 0.4, 0.3,
0.3 reopen threw `belowMinimumSize`, the 0.05 reopen came back at 500 and 500, and the probe's column split was
refused. Two guard tests, an ancestor split that keeps its weights and the refused column split in an overflowing
window, pass on both trees. They pin behavior and are not regression tests.

Test cost: `PaneModelTests` 0.013 s of test time for 102 tests, `WindowKitTests` 170.5 s, `PaneTreeUITests` 60.6 s
for 14 tests, and `PlaceholderPaneReviewUITests` 36.5 s for 3.

### Best guesses

- A split counts as changed when it is the dragged one, or when its child count changed. A parent whose child a
  collapsed split's lone child replaces keeps its weights, since no length there moved. The proposal says "every split
  whose children changed", and a merge always raises the child count. If the guess is wrong, one condition changes.
- A zero drag is a move within the tree's 0.0001 tolerance, and it returns exactly 0.
- A refused split names the target in `belowMinimumSize` for either half, as before.

### Reviews

- Review: no blocking finding. It checked each best guess, each bullet's arithmetic, and the As built block.
- Review note, fixed: no test guarded the changed-split guess. A new test closes a pane so a split collapses beside a
  pinned sibling, and checks that the parent keeps its weights. It fails when every split is reweighted.
- Review note, dismissed: the settled decision still names the fallback test by its old name. The decision records the
  plan as it was decided, and the renamed test is easy to find.
- `adr-impact`: consistent with ADR-05 P5 and ADR-02. No conflict, no uncovered decision, no ADR candidate.

### Found along the way

- No bug.
- `proposals.py check` reports findings on other proposals that this run did not make: UTERM-080 and UTERM-082 have
  every milestone finished but are not `implemented`, and UTERM-048, 049, 052, 053, and 080 hold unanswered Pending
  overrides. `proposals.py freeze` reports hunks with origin `other` in UTERM-003, 017, 042, 058, 072, and 075. They
  are left for the user.
- The first-try measurement check fired. "Record the third first-try CI measurement" holds the report and moves the
  check's start.

## Row review

- Review of the row's range: no finding. It traced the WindowKit callers of the changed checks, and none relied on the
  old refusals or on weights that match lengths. Two notes, neither blocking: a same-axis split with no frame for its
  target would keep placeholder weights, which no real tree produces, and a drag or a close now rewrites a pinned
  pane's weight to its shown share, which the fourth decision intends.
- `adr-impact` on the range read the reweighting helper the milestone pass could not see. It found the helper keyed by
  node ID, consistent with ADR-02, and the reopen consistent with ADR-05 P5.
- The row finish marks UTERM-077 `implemented`, moves its row to `history.md`, and marks the bug
  `20261205-reopen-refused-in-a-window-that-fits-the-pane.md` fixed.

## Final review

- Review of the run's range, with the ADR review: no finding. The range adds or edits no ADR. It checked the
  measurement report's figures against each other and the script edit, which moves only the check's start and the report
  it names.
- Review note, dismissed: the fixed bug file keeps its old Estimate line. Other fixed bug files keep theirs as history.
- `adr-impact`: consistent with ADR-02, ADR-05, ADR-06, and ADR-13. No uncovered decision.
- The run made no ADR candidate, left no stash, and armed no timer.
