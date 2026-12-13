# Janet's task table can name a fiber the collector has freed

**Status:** open
**Estimate:** small; no open design decisions. Fix in the vendored file, as a second carried patch. See "Triage 2026-12-12".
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
