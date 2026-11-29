# Focus may leave a new browser pane after its first address loads

**Status:** open, not confirmed
**Estimate:** unknown until reproduced.

## Observed

In a hand check on 2026-11-28, a tester split a terminal pane, opened a browser pane on the right, pressed Cmd-L, typed
`https://very.badssl.com/`, and pressed Return. The page loaded. The next Cmd-L did nothing, and a second Cmd-L
reached the address bar. The tester could not make it happen again later in the same session.

The tester's screenshot, taken after the page loaded, shows the blue focus border on the left terminal pane, not on
the browser pane. Open Location is a browser command (`BrowserCommands.swift`), so a Cmd-L with a terminal pane
focused has nothing to act on. That explains the dead key press if focus had moved. It does not explain why focus left
the browser pane.

## Not known

Whether the tester clicked the terminal pane between the load and the screenshot. Whether the first load in a new
browser pane moves focus, or only this site does. A UI test that opens a browser pane beside a terminal, loads an
address, and reads which pane holds focus would settle it.
