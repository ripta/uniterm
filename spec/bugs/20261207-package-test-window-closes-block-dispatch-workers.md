# Window closes in the package tests leave dispatch workers blocked in AppKit's animation loop

**Status:** open
**Estimate:** small; one decision, where the fixtures turn window animation off.
**Observed:** 2026-11-06, during the UTERM-017 M1-M3 work, when a full `make test-package` hung
**Validation:** confirmed on 2026-11-06 by an in-process thread walk. On 2026-12-07 the code was read again and holds
no fix. The thread count was not measured again.

## Observed

A full `make test-package` hung on 2026-11-06. 70 of 76 threads were blocked in `-[NSAnimation _runBlocking]`. The
report `spec/reports/20261106-uterm-017-m1-m3-status-bar-placement.md` near line 170 records the walk. The blocked
threads were GCD workers. Window closes in earlier package tests left them there, so the global pool had almost none
left. A later test that queued its work on that pool never ran it.

Setting `animationBehavior = .none` made the failing test pass. That change did not land. The one fix that landed
moved the status flood test onto its own threads, in `Packages/UnitermKit/Tests/StatusKitTests/StderrIngressTests.swift`
near line 21. The leak itself stayed. UTERM-017's As built block near line 432 says so.

No source or test file sets `animationBehavior` or names `NSAnimation` today. `WindowFixture.cleanUp()` in
`Packages/UnitermKit/Tests/WindowKitTests/WindowFixture.swift` near line 135 discards defaults and closes nothing. 45
package test files call `window?.close()` or `window.close()`. The report counted 5 such calls at the time. Any
package test that queues work on the global pool after those closes can stall the same way. `spec/flaky-tests.md` and
UTERM-046 do not cover it.

## Fix

Turn off window animation for every window a package test makes, so a close never starts a blocking animation. The
design call is where:

- In the shared fixtures, such as `WindowFixture`, plus each test file that builds its own window. This keeps product
  code unchanged, but a new test that builds a window by hand can leak again.
- In the product, behind an injected setting that the test host sets. One place covers every window, at the cost of a
  test-only switch in product code.
- Find out first why a close runs a blocking animation on a worker thread at all. A close off the main thread would be
  a bug of its own.

## Repro

Run the full `make test-package`. A hang shows as a run that stops making progress. Sample the test process with
`sample` or walk its threads. Most threads sit in `-[NSAnimation _runBlocking]`.
