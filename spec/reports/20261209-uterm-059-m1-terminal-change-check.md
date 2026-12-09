# Work-queue run: UTERM-059 M1, the terminal's change check never encodes every tab

Second row of the run that began 2026-12-08. The run state, the base commits by subject, and the held rows are in
[the first row's report](20261208-uterm-068-m1-m4-browser-content-blocking.md). The user added this row on
2026-12-09 and approved a plan addendum for it.

Row base: the snip commit after "Move the content blocking row to history".

## Plan for the row

The terminal adopts the saved-state revision. It answers the saved description itself from a record kept on each
tab. `describe()` becomes that plus the closed-tab undo part.

Check scope: `make lint`, `make check`, `make test-package`, and
`make test-app-select UI_TESTS='LayoutUITests TabsUITests'`. Restore and reopen are what a stale record breaks. No
shared UI helper changes, so no full UI suite.

## Best guesses from the addendum

- **The record is rebuilt whenever any saved field changes, not only the directory.** The proposal says "only when
  the tab's reported directory really changes". The code also writes the scrollback ID at quit and the start path at
  session start. A record that ignored them would lose scrollback restore. The proposal's text is amended. If wrong,
  the rebuild sites narrow to the directory.
- **A restored tab builds its record at restore and again when its start directory resolves.** The proposal says
  "once". The second build is the directory resolving, which is a real change.
- **The timing check compares counted work, not wall-clock time**, with the wall-clock figures recorded. A
  wall-clock comparison of 10 against 1,000 tabs would be a flaky test.

## From the first row

On the rebased tree, after the first row's fixes, `make test-app-select` ran `BrowserBlockingUITests`,
`BrowserUITests`, and `BrowserPageUITests`. All 36 tests passed.

## M1: The terminal's change check and save encode no tab

Commits: "Wait for the close step to be claimed before a test reopens the pane", then "Save the terminal from
records kept on each tab".

### What was built

- Each terminal tab keeps its saved record. Its start, reported directory, and scrollback ID have one writer each,
  and each writer rebuilds the record only when a saved value really changed.
- The terminal has a saved-state revision. It moves on a record rebuild, on a change to the tab list, and on a
  selection change. A title, a link hover, a remote host, and a command finish move nothing.
- The terminal answers the saved description itself, from the kept records. `describe()` is that plus the closed-tab
  undo part, so the two cannot disagree.
- The bug `20261122-terminal-describe-encodes-every-tab-at-each-change` is closed.

### Checks and scope

Scope as planned. All changes sat under `Sources/TerminalApplet`, `Tests/`, and `spec/`.

- `make fmt`, `make lint`, `make check`: pass.
- `make test-package`: pass after the last source edit. The first full run had 6,565 tests and one failure, below.
- `make test-app-select UI_TESTS='LayoutUITests TabsUITests'`: 25 tests, pass. It ran before the review fixes. The
  coordinator ran both classes again on the final tree; see the row review.

### Numbers

Counted through a real window at 10 and at 1,000 tabs: a burst of 50 title changes encodes 0 tabs and calls for 0
saves. A save encodes 0 tabs. A directory change encodes 1 tab. On a debug build, one saved description took about
5 µs at 10 tabs and about 190 µs at 1,000. Those times are printed, not asserted.

### Best guesses

All three come from the addendum the user approved, and the proposal's text is amended to match.

- The record rebuilds on any saved field: the directory, the start path, and the scrollback ID.
- A restored tab builds its record once when made. It rebuilds once more only if its start directory resolves to a
  different path.
- The cost check asserts counted encodes, not time.
- New in the fix round: `TerminalDescription.Tab` has a hand-written `encode(to:)` that writes the same three keys
  and bumps a lock-guarded counter. It exists so a test can count tab encodes. If the user would not have a
  test-only counter in product code, the count moves behind an injected encoder.

### Review findings

- CONFIRMED by mutation, fixed: the cost test passed trivially, since no window was attached. A save that encoded
  every tab would have passed it. The new test drives the window's change check and counts tab encodes. With the
  save broken on purpose it fails with 10 and 1,000 encodes.
- Fixed: one amended decision lacked its marker.
- Clean: no write bypasses the record; the payload matches the old one in both directions; the last save at quit
  carries the scrollback IDs.
- ADR check: no conflict. The proposal's ADR-08 deviation, one pass over the tabs per save, still reads true.

### Unowned failure, fixed

`ClosePreparationTests.testAnInsertThatFailsAfterTheFitCheckKeepsTheEntryAndItsPreparation` failed once in the full
package run and passed alone. Cause: the test reopened a pane before the worker had claimed the close step, so the
step ran on the calling thread, as designed. The test now waits for the claim. The order could not be forced, so
the fix is pinned and the failure is not reproduced. `spec/flaky-tests.md` has the entry. It is its own commit.

## Row review

Commit: "Mark the terminal change check work implemented".

One finding, fixed by the coordinator: the amended cost check and its Decision Log line still named the old unit of
counted work. Both now say tab encodes. A blank line was added before the tab entry's coding keys.

Clean: the hand-written tab encoding writes what the synthesized one did, and decoding is unchanged. The cost test
fails if a save encodes every tab, and it fails if the window stops reading the revision first. The flaky test's
cause checks out against `ClosePreparation.wait()`. The added wait is a completion signal. If the worker has not
claimed the step, the wait's own off-main thread claims it, so the step runs off the main thread either way.

The reviewer weighed the encode counter in product code and would keep it. Package tests run one at a time in a
process, so another test cannot disturb the count. It costs one lock per tab encode in release builds. This stays
on the list for the user's review.

`LayoutUITests` and `TabsUITests` passed on the final tree, 25 tests. `make lint` and the terminal's package tests
ran after the blank-line edit.

The row is finished. The proposal is `implemented`, and the row moved to the end of `history.md`. A snip commit
follows.
