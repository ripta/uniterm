# The examples say to run `uniterm run` from a tab, and a tab's `PATH` does not hold the command

**Status:** open
**Estimate:** small to medium; one non-trivial decision: how a user who installs the command into the default
`~/.local/bin` learns it is not on `PATH` (see "Sweep critique"). Triage judged it a docs gap with no decision, and the
2026-12-07 sweep's critic disputed it.
**Observed:** 2026-12-06, traced in code while writing hand checks for the menu bar example

## Observed

`examples/menu-bar/menu-bar-icon.janet` and `examples/presenter/presenter.janet` say to run
`uniterm run examples/...` from a uniterm tab. `docs/scripting.md` shows the same command.

`GhosttyTerminalEngine.launchEnvironment` gives a pane the `PATH` uniterm inherited, "without uniterm's own executable
directory". The command lives in the app at `Contents/Helpers/uniterm`. No doc found in this trace tells the user to
put it on `PATH`. So the line as written should answer "command not found" in a fresh tab, unless the user linked the
command somewhere themselves.

A second point follows. A bare `uniterm run` reaches the well-known socket, which belongs to the first uniterm
running. With two copies open, that may not be the one whose tab ran the command.

## Triage notes (2026-12-07)

The earlier trace missed the install step. It exists. The app menu has Install Command Line Tool
(`App/AppDelegate.swift:966`, `ScriptCommandInstaller`). It writes a symlink to `Contents/Helpers/uniterm` into a
folder the user picks, `~/.local/bin` by default.

UTERM-003 makes this the designed route. "How `uniterm run` reaches the app" says the command on `PATH` is a symlink
into the bundle, never a copy, so the version handshake covers it. The helper's own folder is kept off a pane's `PATH` on
purpose. See the doc comment on `GhosttyTerminalEngine.launchEnvironment`.

The bug is therefore a docs gap. `docs/scripting.md`, `README.md`, and both example headers never name the install step.
A search of `docs/`, `README.md`, and `examples/` for "Install Command Line" finds nothing.

The two-copies point is the documented contract. UTERM-003 says `uniterm run` connects to the first instance's
well-known address, unless `--socket` or `UNITERM_SOCKET` names another. It is not a defect.

## Options

Resolved as trivial. Put the install step in the docs and the example headers. The alternative, adding the helper folder
to every pane's `PATH`, reverses a deliberate choice, changes every shell's environment, and bypasses the symlink that
the skew check relies on. It is not needed to fix the bug.

Planned fix, files:

- `docs/scripting.md`: a short paragraph near the first use of `uniterm run`, naming Install Command Line Tool and the
  `PATH` folder note the installer already prints.
- `examples/menu-bar/menu-bar-icon.janet` and `examples/presenter/presenter.janet`: one header line each.

Regression test: a package test beside `ProgramBudgetDocsTests` that reads the three files and asserts each names
"Install Command Line Tool". It fails today because none does. It pins the fix, not a runtime behavior.

## Repro

Not run. Open a tab in a fresh uniterm and run `command -v uniterm`.

## Sweep critique

A design critic checked the triage estimate on 2026-12-07 and disputed it.

- The planned docs still end in "command not found" on a stock macOS `PATH`. The installer's save panel opens in
  `~/.local/bin`, which the app creates (`ScriptCommandInstaller.swift` near lines 106 and 122). That folder is on the
  installer's "usual PATH folders" list, so the `PATH` note never prints (`ScriptCommandInstaller.swift` near 111 and
  60). `ScriptCommandInstallerTests` pins the silence. `/etc/paths` does not hold `~/.local/bin`, and a pane inherits
  the app's `PATH`.
- The options: the docs tell the user to add `~/.local/bin` to `PATH`. Or the note prints when the app made the
  folder, or `~/.local/bin` leaves the list, which amends UTERM-003's list near line 523. Or the default folder moves
  to one on a stock `PATH`, though `/usr/local/bin` needs admin rights. Or the filer's first option: put a folder that
  holds the command on a pane's `PATH`.
- The filer's original options were "put the helper's folder on a pane's `PATH`" and "keep `PATH`, and have the docs
  give the full path or an install step". Triage replaced them above.
- One of triage's reasons against the `PATH` option is wrong. `ScriptCommandLocation.refusal` judges the realpath, so
  `Contents/Helpers/uniterm` run directly passes the skew check. The `launchEnvironment` comment is about libghostty
  adding `Contents/MacOS`, not a decision about `Contents/Helpers`. A reason that holds: `Contents/Helpers` also holds
  `ImageDecoder` and `DocumentDecoder`, which every shell would then see.
- Not traced to the end: no source sets `UNITERM_SOCKET` for a pane. A tab in a second uniterm reaches the first one
  through the well-known address. UTERM-003's entries on this near line 815 are work-queue best guesses, not user
  decisions. The REPL avoids the environment for the same reason (near line 888). Under CLAUDE.md "Applet
  Attributes", this hidden flow is a decision for the user.
- The docs placement should cover `uniterm open` and `uniterm ask` too. They are used from a terminal at
  `docs/scripting.md` near lines 563-618, before the first runnable `uniterm run`.
- A literal string test ties to nothing. Read the menu title from `StandardCommands.swift`, as `ProgramBudgetDocsTests`
  ties its docs to code constants.
