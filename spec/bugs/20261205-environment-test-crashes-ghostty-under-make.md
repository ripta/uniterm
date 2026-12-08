# The scrubbed environment test crashes the test process when a scrubbed variable was set at launch

**Status:** proposed (see [UTERM-074](../proposals/UTERM-074-the-terminal-engine-leaves-the-apps-environment-alone.md)); cause traced to libghostty's source, not yet run as a probe
**Estimate:** medium; one non-trivial decision, shared with UTERM-074. Test-only fixes have no single correct form, and the engine-level fix belongs to that proposal.
**Observed:** 2026-12-05, locally on macOS 26.7.3 (25G342), on `upstream/main` at "Merge pull request #174"

## Observed

`TerminalSessionIntegrationTests.testShellSeesTheScrubbedEnvironmentAndUnitermsIdentity` ends the whole test process
when the process starts with any scrubbed variable set. `MAKEFLAGS` alone does it, and so does `MAKELEVEL` alone.
`make` sets `MAKELEVEL` for every child. So `make test-package-select PACKAGE_TESTS='TerminalSessionIntegrationTests'`
dies at that test every time, and every test after it in the run never runs.

The output stops after the test's "started" line. No assertion and no summary follow. `swift test` exits 1, and macOS
writes no crash report. Ghostty's own crash handler writes one under `~/.local/state/ghostty/crash/` instead. That
folder held 60 reports on this machine. Only the newest was matched to this test.

Under `lldb`, the test stops with `EXC_BAD_ACCESS` at address 0, inside the Ghostty code linked into the test binary.
It stops while the test's second engine reads its config, right after `InheritedEnvironment.scrubProcess()` runs.

Run with `swift test` directly and no scrubbed variable in the environment, the test passes.

A second filing from the same day adds three facts. `MFLAGS` triggers it as well. An unrelated variable such as
`FOO=bar` does not. The serial and `--parallel` package paths fail the same way.

CI's package job passes this test, though it runs under `make`. Why CI escapes is not explained.

## Suspected cause

The test scrubs after `setUp` has started an engine, and so after `ghostty_init`. The app does the reverse: `App/Main.swift`
scrubs before any engine exists, as `scrubProcess`'s doc comment asks.

Zig code commonly keeps a slice of the process's `environ` array of a fixed length. `unsetenv` removes an entry by
shifting the array's later entries down in place. A slice taken before the shift would then end in a NULL entry, and a
read of it would fault at address 0. A variable the test itself adds with `setenv` would not trigger this, since
adding one moves the array. Only a variable present at launch would. That matches what was seen. Ghostty's source is
not vendored, so this is not confirmed.

## Options

- Scrub in the test process before any engine starts, such as in a class-level setup that runs first. Any other test
  class that starts an engine earlier in the same process would still break it, so the order would need a guard.
- Make the guard real: have `scrubProcess` refuse to run once an engine has started, so a wrong order fails loudly
  instead of corrupting Ghostty's view of the environment. The test would then prove the scrub in a process of its
  own, as the log store tests run.
- Have the test stop unsetting variables that were present at launch. That drops part of what it proves.

## Next step

Confirm the cause. Read Ghostty 1.4.0's environment handling for the cached `environ` slice, or add a test that
starts an engine, unsets a launch-time variable, and starts a second engine.

## Triage notes

Verified 2026-12-05 by an unattended sweep.

- Duplicate of `20261129-scrubbed-environment-test-crashes-with-an-extra-variable` and of
  `20261127-terminal-test-exits-silently-under-make-select`. All three name the same test and the same silent exit. The
  engine-level cause is `20261127-terminal-engine-changes-the-apps-own-environment`, and the draft proposal UTERM-074
  covers all of them. This file stays open. Unattended triage never closes a bug as a duplicate.
- Reproduced on the current build. `make test-package-select PACKAGE_TESTS=TerminalSessionIntegrationTests/testShellSeesTheScrubbedEnvironmentAndUnitermsIdentity`
  prints the test's "started" line and the empty Testing library summary, then make reports Error 1.
- Confirmed this file's new facts by a direct `swift test --filter` of the same test from `Packages/UnitermKit`.
  `MAKELEVEL=1` alone exits 1 with no result. `FOO=bar` alone passes (Executed 1 test, 0 failures).
- The earlier note that a full `make test-package` passes this test still stands. A full run passes through the same
  scrub, so the ordering of classes in a full run likely changes what Ghostty has cached. That is unexplained.
- The `environ` slice hypothesis is still not confirmed. No probe was run for it, since Ghostty's source is not vendored.
  It fits the facts. A launch-time variable is removed by `unsetenv`, which shifts the array. An added variable is not.
- Judgement of the fix is the one the 2026-12-05 re-verification of the 20261129 bug recorded. The scrub must run before
  the first engine, but `setUp` builds one for every test. A class-level scrub works only if this class starts the first
  engine in the process. A child-process shell changes what the test proves. A guard in `scrubProcess` changes public
  behavior. These options are equally correct, and the choice shapes UTERM-074. So the decision is non-trivial.

Traced 2026-12-08, during the review of UTERM-074.

- The `environ` slice is real. Ghostty 1.4.0's `ghostty_init` keeps a slice of libc's `environ` array, with the length
  counted at that moment. On macOS it re-reads the array only once, inside that start.
- libghostty reads the slice at every config load and every new surface. The second engine's config load is where lldb
  stopped.
- The faulting read itself was not run as a probe. The Zig standard library that walks the slice was not read.
- UTERM-074 is accepted. Its patch makes libghostty copy the environment at start, and its M1 adds the regression test
  this file's "Next step" asks for.
