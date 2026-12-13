# Janet's task table can name a fiber the collector has freed

**Status:** fixed 2026-12-12
**Fixed:** 2026-12-12
**Observed:** 2026-12-11, while fixing `20261207-interrupted-repl-entries-leave-tasks-behind.md`

## Observed

Janet keeps every scheduled fiber in `active_tasks`, a table in its VM state. `janet_collect` marks the queued tasks,
the timers, and the roots. It does not mark `active_tasks`, and freeing a fiber does not remove its entry. The only
removals are in `janet_loop1`, after a resume that leaves the fiber unable to resume, and for a dead fiber's timer.

So a fiber that parks for good keeps its entry after the collector frees it. `(ev/spawn (ev/take (ev/chan)))` makes
one. The fiber waits on a channel that only the fiber names. The loop has nothing left to do, so the entry ends. Once
nothing names the fiber, a collection frees it, and its entry stays.

Two readers then touch the freed fiber:

- `abandon_form` in `Packages/UnitermKit/Sources/CJanet/uniterm_janet.c` calls `ev/all-tasks` at every Ctrl-C that
  ends a waiting entry. It schedules and kills each fiber in the list, which writes to it.
- A script or a REPL user who calls `(ev/all-tasks)` gets the freed fiber as a value.

The fix for interrupted entries does not cover this. It removes the entries of fibers the host abandons. A fiber that
parks without an interrupt is never abandoned.

## Repro

Not run. In a REPL, enter `(ev/spawn (ev/take (ev/chan)))`, then another entry, then `(gccollect)`. Then enter
`(ev/sleep 30)` and press Ctrl-C. The walk in `abandon_form` reaches the freed fiber. Freed memory often still reads
as before, so a crash may need an allocator that poisons freed blocks, such as a build with the address sanitizer.

## Options

- Mark `active_tasks` in Janet's collector, with a carried patch in `ThirdParty/janet-patches`. A parked fiber then
  lives until something removes its entry, so the table grows by each one. This needs a rule for when a parked fiber
  leaves the table.
- Remove a fiber's entry when the collector frees it, with a carried patch. The table then never names a freed fiber,
  and a parked fiber that nothing names is still collected.
- Stop reading `ev/all-tasks` in `abandon_form`, and track the entry's fibers in the host. This leaves a script's own
  `(ev/all-tasks)` call exposed.

This is Janet's own behavior, so it may be worth reporting upstream once a run confirms it.

## Triage 2026-12-12

Confirmed by trace in `Packages/UnitermKit/Sources/CJanet/janet.c`. No run was made, because a triage run writes no test.
The path is deterministic and does not depend on collector timing, since `(gccollect)` forces the collection.

- `janet_schedule_general` puts the fiber in `active_tasks` and sets the task flag.
- `janet_ev_mark` marks only the spawn queue and the timers. `janet_collect` marks nothing else from the table.
- `janet_deinit_block` frees a fiber without touching `active_tasks`.
- `janet_cfun_ev_all_tasks` pushes every key it finds, freed or not.
- `abandon_form` in `uniterm_janet.c` then calls `janet_schedule` on each key. That reads and writes `fiber->gc.flags`
  of freed memory.
- The REPL keeps the last value in `_`. So the fiber is freed only after the next successful entry replaces `_`. This
  matches the repro.
- The final `janet_clear_memory` runs before `janet_ev_deinit_common` frees the table. A removal at free time is safe at
  shutdown too.

The interrupted-entries fix added `janet_ev_forget_task` as patch `001-forget-task.patch`. So a carried patch against
the vendored Janet already exists, and the vendor script applies each patch in order.

### Fix options

- Vendored, complete (recommended). Add `002` to `ThirdParty/janet-patches`. In `janet_deinit_block`, in the fiber case,
  drop the fiber from `active_tasks` when it carries the task flag. The table never names a freed fiber. A parked fiber
  that nothing names is still collected. It covers `abandon_form` and a script's own `(ev/all-tasks)`. The cost is a
  second carried patch. Re-vendoring needs the network, and `--record` rewrites `janet.pin`. The edit adds lines inside
  the collector's section, so check that the core image's recorded line numbers do not move. `001` avoids this by
  sitting at the end of its file.
- Host only. Cannot be complete. The host cannot see which entries the collector freed. It could forget every task when
  a form ends with the loop idle. A collection inside the same form still frees a parked fiber first. Even the lock
  around `ev/all-tasks` comes too late. A script's own `(ev/all-tasks)` stays exposed.
- Mark `active_tasks` in `janet_ev_mark`. Also vendored. It makes every parked fiber immortal until something removes
  its entry. That leaks, and it needs a rule for when a parked fiber leaves. It is less robust than the first option.

### Expected regression test

In `Packages/UnitermKit/Tests/ScriptHostTests/ScriptEventLoopTests.swift`, beside the test near line 192. Drive the REPL
with these entries. Spawn `(ev/spawn (ev/take (ev/chan)))`. Enter one more form so `_` moves on. Enter `(gccollect)`.
Print `(length (ev/all-tasks))`. The count must equal the baseline taken before the spawn. On the unfixed code it is
one higher, which needs no sanitizer. A second test may press Ctrl-C afterward and check that the REPL stays alive.

