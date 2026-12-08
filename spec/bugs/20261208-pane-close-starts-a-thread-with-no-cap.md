# Each pane close starts its own thread, with no cap on how many run at once

**Status:** open, not confirmed
**Estimate:** small to medium; one non-trivial decision, whether closes share a bounded set of threads. A shared set changes the bound on the wait that ADR-08's recorded deviation names.
**Found:** 2026-12-08, in the review of UTERM-051 M3

## Observed

`ClosePreparation.start` in `Packages/UnitermKit/Sources/WindowKit/ClosePreparation.swift` creates one thread for each
pane close. The thread runs the pane's restore step and ends. Its stack is the launch read's size, at least 8 MiB of
virtual memory. Nothing limits how many of these threads exist at once.

A user closes one pane at a time, so one or two threads run. A script that closes thousands of panes in one turn
starts that many threads. An entry the undo list evicts at once still gets its thread, which then skips the step.

## Cause

The reopen's wait is bounded by one pane's decode. That is the bound in UTERM-051's ADR Deviations. A single shared
worker would make a reopen wait behind every earlier close, which breaks that bound. So each close got its own thread.

## Repro

Not run. The count is by inspection of the code above. No failure has been seen. When thread creation fails, the
first reopen runs the step on the main thread, so the app decodes there and does not hang.

## Fix

Not settled. Three options.

- Leave it. The fallback already covers a thread that cannot start. The cost is a main-thread decode in that case.
- Cap the threads that run at once, and let a reopen run its own pane's step itself when that step has not begun.
  The wait stays bounded by one pane's decode. The cost is a decode on the main thread for a reopen that arrives
  during a burst.
- Skip the thread for an entry that is evicted before its step starts. This trims the burst case only.
