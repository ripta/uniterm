# A failed async terminal test ends the whole test run

**Status:** open
**Validation:** confirmed under lldb on 2026-12-11. `xctest` exits normally with status 75. It is not a crash
**Estimate:** small; no open design decisions. Triaged 2026-12-12, details under "Estimate, 2026-12-12"

## Observed

When an async test in `TerminalSessionIntegrationTests` fails, the `xctest` process exits with status 75 and prints no
summary. The tests after it in that run never run, and their results are lost.

This is what made the scrubbed-environment failure look like a silent exit, in
`20261127-terminal-test-exits-silently-under-make-select.md`.

## Cause

The class sets `continueAfterFailure = false`. In an async test, a failure with that setting ends the process instead
of ending the one test.

## Repro

1. Make any async test in `TerminalSessionIntegrationTests` fail, for example with an `XCTFail` at its start.
2. Run `make test-package-select PACKAGE_TESTS='TerminalSessionIntegrationTests'`.
   Expected: that test fails, and the rest of the class runs. Actual: the run ends at the failure with exit status 75
   and no summary.

## Fix

Stop relying on `continueAfterFailure = false` in the async tests of this class. Either works:

- Leave `continueAfterFailure` at its default, and end a test early with a thrown error where a later line would
  crash on a failed precondition.
- Keep the setting only in the synchronous tests that need it.

Other test classes that set `continueAfterFailure = false` and hold async tests are worth the same look.

Found on 2026-12-11, during UTERM-074 M1.

## Estimate, 2026-12-12

The lldb confirmation stands. The class's file has had no change to its `setUp` since 2026-12-11.

The two patterns are not equal. Only 6 test files in the package set `continueAfterFailure = false`. Every other async
test class leaves the default. The UTERM-074 M1 and M2 report records that two classes had the setting removed for this
reason. So the first pattern follows the codebase, and the decision is trivial.

`waitUntil` already throws after its `XCTFail`, so a failed wait ends the test, not the run. Dropping the setting leaves
one site that would trap on a failed precondition. In the flood test, `requests[0].resolve(.deny)` follows
`XCTAssertEqual(requests.count, 1, ...)`. It needs `try XCTUnwrap(requests.first)`. The other `requests[0]` and
`directories[0]` uses follow a `waitUntil` that throws, so they are safe.

Files the fix touches: `Packages/UnitermKit/Tests/TerminalSurfaceTests/TerminalSessionIntegrationTests.swift` (the
setting in `setUp`, one unwrap), 56 tests in the class. The same pattern is in four more files: `TerminalFrameCaptureTests`
(7 async tests), `SessionLeaderSignalTests` (3), `SurfaceCreationFileCallTests` (1), and `ReplProcessTreeTests` (2).
`HostDeathTests` has no async test, so it is safe. Each of the four needs a read of its post-assert lines for the same
kind of trap.

Regression test: a check script in the style of `scripts/check-no-setenv.sh`, with a self-test. It fails when a test
class that holds an `async` test method sets `continueAfterFailure = false`. It fails before the fix without ending any
test run.
