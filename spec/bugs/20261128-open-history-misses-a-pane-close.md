# An open message history keeps a closed pane marked open

**Status:** open
**Estimate:** small once the cause is confirmed.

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
