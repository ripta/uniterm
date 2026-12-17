# A failed async terminal test ends the whole test run

**Status:** fixed 2026-12-12
**Fixed:** 2026-12-12
**Validation:** confirmed under lldb on 2026-12-11. `xctest` exits normally with status 75. It is not a crash
**Estimate:** medium; no open design decisions. Triaged 2026-12-12, details under "Estimate, 2026-12-12". The
"Sweep critique (2026-12-12)" section corrects the size, the flood test's fix, and the check's rule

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

## Sweep critique (2026-12-12)

The sweep's critic checked the estimate against the code. It found no open design decision. It corrected four points.

- Size. The fix covers all five classes that set `continueAfterFailure = false` and hold async tests, plus a check
  script and its Makefile line. That is medium. The classes are `TerminalSessionIntegrationTests`,
  `TerminalFrameCaptureTests`, `SessionLeaderSignalTests`, `SurfaceCreationFileCallTests`, and `ReplProcessTreeTests`.
- No class states a reason for the setting. It came in with the first class and was copied. Every signal these tests
  send goes through a guard on the process's start time or group, so a test that runs on after a failed assertion
  cannot signal a wrong process. The cost of running on is a wait that times out, 20 s or 40 s, once per failing test.
- The flood test needs a throwing check on the count, not `XCTUnwrap(requests.first)`. The assertion catches a count
  above 1, where `requests[0]` does not trap. The test would then wait 20 s and fail a second time, misleadingly. It is
  the only trap site in the five classes.
- The check script pins the fix, not the bug. A child `xctest` process could reproduce the status-75 exit, as
  `GhosttyStartTests` does for its probes. That would test XCTest's own behavior, so the static check is the better
  test. It fails on the unfixed tree by naming the five files.

The check's rule:

- It matches the assignment `continueAfterFailure = false`, not a comment that names the setting.
- A package test file fails when it holds that assignment and any `async` method. Signatures may wrap `async` onto the
  next line, so the scan is per file, not per line pair.
- `HostDeathTests` keeps the setting. It has no async method.
- `UnitermUITestCase` sets it for every UI test class through inheritance. So a UI test file fails when it holds an
  `async` method at all. None does today.
- It follows `scripts/check-no-setenv.sh`: a `--self-test`, then the run, both wired into `make check`.

Keeping the setting and making each precondition throw does not fix the bug. Any recorded failure ends the run, and
`waitUntil` records one before it throws.

## Fix, 2026-12-12

The five package test classes that held async tests no longer set `continueAfterFailure = false`:
`TerminalSessionIntegrationTests`, `TerminalFrameCaptureTests`, `SessionLeaderSignalTests`,
`SurfaceCreationFileCallTests`, and `ReplProcessTreeTests`. A failed assertion in an async test now fails that one test,
and the rest of the run goes on.

The flood test in `TerminalSessionIntegrationTests` now stops with a thrown error when the request count is not 1. It
no longer reaches `requests[0]` with a wrong count. A read of the other post-assert lines found no other trap.

`scripts/check-async-continue-after-failure.sh` is wired into `make check`. It pins the fix, not the status-75 exit.
It failed on the five files before the fix and passes after it.
