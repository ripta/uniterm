# An interrupted REPL entry leaves its fibers in Janet's task table

**Status:** open
**Estimate:** small; no design decision.
**Observed:** 2026-12-07, while fixing `20261206-ev-sleep-returns-at-once-in-scripts.md`
**Validation:** confirmed in code. Not measured.

## Observed

When Ctrl-C ends a REPL entry that is waiting on the event loop, the host abandons the entry's fibers. It marks each one
dead and stale, so none runs again and Janet's loop drops its timers. But the fibers stay in Janet's `active_tasks`
table, since only the loop removes a task, and only after the task runs. Each interrupted entry adds its fibers to the
table for the rest of the REPL's life.

A script run is not affected, since an interrupt ends the run.

## Fix

Remove each abandoned fiber from `active_tasks` when the host abandons it. The table is in Janet's VM state, so the
fix needs a public call that removes a task, or a way to reach the table from the host. Do not edit the vendored
`janet.c`.

## Repro

In a REPL, run `(ev/spawn (ev/sleep 30))` and press Ctrl-C, many times over. Then `(length (ev/all-tasks))` grows by
the abandoned fibers each time.
