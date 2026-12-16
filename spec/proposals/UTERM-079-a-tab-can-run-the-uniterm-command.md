# UTERM-079: A Tab Can Run the uniterm Command

**Status:** draft
**Created:** 2026-12-10
**Updated:** 2026-12-15

## Dependencies

- UTERM-003, which makes a symlink to the app's helper the designed route for `uniterm run`

## Impacts

None known.

## ADR Deviations

None.

## Summary

A user who follows the examples can run `uniterm run` from a uniterm tab. The docs name the install step. The default install folder reaches `PATH`. Which uniterm a tab's command talks to is a decision the user made on purpose.

## Motivation

`examples/menu-bar/menu-bar-icon.janet`, `examples/presenter/presenter.janet`, and `docs/scripting.md` say to run `uniterm run` from a tab. A fresh tab answers "command not found".

- The command lives at `Contents/Helpers/uniterm`. A pane's `PATH` is the app's, without uniterm's own folder.
- The app menu has Install Command Line Tool. It writes a symlink into a folder the user picks, `~/.local/bin` by default. No doc names the step. The title lives as two inline literals in `StandardCommands.swift`, "Install Command Line Tool" for the command and the same with an ellipsis for the menu item. It is not a named constant. `AppDelegate.swift` repeats it as its own literal for the panel title, and `ScriptCommandLocation.swift` names it in an error message.
- `ScriptCommandInstaller.swift` lists `~/.local/bin` among the usual `PATH` folders, so the installer's `PATH` note never prints for the default. A stock `PATH` does not hold that folder. A docs-only fix still ends in "command not found". The list is `/usr/local/bin`, `/opt/homebrew/bin`, `/opt/local/bin`, `/usr/bin`, `/bin`, `~/.local/bin`, and `~/bin`. The installer checks the chosen folder against that list and never reads a real `PATH`. The app's own `PATH` is launchd's, not the user's shell's.
- No Swift source in the app sets `UNITERM_SOCKET` for a pane. A pane's base environment drops every `UNITERM_` variable, through `InheritedEnvironment.prefixes`. The only place that sets `UNITERM_SOCKET` is the launch of a native controller's child. The REPL's launch adds `UNITERM_REPL_TOKEN` to its own environment, a precedent for a variable the host adds on purpose.
- Without `--socket` or `UNITERM_SOCKET`, the helper uses one well-known address for each user, `~/Library/Application Support/uniterm/run/uniterm.sock`. It is not per bundle, per build, or per instance. The first instance to start owns it through a lock, and a later instance never claims it. So a tab in a second uniterm reaches the first one.
- UTERM-003 itself says the first instance owns the address. Its after-quit rule and its precedence rule are the entries marked as work-queue best guesses, not decisions the user made. The project rule on applet attributes makes hidden state flow a decision for the user.
- A debug build honors `UNITERM_SCRIPT_DIR`, and UI tests set it, so a test's app listens in its own folder. The helper never reads that folder. A bare `uniterm run` in a UI-test app's tab would reach the user's real app. Every UI test passes `--socket` today, so none does.
- `Contents/Helpers` also holds `ImageDecoder`, `DocumentDecoder`, `ListConverter`, and `ChildGuard`. Putting the folder on every pane's `PATH` shows them to every shell.
- `docs/scripting.md` first names `uniterm run` in prose about packages. Its first `uniterm open` comes in the budget table. Its first runnable `uniterm run` example comes after both. The install step must come before the first command a reader can run.

The bug is filed as `spec/bugs/20261206-examples-say-uniterm-run-and-a-tab-has-no-such-command.md`.

## Design Decisions (Settled)

None yet.

## Design Decisions (Open)

### How does a default-folder install reach `PATH`?

- Docs tell the user to add `~/.local/bin` to `PATH`, beside the install step. The installer is unchanged.
- The installer prints its `PATH` note whenever the folder is not on a stock `PATH`, including when it made the folder. This amends the "usual folders" list in UTERM-003. The app cannot read the user's shell `PATH`, since its own is launchd's, so this option cannot check the real one.
- The default folder moves to one on a stock `PATH`. `/usr/local/bin` needs admin rights.
- A pane's `PATH` gains a folder that holds only the command. Every shell's environment changes.

### Does a pane get `UNITERM_SOCKET`?

Candidates, with "no change" first:

- No. A tab in a second uniterm reaches the first one unless the user passes `--socket`. Plain behavior, and the docs say so.
- Yes. Each pane names its own app's socket, so a tab talks to the app it runs in. This is an attribute that flows to the pane's programs from the host, so it is the user's call.

### Where do the docs put the install step?

- Before the first use of `uniterm open` or `uniterm ask` in `docs/scripting.md`, and in both example headers.
- At the first `uniterm run` only. The earlier uses stay unexplained.

## Risks

- **A docs test tied to a literal string checks nothing** — likelihood: high, impact: medium. Mitigation: the test reads the menu title from `StandardCommands.swift`, as `ProgramBudgetDocsTests` ties its docs to code constants. The title is an inline literal today, so the test reads it from `StandardCommands.make(app:)` through `@testable import WindowKit`, or the title becomes a named constant.

## Milestones

### M1: Name the install step and settle `PATH`

**Status:** NOT STARTED

Milestones wait for the open questions above.

- The docs and both example headers name the install step in the order the last question settles.
- A fresh tab on a stock `PATH` that followed the docs runs `uniterm run`.
- A package test ties the docs to the menu title.

## Decision Log

- 2026-12-10: Drafted from the bug file after a triage run. The user chose to open a proposal over fixing it now.
- 2026-12-15 (discovery run): Facts checked against the code before design review. Corrections of fact: Motivation said
  the title appears "only at `App/AppDelegate.swift:1096`", that `Contents/Helpers` "also holds `ImageDecoder` and
  `DocumentDecoder`", that "UTERM-003's entries on this are work-queue best guesses", and that the docs use "`uniterm
  open` and `uniterm ask` from a terminal before its first `uniterm run`". The installer option said "not on the app's
  `PATH`", which the app cannot see as the user's. Added: how the well-known address is chosen and owned, the pane
  environment's `UNITERM_` scrub, and the UI-test case. No decision was made.

## References

- `spec/bugs/20261206-examples-say-uniterm-run-and-a-tab-has-no-such-command.md`
- UTERM-003: how `uniterm run` reaches the app
