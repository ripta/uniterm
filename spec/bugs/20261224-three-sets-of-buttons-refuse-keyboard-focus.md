# Three sets of buttons refuse keyboard focus, so Tab cannot reach them

**Status:** open
**Validation:** traced in the code, not run in the app
**Observed:** 2026-12-24

## Observed

Found by a survey of the built-in applets against ADR-17, principle P1. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted.

With keyboard navigation turned on in macOS, Tab moves to each control in turn. Three sets of buttons are skipped:

1. The browser's toolbar buttons: back, forward, reload, profile, and content blocking.
2. The file explorer's buttons under a folder it cannot open: "Back", "Enclosing Folder", and "Go to Home Folder".
3. The "Cancel" button on a pane while a screenshot of it is being taken.

Apple's Human Interface Guidelines ask that every control be reachable by keyboard. An ordinary button takes
keyboard focus, and these do not.

The third set matters most. No menu command and no key cancels a screenshot, so a keyboard-only user appears to have
no way to cancel one. The browser's profile button has no command either.

## Cause

Paths are under `Packages/UnitermKit/Sources/`.

- `BrowserApplet/BrowserView.swift`, `makeButton`, lines 689-702: line 699 sets `refusesFirstResponder = true`.
  All five toolbar buttons are made by it (lines 13-36). No comment gives a reason.
- `FileExplorerApplet/FileExplorerView.swift`, lines 149-157: the three buttons are `PaneActionButton`.
  `AppletKit/PaneActionButton.swift`, line 13, sets `refusesFirstResponder = true`. Its doc comment says a key typed
  at the pane must never press the button. That rule comes from the waiting view. The three buttons show with the
  failure message, while the listing is hidden (lines 248 and 270-274). The pane's own view then holds the keyboard
  (lines 48 and 332-336), and it handles no key. No content is there whose keys the buttons would take.
  `FileExplorerApplet/FileExplorerCommands.swift`, lines 19-31, has a command for each of the three.
- `WindowKit/PaneFrameView.swift`, line 650: `captureCancelButton.refusesFirstResponder = true`. The doc comment on
  lines 487-488 says the button never takes the keyboard focus, and gives no reason. Only this button runs
  `onCancelCapture` (lines 994-996). `cancelScreenshot` in `WindowKit/MainWindowController+Screenshots.swift`, line
  54, is reached only through that callback. `WindowKit/Commands/StandardCommands.swift`, lines 133-138, lists six
  commands that take a screenshot and none that cancels one.

Other buttons refuse keyboard focus and say why. They are not part of this bug:

- `AppletKit/DirectoryWaitingView.swift`: keys typed for a share must never run in the home folder.
- `FileExplorerApplet/PathBarView.swift`: its doc comment says no button takes the keyboard, and that Back and
  Enclosing Folder are in the File Explorer menu.
- `FileExplorerApplet/DragRefusalPopover.swift`: the popover would take the pane's keyboard, and Escape and Return
  with it.
- The palette's remove-filter button in `WindowKit/CommandPaletteView.swift`: the field keeps the keyboard while the
  user clicks the button.
- The history panel's filter and loss buttons in `WindowKit/HistoryPanelView.swift`: they take focus once the panel
  takes the keyboard.

## Repro

Turn on keyboard navigation in System Settings, under Keyboard. Open a browser pane and press Tab from the address
bar.

Expected: focus moves to a toolbar button, and Space presses it.

Actual: focus skips every toolbar button.

For the third set, start "Save Full Page Screenshot As…" on a long page, then try to cancel it without the pointer.

Expected: Tab reaches "Cancel", or a command cancels the screenshot.

Actual: neither does.

## Fix

Chosen fix, 2026-12-24: the three sets take keyboard focus, as ordinary buttons do.

It needs two design calls:

- What becomes of `PaneActionButton` once the file explorer's three buttons stop using it. The waiting view still
  makes its added buttons with it (`AppletKit/DirectoryWaitingView.swift`, `addAction`, line 51), so it keeps one
  user. The options are to make the three buttons plain buttons and leave the class to the waiting view, or to give
  the class a way to take focus.
- Whether cancelling a screenshot also gets a command. The options are a command, which the menu and the palette
  then show, or the button alone.

## Chosen fix

Chosen 2026-12-24: the browser's toolbar buttons, the file explorer's three buttons, and the screenshot's "Cancel"
button take keyboard focus like ordinary buttons.

- The second design call is settled: cancelling a screenshot also gets a command, Cancel Screenshot. The menu and the
  palette show it while a capture is running.
- The browser's profile action also gets a menu command.
- The first design call, what becomes of `PaneActionButton`, is not settled here.

A capture is not modal. It runs in the background with a time limit. A second capture of the same pane is refused until
the first ends or is cancelled.
