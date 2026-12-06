# The terminal's close-tab question names the selected tab twice

**Status:** fixed 2026-12-05
**Fixed:** 2026-12-05
**Estimate:** small; one non-trivial decision, which name the line keeps (see "Fix")
**Resolution:** The user chose the third option. A tab-close question sets `namesItsAsker`, so the host adds no `Pane “…”.` prefix. Each reason sentence names its own tab. The browser's tab-close question gets the same change. `LifetimeQuestionTests` holds the regression test.
**Observed:** 2026-12-05, in a UI test screenshot taken while confirming `20261205-terminal-questions-outlive-their-tab`

## Observed

Press Cmd-W on a terminal tab that runs something. The question reads:

> Pane “echo "PX:$((6*7)):"; sleep 8; exit”. “echo "PX:$((6*7)):"; sleep 8; exit” is running something. Closing the tab
> ends it.

The same name shows twice in one line.

## Cause

`MainWindowController.applet(_:confirm:)` prefixes every confirm's detail with `Pane “<name>”.`. The name is the
request's `subject`, or else the applet's title. The terminal's close question sets no subject, so the name is the
applet's title, which is the selected tab's title. The reason sentence in `TerminalApplet.swift` near line 762 then
names the tab again, by `label(of:)`.

When the tab being closed is the selected one, the two names match. When it is a background tab, they differ, and the
line reads correctly.

## Fix

One design call: which name the line keeps. Options:

- Set the confirmation's `subject` to the pane's own name, so the prefix names the pane and the sentence names the tab.
  This needs a pane name that is not the selected tab's title.
- Drop the tab's name from the reason sentence when it matches the prefix.
- Have the host skip its prefix for tab close questions, since each reason already names its tab.
