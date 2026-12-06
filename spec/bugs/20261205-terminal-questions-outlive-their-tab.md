# The terminal's close-tabs and clipboard questions stay up after the tabs they ask about are gone

**Status:** open, not confirmed
**Observed:** 2026-12-05, traced in code during a bug sweep, not seen on screen

## Observed

Two terminal questions ask through `host.applet(_:confirm:)` with no way to end them.

- `closeTabs` in `TerminalApplet.swift` near line 738 asks before closing tabs that run something. If those tabs end
  on their own while the sheet is up, the question still shows. After the answer, the code drops tabs that are already
  gone, so nothing wrong is closed. The user still answers a question about tabs that no longer exist.
- The clipboard and unsafe-paste question near line 1261 asks for a program in one tab. If that tab closes while the
  sheet is up, the question still shows. The answer resolves a request whose tab is gone.

No data is at risk, as far as the trace shows. The cost is a stale question the user must answer.

## Cause

`AppletHost.confirm` takes no lifetime, so an applet cannot end a question it asked. The map bug
`20261129-superseded-discard-question-still-shows` has the same cause. Its fix gives `confirm` an optional
`LinkLifetime` and lets such questions join the window's one-question queue. These two sites were left out of that fix
on 2026-12-05, since they are a different case: the origin ends, rather than a later choice superseding it.

## Fix

Once `confirm` takes a lifetime, give each of these questions one that ends when its tabs or its tab close.

## Next step

Confirm it on screen. Start a command that exits after a few seconds in a background tab, then choose Close Other Tabs
and leave the question up until the command exits. For the clipboard case, have a program request a clipboard read
with OSC 52, then close its tab from the tab bar while the question is up, if the tab bar takes the click.
