# The terminal, the browser, and the Questions pane each declare their own copy of the tab commands

**Status:** fixed 2026-12-29
**Fixed:** 2026-12-29. See "Fix note".
**Estimate:** medium; no open design decisions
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

## Verification, 2026-12-29

Still a bug, as a break of a written rule. No user sees a difference today.

A temporary package test ran in the VM and was then removed. Each copy matched the shared commands in name, title,
key, menu, section, and palette listing. The terminal and the browser held all twelve, and Questions held eleven.
None of the three was `TabSelecting`, and the data viewer was. Availability and run actions were compared by
reading the code, not run. The app itself was not driven.

### Is it a bug?

The contract is `docs/interface-guidelines.md`, lines 71-72: the tab commands "come from the shared tab commands"
and "An applet does not declare its own copies." ADR-17, P2, line 35, says a built-in applet that needs something
the app already has "gets the standard one".

The case for harmless: the copies behave the same today, and `BrowserCommandsTests` holds the browser's titles and
keys to the terminal's. The case fails because the guideline forbids the copy itself, not only a visible
difference. That test also leaves Questions, menu placement, palette listing, and availability unchecked against
the terminal. Nobody using the app is affected. The cost falls on whoever next changes a tab command.

## Estimate

Medium. The fix touches `TerminalCommands.swift`, `BrowserCommands.swift`, `BrowserApplet.swift`,
`QuestionsCommands.swift`, `QuestionsApplet.swift`, and one test file in `AppletCatalogTests`. It changes no key,
title, menu, or script-facing name.

The regression test gives each applet's `next-tab` command a stub `TabSelecting` applet with two tabs. The shared
command is available for it. Each copy is not, since it casts to its own applet type. The test pins the shared
declaration, not a behavior a user can see.

## Fix note

The terminal, the browser, and the Questions pane now use the shared tab commands, and their own copies are gone. All
three are `TabSelecting`. The terminal and the browser pass their own New Tab availability and action to
`newTabCommand`. Questions takes `tabSelectionCommands` alone.

No user saw a difference, before or after. Every command keeps its order, name, title, key, menu, section, palette
listing, and availability.

The files are `TerminalCommands.swift`, `BrowserCommands.swift`, `BrowserApplet.swift`, `QuestionsCommands.swift`,
and `QuestionsApplet.swift`. The test is `TabCommandsTests` in `AppletCatalogTests`.
`testEveryTabbedAppletUsesTheSharedSelectionCommands` failed for the three copies before the fix, and passes after
it. `testEveryTabbedAppletShowsTheSameTabCommands` passed both before and after.
