# Each pane close starts its own thread, with no cap on how many run at once

**Status:** fixed 2026-12-08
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

The user chose the second option on 2026-12-08: cap the threads that run at once, and let a reopen run its own
pane's step when that step has not begun.

A close now queues its step with `ClosePreparation.Scheduler`. The scheduler runs at most `limit` threads. A thread
that finishes a step takes the next queued one, and ends when the queue is empty. The queue holds each box weakly, so
a box the ledger dropped before its step began is skipped and never takes a thread. The threads keep the launch
read's stack size and user-initiated priority.

A box is in one of three states under its condition: not begun, running, or filled. A reopen reads a filled box and
waits on a running one, as before. It claims a not-begun box and runs the step on its own thread. The claim is atomic
under the condition, so a step runs once. A queued worker that finds the box claimed skips it. So a reopen never
waits behind another pane's step, and the wait stays bounded by one pane's decode.

A thread that cannot start uses the same path. The box stays not begun, and the first reopen claims it. The separate
inline-step fallback is gone.

The cap is the active processor count, with a floor of two. This is the implementer's choice, not the user's. A step
is CPU-bound decoding, so more threads than processors only slow each other. The floor keeps one slow pane from
holding the only thread on a one-processor machine. There is no setting for it. Tests pass a scheduler with a small
limit.

If a thread cannot start while closes are queued behind the cap, those queued steps wait for a thread that frees up,
or for their reopen to run them. Nothing hangs, since a reopen runs any step that has not begun.

Tests in `ClosePreparationTests` cover the cap, a reopen of a not-begun step, and a dropped not-begun entry.
