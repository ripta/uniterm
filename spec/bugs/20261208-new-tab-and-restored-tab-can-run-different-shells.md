# A new tab and a restored tab can run different shells

**Status:** open
**Validation:** confirmed by reading the code; not reproduced in the running app

## Observed

A uniterm started from a terminal, with `SHELL` set to something other than the user's login shell, runs `SHELL` in a
new tab. A tab restored with its saved output runs the login shell.

Found on 2026-12-08, during the review of UTERM-074.

## Cause

Two places pick the shell, by different rules.

- A new shell passes no command, so libghostty picks. It takes the process's `SHELL` when uniterm was not started from
  the desktop and `TERM_PROGRAM` is set. Otherwise it takes the passwd entry's shell.
- Replay picks in `ScrollbackReplay.loginShellPath()`. It takes the passwd entry's shell first, then `SHELL`.

A uniterm started from Finder gets the passwd shell both ways, so the two agree there.

## Repro

Not run. Start uniterm from a terminal with `SHELL=/bin/bash` and a zsh login shell. Open a tab, run something, quit,
and start uniterm the same way again. Expected: the restored tab runs the shell a new tab runs. Predicted from the code:
the new tab runs bash and the restored tab runs zsh.

## Fix

One design call: who picks the shell in the app.

- uniterm always picks by one rule, the login shell first, for new tabs and replay alike. A uniterm started from a
  terminal then changes from `SHELL` to the login shell.
- uniterm always picks by a copy of libghostty's rule, and replay follows it. Shells do not change. The copy can drift
  when the libghostty pin moves.
- Replay alone switches to libghostty's rule.

On 2026-12-08 the user kept libghostty's pick for the app in UTERM-074, with this difference named. That decision was
about the engine's environment, and it left this bug open.
