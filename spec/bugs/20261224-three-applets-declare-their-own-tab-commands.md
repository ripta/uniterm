# The terminal, the browser, and the Questions pane each declare their own copy of the tab commands

**Status:** open
**Validation:** traced in the code, not run in the app
**Observed:** 2026-12-24

## Observed

Found by a survey of the built-in applets against ADR-17, principle P2. The ADR is
`spec/adr/ADR-17-interface-consistency.md`, and its status is accepted.

The tab commands are New Tab, Select Next Tab, Select Previous Tab, Select Tab 1 to 8, and Select Last Tab. The app
has one shared set. The data, text, image, and map viewers use it, and so does the file explorer. The terminal, the
browser, and the Questions pane each declare their own copy.

The copies carry the same titles and keys as the shared set today, so nothing the user sees differs. The risk is
that a change to one copy does not reach the others. The tabs would then read or behave one way in one applet and
another way in the next.

## Cause

Paths are under `Packages/UnitermKit/Sources/`.

- The shared commands are in `AppletKit/ViewerTabCommands.swift`: `viewerTabCommands` (line 26),
  `newTabCommand` (line 35), and `tabSelectionCommands` (line 46).
- `TerminalApplet/TerminalCommands.swift`, lines 15-44: `tabCommands()` declares all twelve commands.
- `BrowserApplet/BrowserCommands.swift`, lines 70-99: `tabCommands()` declares all twelve commands.
- `QuestionsApplet/QuestionsCommands.swift`, lines 18-43: `tabCommands()` declares eleven. It has no New Tab,
  and its doc comment says why: only a program's form opens a tab.

Each copy also has its own `hasSeveralTabs`.

The shared selection commands act on an applet that is `TabSelecting` (`ViewerTabCommands.swift`, lines 5-13).
None of the three applets states that conformance, though each has `tabCount`, `step(by:)`, and
`selectTab(number:)`.

## Repro

Read the three `tabCommands()` functions beside `tabSelectionCommands`.

Expected: one declaration of each tab command, used by every applet with tabs.

Actual: four declarations of each selection command, and three of New Tab.

## Fix

Chosen fix, 2026-12-24: all three applets use the shared commands. The terminal and the browser pass their own New
Tab action to `newTabCommand`, as the file explorer does. The Questions pane takes `tabSelectionCommands` alone,
so it still has no New Tab. Each of the three becomes `TabSelecting`.

It needs no design call. The copies keep Select Tab 1 to 8 and Select Last Tab out of the palette with
`listedInPalette: false`. The shared set does the same for every number whose key is on, and lists a number only
when its key is off (`ViewerTabCommands.swift`, lines 65-66). None of the three turns a key off, so the palette
stays as it is.

## Chosen fix

Chosen 2026-12-24: the terminal, the browser, and the Questions pane use the shared tab commands, as the Fix section
describes. Their own copies go.