## Sweep critique (2026-12-12)

The sweep's critic checked the estimate against the code. It agreed with both fix decisions. It found the path above
wrong, and with it the repro and the expected test.

The filed path cannot happen. A fiber that parks through the loop holds the loop's listener count above zero. So the
REPL entry `(ev/spawn (ev/take (ev/chan)))` never returns to the prompt. `run_loop_to_idle` blocks in `kevent` until
Ctrl-C. `abandon_form` then forgets the fiber while it is still alive. No stale entry is left. The `_` reasoning does
not apply either.

The bug is real on another path: a collection inside one form. Traced, not run.

1. In `(do (ev/spawn (ev/take (ev/chan))) (ev/sleep 0.05) (gccollect) ...)`, the spawned fiber parks.
2. The sleep's timer wakes the driver, and `(gccollect)` frees the parked fiber.
3. `janet_deinit_block` drops the fiber's listener count. Its entry stays in `active_tasks`.
4. The form can now end. A later `(ev/all-tasks)`, or the walk in `abandon_form` at a Ctrl-C, touches freed memory.

An automatic collection in a form that allocates a lot can do the same with no `gccollect`.

Why the chosen fix is safe:

- `active_tasks` is plain allocated storage, not a collector block. `janet_table_remove` writes a tombstone. It neither
  allocates nor rehashes. The lookup compares pointer bits and never reads through a key.
- Janet already expects a parked fiber that nothing names to be collected. Channels, streams, timers, and threads mark
  or root every fiber that can still be resumed. So the patch hides no wider problem.
- Marking `active_tasks` would be worse than a leak. It would hold the listener count up, and a form that parks a fiber
  on an unreachable channel would hang until Ctrl-C.
- Keep the task-flag guard. The table starts at capacity 0, and a lookup on an empty table asserts.

Corrected test shape:

- Take the baseline and the check from forms of the same shape, since a driver that waited is in the table itself.
  Baseline: `(do (ev/sleep 0.05) (gccollect) (length (ev/all-tasks)))`. Check: the same form with a parking spawn before
  the sleep. The unfixed code reads one higher.
- Spawn inside a helper that returns nil, such as `(defn park [] (ev/spawn (ev/take (ev/chan))) nil)`. A stale stack
  slot may otherwise keep the fiber reachable. This part is not traced.
- `gccollect` is reachable. The sandbox does not cover it.

Corrected vendoring notes: the Janet tarball is cached under `.cache/janet/dl`, so this machine needs no network. The
vendor script rebuilds the core image. The collector's section defines no core function, so no recorded line moves.
`janet.h` need not change.

## Sweep Attempts

- 2026-12-12. A sweep wrote the fix and its test, and rolled both back. They sit in the stash named
  `bug-sweep: 20261211-task-table-can-name-a-collected-fiber`.
  - The fix agent reported `fixed`. Patch `ThirdParty/janet-patches/002-forget-freed-fiber.patch` removes a fiber from
    `active_tasks` when the collector frees it, guarded by the task flag. `janet.c` and `janet.pin` were regenerated
    with `scripts/vendor-janet.sh --record`.
  - The regression test is `ScriptEventLoopTests.testCollectedParkedFiberLeavesTheTaskTable`. Without the fix it failed
    with `("2") is not equal to ("1")`. With the fix it passed, and so did its class.
  - The reach check found a reach: memory safety between a script and the host. So the check took `make check`,
    `make test-helper-sandbox`, and the full `make test-package`. The first two passed.
  - `make test-package` failed one test: `ImageViewerAppletTests.HelperClientTests.testAHelperOfAnotherVersionIsRefused`,
    at `HelperClientTests.swift:484` to `486`. The client saw no end in 21.6 s.
  - With the fix stashed, the same full run passed, that test included. The sweep's rule does not pin a test that
    passes at the earlier commit. So the fix did not land.
  - The failing test starts a `/bin/sh` stand-in for the image helper. It runs no Janet. The sweep's coordinator reads
    the failure as a flake of the stand-in family in `spec/flaky-tests.md`, not as a break by this fix. That reading
    is not proved. One passing run does not prove it.

## Fix (2026-12-12)

A triage run reapplied the sweep's fix and test on current `develop`. Before the fix, the regression test failed with
`("2") is not equal to ("1")`. So the bug still reproduced, deterministically.

The fix adds `ThirdParty/janet-patches/002-forget-freed-fiber.patch`. When the collector frees a fiber that carries the
task flag, the patch removes the fiber's entry from `active_tasks`. So Janet's task table never names a freed fiber. A
script's `(ev/all-tasks)` and the walk in `abandon_form` at a Ctrl-C both see only live fibers. A parked fiber that
nothing names is still collected. `janet.c` and `janet.pin` were regenerated with `scripts/vendor-janet.sh --record`.

The regression test is `ScriptEventLoopTests.testCollectedParkedFiberLeavesTheTaskTable`. It and its class pass. So do
`make check` and `make test-helper-sandbox`. The full `make test-package` passed as well, with no failures.
