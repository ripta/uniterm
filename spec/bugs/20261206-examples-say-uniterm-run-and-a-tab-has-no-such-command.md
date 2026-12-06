# The examples say to run `uniterm run` from a tab, and a tab's `PATH` does not hold the command

**Status:** open
**Estimate:** small once decided; one decision, whether a tab should find `uniterm` by itself.
**Observed:** 2026-12-06, traced in code while writing hand checks for the menu bar example
**Validation:** not confirmed; traced in code only. It may be intended, with an install step this trace did not find.

## Observed

`examples/menu-bar/menu-bar-icon.janet` and `examples/presenter/presenter.janet` say to run
`uniterm run examples/...` from a uniterm tab. `docs/scripting.md` shows the same command.

`GhosttyTerminalEngine.launchEnvironment` gives a pane the `PATH` uniterm inherited, "without uniterm's own executable
directory". The command lives in the app at `Contents/Helpers/uniterm`. No doc found in this trace tells the user to
put it on `PATH`. So the line as written should answer "command not found" in a fresh tab, unless the user linked the
command somewhere themselves.

A second point follows. A bare `uniterm run` reaches the well-known socket, which belongs to the first uniterm
running. With two copies open, that may not be the one whose tab ran the command.

## Options

This needs a design call.

- Put the helper's folder on a pane's `PATH`, so the examples work as written.
- Keep `PATH` as it is, and have the examples and the docs give the full path or an install step.

## Repro

Not run. Open a tab in a fresh uniterm and run `command -v uniterm`.
