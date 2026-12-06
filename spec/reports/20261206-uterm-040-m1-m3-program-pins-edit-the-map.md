# UTERM-040 M1-M3: a program's map pins edit the map

<!-- session-report owner: 57e28f08-52e3-47e1-a3ad-8cb8b8c1b516 -->

This is the second row of the `/work-queue next 3` run whose state and plan best guesses live in
`20261206-uterm-076-m3-real-screen-checks.md`. The row starts after "Mark UTERM-076 implemented and move its row to
history". It has no dependencies.

## M1: One edit model for every source

Commit: "Give the map one edit model, a measured byte bound, and a way back from an unreadable edit".

### What was built

- The GeoJSON patcher addresses a pin by its stored `uniterm:id` when exactly one pin holds it. Otherwise it uses the
  pin's file position plus the coordinate the caller expects. A mismatch is refused.
- Patches carry optional fields, so an omitted label, accent, or glyph keeps its value. Unknown properties stay byte
  for byte.
- An edit writes `uniterm:id` only when it carries a new ID. It never makes a second holder. A MultiPoint split drops
  the ID from the copy. Only Point and MultiPoint features count as holders; a GeometryCollection counts as one
  holder and is not editable.
- Non-finite coordinates are refused before any change.
- Reads coalesce. Only a read of the newest bytes redraws or refuses the document.
- A read failure reverts nothing. The map keeps the last bytes a read accepted. While the latest read refuses the
  document, new edits are refused, undo and redo still run, and a notice and the "Edits not readable" segment name
  "Go Back to the Last Readable Map", a new Map menu command that is one undo step.
- Save writes only bytes a read accepted. It starts its own read when no in-flight read is of its bytes.
- An edit that would pass the byte bound is refused. Undo and redo never are.
- Each edit is its own undo step. The undo manager no longer groups by event. The reviewer checked that no user
  gesture relied on event grouping.
- An edit on a restored pane before it starts is refused. Before, it was silently dropped by the first open.
- The patcher joined `make fuzz` against the shipped reader, as `GeoJSONPatcherFuzzTests`.
- `make map-cost` runs the env-gated cost tests with `-O`.

### Measurements

Apple M3 Max, `make map-cost`, which builds the package tests with `-Xswiftc -O` (a `-c release` build of the
package tests does not compile, since the test fixture targets are missing in release). Times go through the
applet's apply path, undo registration, read, and redraw. Every feature in the test document carries a stored ID.

| Size | Decoder | Decoder peak | Worst edit by position | Worst edit by stored ID | Burst of 32 |
|---|---|---|---|---|---|
| 8 MiB | 0.16 s | +267 MiB | 23 ms | 23 ms | 0.24 s |
| 16 MiB | 0.29 s | +530 MiB | 23 ms | 29.9 ms | 0.47 to 0.50 s |
| 20 MiB | 0.39 s | +486 MiB | 23 ms | 36.7 ms | 0.60 s |
| 24 MiB | 0.47 s | +679 MiB | 24 ms | 44 ms | 0.71 s |
| 32 MiB | 0.62 s | +1003 MiB | 31 ms | 60 ms | 0.96 s |

- The 16 MiB decoder peak comes from an earlier unoptimized run. The optimized run's peak readings were unreliable at
  small sizes.
- About 21 ms of every edit is the 10,000-pin redraw, at any size.
- A single-size run at 16 MiB gave 39 ms for the first edit of a fresh process, and 31 to 32 ms for three stored-ID
  kinds. Two full sweeps agreed within 1 ms and set the bound.

### Checks

| Check | Result |
| --- | --- |
| `make lint` (fmt-check), `make check` | pass |
| `make test-package-select PACKAGE_TESTS='GeoDataTests MapViewerAppletTests AppletCatalogTests'` | pass, 3 env-gated cost tests skipped |
| `make fuzz` | 32 tests, 0 failures |
| `make build` | succeeded |
| `make test-app-select UI_TESTS='MapViewerUITests'`, coordinator, before the fix round | 21 tests, 0 failures |
| `make test-app-select UI_TESTS='MapViewerUITests'`, coordinator, after the fix round | 21 tests, 0 failures |
| `proposals.py check` | no findings |

Scope: as planned, widened by `AppletCatalogTests`, because M1 added a menu command that `BuiltInCommandsTests`
enumerates.

The flipped regression tests could not run against the old code, since the new API does not exist there. They assert
the opposite of the removed tests on the same scenarios. The restored-pane test did fail without its fix.

### Best guesses and deviations

1. The byte bound is 16 MiB, down from 32 MiB. The rule: the largest measured size where every edit kind stays under
   30 ms through the applet, with decoder time and memory as a second input. At 16 MiB the worst stored-ID edit is
   29.9 ms, a margin under 1 ms, and a noisy single run went over. Files of 16 to 32 MiB that opened before are now
   refused at open. If wrong: raise the bound and accept a longer main-thread gap, or lower it for margin.
2. The per-turn bound on map edit deliveries moved from M1 to M2, as a new M2 check. The plan placed it in M1. No
   program edit command exists before M2, and the bound lands before one ships.
3. `holders(of:)` was rewritten as one pass. It took 72 ms per stored-ID edit at 16 MiB before.
4. An edit that changes nothing registers no undo step.
5. The failed-state notice key is unique per refusal episode, so it posts again if a refusal recurs.

### Review

- adr-impact: consistent with ADR-08, ADR-11, ADR-15, ADR-17, ADR-18. It named one possible ADR candidate, "an
  applet that saves a document writes only bytes its own reader accepted". It is local to the map today, with no
  second editable applet, so it does not pass the "cuts across the system" test. Not recorded.
- Reviewer, ten findings, plus two from the M2 lookahead:
  1. The burst numbers came from an uncommitted patcher-only harness. Fixed: `make map-cost` measures the applet path.
  2. The 16 MiB bound rested on an unstated "half of 30 ms" rule, and stored-ID edits were not measured. Fixed: the
     rule above, with every edit kind measured, and `holders(of:)` sped up.
  3. The per-turn bound moved to M2. Kept as a run best guess, recorded in the Decision Log.
  4. The undo-memory risk lacked its amendment marker, and the files refused at open were not in Risks or Impacts.
     Fixed.
  5. Sentence structure in the Decision Log and the burst check. Fixed.
  6. Costly ungated cost tests and a tautological bound test. Fixed: gated, and the tautology dropped.
  7. A LineString or Polygon with `uniterm:id` counted as a holder. Traced: the reader shows no pin for it. Fixed,
     with tests.
  8. Duplicate `features` keys could split the span and the list. Fixed: the first is used, and a non-array first is
     refused.
  9. Count-based `Task.yield` waits in tests. Fixed: a gate signals when a read arrives.
  10. Dense doc comments on `apply` and `canEdit`. Fixed.
  11. (lookahead) An edit on a restored pane before start was silently dropped. Fixed, with a test that failed first.
  12. (lookahead) `BuiltInCommandsTests` lacked the Go Back command. Fixed.
- `proposals.py freeze` printed only UTERM-017's two hunks with origin `other`, left for the user.

## Status

In progress.
