# ADR-03: Restored State

**Status:** accepted
**Date:** 2026-10-31

## Context

Every applet returns a restorable description of itself. Undo close uses it, and so does restoring the layout at
launch.

Some applets run a program the user gave them. If such an applet's description were a recipe for starting it, undo or
relaunch would run that program again. It could be a deploy script or a database migration.

## Principles

- **P1**: A restorable description is inert state, never a recipe for starting something. Restoring an applet never
  runs a program the user did not ask to run at that moment. This holds for every applet. Running twice can deploy
  twice or send twice, and undo and relaunch are meant to be safe.

## Carve-outs

- **C1** (relaxes P1): restoring may start a fresh interactive shell. A shell waiting for input repeats no side effect.

## Consequences

- A restored pane that would run a program shows what it would run and waits for the user. That costs one extra
  action.
- The same description serves undo and relaunch, so neither path can run a program again by itself.

## Alternatives Considered

- **A description that is a launch recipe.** That is the simplest restore. Relaunching a pane as it was runs its
  side effects again.

## Amendments

- 2026-12-24: Rewritten as principles with handles, and retitled from "Restored State Never Runs a Program Unasked". The
  decision is unchanged: restored state is inert. How one kind of pane reopens is now a general consequence, and
  starting a fresh shell is carve-out C1. Removed the Decision and Rationale sections: "A restorable description is
  inert state, never a launch recipe. Restoring an applet from its description never runs a program the user did not ask
  to run at that moment. - The rule belongs to the applet contract, so it holds for every applet's description. - A
  terminal in program mode reopens showing its command and a Run action. It runs nothing until the user asks. - A
  terminal in shell mode starts a fresh interactive shell. Starting a shell is not running the user's program." and
  "Repeated execution is a correctness failure. It can deploy twice, migrate twice, or send twice. Undo and relaunch are
  meant to be safe. A user presses Cmd-Z to get a layout back, not to repeat a side effect. Making the description inert
  closes this hole for every applet at once. Guarding each restore path one by one would leave holes."
- 2026-12-24: Context, Consequences, and Alternatives reworded to match. They read: "Every applet returns a restorable
  description of itself. Undo close uses it. Layout persistence uses it at every launch. A terminal in program mode runs
  one given command. If its description were a launch recipe, then undo or relaunch would run that command again. That
  command could be `./deploy.sh` or a database migration." and "- A restored program-mode pane needs one extra action to
  run its command. - The same description serves undo and relaunch, so neither path can re-run a program on its own."
  and "- **A description that is a launch recipe.** That is the simplest restore. Relaunching program mode as it was
  re-runs its side effects."

## References

- UTERM-001: "What undo close restores" and "What layout persistence restores, and in what format"
