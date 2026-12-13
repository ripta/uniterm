# The WebKit record of a deep profile differs between runs of the same code

**Status:** open, not confirmed
**Validation:** not confirmed. Two smoke runs on 2026-12-12 wrote different outcomes for one profiler measurement.
The only source change between them was a doc comment. Nothing was rerun to see how often each outcome comes.
**Observed:** 2026-12-12, in the final review's fixes for a work-queue run

## Observed

`make test-webkit-smoke` rewrites `Packages/UnitermKit/Sources/BrowserInspector/Resources/webkit-compatibility.json`.
Its `browser/profiler` detail records a 1500 ms profile of the `/deep` fixture.

- The first run wrote "/deep 1500 ms profile 408667 bytes, +66 MB peak, 2413 ms".
- The second run wrote "/deep 1500 ms profile refused at 48603901 characters, +115 MB peak, 3042 ms".

The first run followed the change "Count the debugger deadline from the pause, not from its timer's first turn". The
second followed a trimmed doc comment in the same file. A comment cannot change a profile.

The capability passed both times. The record is committed, so it now says a deep profile is refused, where the commit
before says it is delivered.

Other details moved by small amounts, such as bytes and milliseconds. Those are expected. This one changed its
outcome.

## Cause

Not known. Two readings fit:

- The `/deep` fixture's profile size depends on timing. It sits near no bound in one run and 100 times larger in the
  next. Then the record states a fact that is not stable.
- The profiler's size bound, or its count of characters, is wrong in one of the two paths.

## Repro

Not run. Run `caffeinate -dimsu make test-webkit-smoke` several times with no source change, and compare the
`browser/profiler` detail after each run.

## Triage notes (2026-12-12, by reading only)

No smoke run was made. The record is informational, and a varying `/deep` line cannot fail anything.

- The `/deep 1500 ms` line is measured, not fixed. The profile size, the memory growth, the elapsed time, and the main
  actor stall are all measured. Only the path, the 1500 ms duration, and the 8388608-byte limit are fixed
  (`Tests/BrowserInspectorSmokeTests/DebugDrivers.swift`, `profileMeasure`).
- The fixture is real-time. `/deep` recurses 8000 frames in a loop that spins for 40 ms of wall clock every 50 ms.
  The profile size follows how many samples land and how deep each stack is. That depends on timing.
- The record's history agrees. `git log -S` on the record shows the line changing in most of the commits that
  rewrote it since 2026-12-01. It is bimodal. A delivered profile is 408 to 497 KB. A refused one is 34 to 54 million
  characters, far past the 8 MiB limit. The refused outcome is the common one. The elapsed time and the peak memory
  also move on every run.
- Reading cannot say why the sizes are bimodal. The cause of the 100 times jump is not known. A run that prints the
  frontend's sample count and stack depth for each `/deep` run would settle it. This triage may not run the smoke test.
- Nothing reads the line. Only the `/busy` result decides the capability: `passed` is set only for `/busy` delivered
  (`DebugDrivers.swift`, line 496). The app reads the record through `WebKitCompatibilityRecord`. It matches the build
  and reads the outcome. It uses `detail` only to explain a capability that did not pass
  (`PrivateCapabilityProbe.swift`, line 218). No test compares detail text. The tests that touch it only check
  the 512-byte cap. So the variance churns the committed file and fails nothing.
- Other details churn the same way. The debugger line moved from "resumed 6 time(s)" to "resumed 8 time(s)" in the
  same commit that moved the profiler line.

Contract: the doc comment on `debugDriver` says "What WebKit does that the product does not depend on goes into the
detail: ... and the sizes and costs of profiles and heap snapshots" (`DebugDrivers.swift`, lines 84 to 87). The `/deep`
profile size is such a measurement. The writer owns the contract. No document under `docs/` or the inspector proposal
states one for this line.

If the user would rather keep the committed record stable, these are design calls. None has a named answer:

- Record only the verdict for `/deep`, and print the numbers in the run's log.
- Make the fixture deterministic, for example a fixed recursion count with no wall-clock loop.
- Lower or raise the 8 MiB limit. This changes what a controller can read, so it is a product decision.

## Fix

Depends on the cause. If the size is unstable by nature, the record should not carry an outcome for it, or the
fixture should produce a size that is stable. If the bound is wrong, fix the bound.
