# The terminal's close-tabs and clipboard questions stay up after the tabs they ask about are gone

**Status:** fixed 2026-12-05
**Fixed:** 2026-12-05
**Estimate:** medium; one non-trivial decision, whether the controlled-session permission question joins the fix. The lifetime on `confirm` now exists, so the plain close-tab and clipboard questions take it directly.
**Observed:** 2026-12-05, traced in code during a bug sweep, then reproduced on screen for the close-tab question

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

## Repro

Confirmed for the close-tab question, on 2026-12-05 at "Settle the superseded discard question's design and file the
terminal's stale questions", with a temporary UI test in `TabsUITests`:

1. Open a second tab, and run `echo "PX:$((6*7)):"; sleep 8; exit` in it.
2. Press Cmd-W while `sleep` runs. "Close this tab?" appears.
3. Leave the question up. The shell exits after 8 seconds, and the tab ends with it. The tab bar goes, since one tab
   is left.

Expected: the question goes with the tab. Actual: "Close this tab?" stays up, still naming the tab that is gone. The
test's screenshot after the tab ended showed the sheet over the remaining tab.

The clipboard question is traced only. A repro would make the real clipboard answer an OSC 52 request, so none was run.
It takes the same `confirm` path with no lifetime, and the tab's `.exited` event removes the tab without touching the
question.

A shell exit is a real path while a sheet is up. `.exited` calls `end(tab)` in `TerminalApplet.swift` near line 1015.
That path needs no input from the user, so the sheet does not block it. When the tab is the pane's last, `end` closes
the whole pane instead. That case was not tried.

## Fix

Each terminal tab now owns a lifetime that ends when the tab is removed or the pane closes. The clipboard question and the controlled-session permission question carry it, so they end with their tab. The close-tabs question carries its own lifetime, which ends when none of the tabs it names is left. It then answers nothing to close. `askPermission` takes an optional lifetime, as `confirm` does, and the window withdraws the waiting row with no denial recorded.
