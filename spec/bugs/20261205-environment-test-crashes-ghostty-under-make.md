# The scrubbed environment test crashes the test process when a scrubbed variable was set at launch

**Status:** open, cause not confirmed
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
