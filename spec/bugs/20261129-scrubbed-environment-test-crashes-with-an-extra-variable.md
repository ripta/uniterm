# The scrubbed-environment terminal test crashes when the run's environment holds a variable it scrubs

**Status:** open, not confirmed
**Estimate:** small; one design call, below. The cause is traced, not confirmed in libghostty's source.

## Observed

`TerminalSessionIntegrationTests/testShellSeesTheScrubbedEnvironmentAndUnitermsIdentity` passes in the full
`make test-package` run and under a plain `swift test` filter. Run alone through
`make test-package-select PACKAGE_TESTS=TerminalSessionIntegrationTests/testShellSeesTheScrubbedEnvironmentAndUnitermsIdentity`,
the test process exits 1 with no failure line.

Under lldb the process stops on `EXC_BAD_ACCESS` at address 0x0, in an unnamed function in the test bundle. libghostty
writes a crash report to `~/.local/state/ghostty/crash` just before.

## Repro

- `make test-package-select` with that one test, as above. Make puts `MAKE_TERMOUT` in the environment.
- Or a direct `swift test --filter` of the same test with one variable the scrub removes, such as `UNITERM_PROBE=1`,
  set in the environment.

Expected: the test passes. Actual: the process crashes, and make reports exit 1.

## Cause

Likely, not confirmed: the test calls `InheritedEnvironment.scrubProcess()` after libghostty has already captured the
process's environment block. `unsetenv` shifts that block in place, so a later read through libghostty's captured
pointer hits a null entry. The app runs the scrub before libghostty starts, so the app is not affected. With no
scrubbable variable present, the scrub removes nothing and the test passes.

## Fix

Run the scrub in the test before anything starts libghostty, as the app does. One design call: either the test
scrubs in its class setup before the first terminal session, or the test runs its shell in a child process with a
prepared environment so it never mutates the test process's own. The second keeps the test process's environment
intact for later tests.

Found during UTERM-047 M1, which does not touch the environment scrub.
