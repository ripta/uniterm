# An open message history keeps a closed pane marked open

**Status:** fixed 2026-11-28
**Estimate:** small; no open design decisions. The cause is confirmed.
**Fixed:** 2026-11-28

## Observed

`MessageHistoryUITests/testTheFilterMenuAndFocusPaneWorkOnRealRows` opens the history, focuses pane 2 from a row,
and closes pane 2 with Cmd-W while the history stays open. The pane goes away. The filter menu still lists
`... (pane 2)` with no `, closed`, in two runs on 2026-11-28. UTERM-017's "History filtering" decision says closed
panes stay distinguishable while their rows remain. The test holds the check in `XCTExpectFailure`.

## What is known

- The filter's items are rebuilt only in `HistoryPanelView.show(...)` and `select(_:)`, in
  `Packages/UnitermKit/Sources/WindowKit/HistoryPanelView.swift`. `menuTitle` adds `, closed` from `isPaneOpen` at
  that moment.
- `MainWindowController.showHistory()` calls `show` when the history opens and on a status change.
  `statusCenter.paneClosed` reports a change only when the pane had pending messages.
- `HistoryPanelTests.testTheFilterListsPanesByIDAndKeepsClosedPanes` passes even when it checks the filter right after
  the close, before any new message. In that fixture something else, likely the refocus after the close, refreshes
  the history. In the app that refresh does not happen. Why the two differ is not settled.
- The rows' Focus Pane buttons probably stay enabled too, since nothing reloads the table on a close.

## Likely fix

Refresh an open history when a pane closes, in both close paths of `MainWindowController` (`closePane` and
`discard`). First find why the package fixture refreshes and the app does not, so a package test can catch it.

## Confirmed cause (triage 2026-11-28)

The refresh in the package fixture comes from `StatusCenter.paneClosed`, not from the refocus. It reports a change
only when `StatusQueue.removePending(fromPane:)` removed something. The fixture's clock never advances, so pane 2's
message is still pending when the pane closes. `removePending` returns true, `didChange` runs, and
`MainWindowController.statusDidChange` calls `showHistory()`. In the UI test, pane 2's notes were shown and expired
long before the close. Nothing is pending for it, `paneClosed` reports no change, and the open history is never
rebuilt.

A throwaway package probe showed it. With pane 2's message still pending, the filter read `same (pane 2), closed`
right after the close. With pane 2's message as the shown one and nothing of pane 2 pending, it read `same (pane 2)`.
The probe is removed.

## Fix

In both `closePane`'s `describeAndClose` and `discard` in
`Packages/UnitermKit/Sources/WindowKit/MainWindowController.swift`, rebuild an open history after the pane leaves.
Call `showHistory()` when `historyVisible`, next to `statusCenter.paneClosed`. Doing it in the controller, and not by
making `paneClosed` always report a change, keeps the status bar from refreshing for a close that changed nothing
there.

Regression test: a package test in `HistoryPanelTests` at the window-controller layer. Post pane 2's message first,
so it is the shown message and nothing of pane 2 is pending. Open the history, close pane 2, and assert the filter
reads `, closed` and the pane's rows have a disabled Focus Pane control, with no later post. It fails on unfixed code
as the probe did. The existing `testTheFilterListsPanesByIDAndKeepsClosedPanes` passes only because it posts a
pending message first, so it does not catch this. Once the fix lands, remove the `XCTExpectFailure` wrap in
`UITests/MessageHistoryUITests.swift`.

## Fix note

The pane area's tree-change hook in `MainWindowController` now rebuilds an open history. It covers every removal path, since the hook fires after the tree closes the pane. An open history marks a closed pane `, closed` and disables its Focus Pane control with no later post.

Files: `Packages/UnitermKit/Sources/WindowKit/MainWindowController.swift`, `Packages/UnitermKit/Tests/WindowKitTests/HistoryPanelTests.swift` (`testAnOpenHistoryMarksAPaneClosedWhenNothingOfItIsPending`), `UITests/MessageHistoryUITests.swift` (the expected-failure wrap is gone).
