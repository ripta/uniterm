# `make ui-test-setup UI_TEST_RUNNER=vm` stops when Homebrew does not trust Tart's dependency

**Status:** fixed 2026-12-29
**Fixed:** 2026-12-29
**Observed:** 2026-12-23, once, on a Mac with no Tart and a Homebrew that requires tap trust
**Estimate:** small; no open design decisions. Setup trusts `softnet` itself.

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

## Is it a bug?

Yes. Checked on 2026-12-28 with Homebrew 7.0.22.

- `README.md` "Where UI tests run" and the header of `scripts/ui-test-setup.sh` say setup installs Tart when it is
  missing. It does not on a Mac with no `tart` whose Homebrew trusts neither `softnet` nor the `openai/tools` tap.
- Tap trust is Homebrew's default, not an opt-in. Only `HOMEBREW_NO_REQUIRE_TAP_TRUST` turns it off.
- The harm is a failed setup with no saved choice. Nothing is lost. The fix on the user's side is one command, which
  Homebrew's error names.
- The case for intended behavior is that trust is the user's decision, so setup should not get around it. That supports
  asking the user. It does not support stopping with no message from setup, or the README's promise.

Run: `brew info openai/tools/tart`, with `XDG_CONFIG_HOME` naming a scratch trust store. With only `tart` trusted it
printed the refusal quoted above and exited 1. With both formulae trusted it succeeded. The user's trust store was not
changed. No install was run.

Traced in Homebrew's source, not run:

- `cmd/install.rb` trusts every fully qualified name on the command line before it loads dependencies, through
  `trust_fully_qualified_items!` in `trust/taps.rb`. So `brew install openai/tools/tart openai/tools/softnet` trusts
  both.
- In a terminal, Homebrew first asks y or n for each named formula that is not trusted, and shows its name. Without a
  terminal it trusts them without asking.
- `install_tart` has no handling of a failed `brew install`, so `set -e` ends setup before `save`.

Not checked: the output of the run on 2026-12-23, including how far up the refusal was.

Naming both formulae in the install command also has two costs. Homebrew records `softnet` as installed on request,
so removing Tart leaves it behind. A new dependency in Tart's formula would bring the failure back.

## Fix, 2026-12-29

`install_tart` in `scripts/ui-test-setup.sh` now runs `brew trust --formula openai/tools/softnet` before the install,
when Homebrew has a `trust` command. A failed install ends with setup's own message, and saves no choice.
`README.md` "Where UI tests run" says setup trusts `softnet`. `scripts/test-ci.sh` holds the regression fixture, with
a fake `brew` that refuses the install until `softnet` is trusted. It failed with that refusal before the fix.

Checked with Homebrew 7.0.22 and a scratch trust store: `brew trust --formula` succeeds for a tap that is not tapped
yet, and again for a formula already trusted. The real install was not run.
