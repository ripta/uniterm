# `make ui-test-setup UI_TEST_RUNNER=vm` stops when Homebrew does not trust Tart's dependency

**Status:** open
**Observed:** 2026-12-23, once, on a Mac with no Tart and a Homebrew that requires tap trust

## Observed

`make ui-test-setup UI_TEST_RUNNER=vm` printed "Installing Tart with Homebrew." and stopped with exit 2. Homebrew
tapped `openai/tools` and trusted the `tart` formula, then refused its dependency:

```
Error: Refusing to load formula openai/tools/softnet from untrusted tap openai/tools.
Run `brew trust --formula openai/tools/softnet` or `brew trust openai/tools` to trust it.
```

No choice was saved, so the next UI run on the machine asks again and stops the same way. Setup's own message never
says what to do. The line that does is Homebrew's, 30 lines up in a list of unrelated taps.

## Cause

`install_tart` in `scripts/ui-test-setup.sh` runs `brew install openai/tools/tart` and nothing else. A Homebrew with
tap trust trusts the one formula a command names. `tart` depends on `softnet` from the same tap, which the command
does not name, so Homebrew refuses it.

## Repro

1. On a Mac with no `tart` on `PATH`, and a Homebrew that requires tap trust, run
   `make ui-test-setup UI_TEST_RUNNER=vm`.

Expected: Tart installs, or setup stops with its own message that names the step to take. Actual: Homebrew's refusal
above, and `make: *** [ui-test-setup] Error 1`.

## Fix

One design call: who trusts `softnet`.

- Setup stops before the install with its own message. It names `brew trust --formula openai/tools/softnet` as the
  step for the user to take, then to run setup again. Trust stays the user's decision.
- Setup runs `brew trust --formula openai/tools/softnet` itself before the install. The user asked for the VM, and
  Tart cannot install without it. It trusts a formula the user never saw named.
- Setup names both formulae in the install command, if Homebrew then trusts both. That is not checked.

`README.md` "Where UI tests run" says setup "installs Tart with Homebrew when it is missing". It should say what a
Homebrew with tap trust needs, whichever option is chosen.

## Workarounds

Run `brew trust --formula openai/tools/softnet`, then run setup again.
