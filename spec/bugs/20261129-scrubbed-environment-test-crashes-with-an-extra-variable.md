# The scrubbed-environment terminal test crashes when the run's environment holds a variable it scrubs

**Status:** proposed (see [UTERM-074](../proposals/UTERM-074-the-terminal-engine-leaves-the-apps-environment-alone.md))
**Estimate:** medium; one non-trivial decision, shared with UTERM-074. A test-only fix is small, but it has no single correct form. The engine-level fix belongs to that proposal.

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

## Triage notes

Triaged 2026-12-04.

- Same defect as `20261127-terminal-test-exits-silently-under-make-select`. Both name the same test. Both end the process
  when the environment holds a variable the scrub removes. This file adds the crash address and the cause below.
- The engine-level cause is the bug `20261127-terminal-engine-changes-the-apps-own-environment`. The draft proposal
  UTERM-074 covers all three bugs.
- Reproduced. `make test-package-select` on the test prints "started", then no result, and make reports Error 1. No new
  libghostty crash report was written on this run.
- Cause confirmed by a probe. The test's `setUp` already starts an engine. The test then calls
  `InheritedEnvironment.scrubProcess()`. Its doc comment says to call it before the engine starts.
- The probe moved the `MAKEFLAGS` set and the scrub into `setUp`, ahead of the first engine. The test then passed
  (Executed 1 test, 0 failures). The probe is removed.
- The test breaks the scrub's own contract. The app does not, so the app is not affected.
- A test-only fix has no trivial answer. The scrub must run before the first engine, but `setUp` builds one for every
  test. Options: scrub once per process in class setup, run the shell in a child process with a prepared environment, or
  take UTERM-074's engine-level change. The choice belongs with that proposal.

Re-verified 2026-12-05.

- Still reproduces. `make test-package-select PACKAGE_TESTS=TerminalSessionIntegrationTests/testShellSeesTheScrubbedEnvironmentAndUnitermsIdentity`
  prints the test's "started" line and the empty Testing library summary, then make reports Error 1. The build was
  current. A full `make test-package` passed this test earlier today.
- The test breaks `InheritedEnvironment.scrubProcess()`'s own contract. Its doc comment says to call it before the engine
  starts, and `setUp` has already started one. `App/Main.swift` follows the contract.
- Judgement of the fix. A class-level scrub is correct only when this class is the first in the process to start an
  engine. A full run starts engines in other classes first, so the ordering cannot be guaranteed from inside this class.
  A child-process shell keeps the process environment intact but changes what the test proves. A guard in
  `scrubProcess` that refuses to run after an engine exists changes a public behavior. Several options are equally
  correct, and the choice shapes UTERM-074's milestones. So the decision is non-trivial.
