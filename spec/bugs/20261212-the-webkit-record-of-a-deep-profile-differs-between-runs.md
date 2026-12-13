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

## Fix

Depends on the cause. If the size is unstable by nature, the record should not carry an outcome for it, or the
fixture should produce a size that is stable. If the bound is wrong, fix the bound.
