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

## M2: Edit commands

Commit: "Let a program's pin commands edit the map's document".

### What was built

- Four commands edit the document through the same edit core as the user's edits: `add-pin`, `remove-pin`,
  `clear-pins`, and `set-pins`. Each is one undo step, marks the map unsaved, and is written by Save.
- `add`, `remove`, `clear`, and `set-layer` are retired. A new retired-names table on the applet command schema is
  checked by the dispatcher after the version check and before the unknown-command reply. The code is
  `unknown-command` with reason `retired`, and the text names the replacement.
- A pin is addressed by `id` or by `at:{position, coordinate}`. An `id` beside `at` stores that ID on the pin.
- `clear-pins` and `set-pins` take a `prefix`, matched at a `/` boundary and by bytes. A prefix is at most 62 bytes,
  so a 64-byte ID has room past the scope. A prefix set that holds a MultiPoint or GeometryCollection is refused whole
  before any effect. `set-pins` never leaves a second holder of an ID it wrote.
- An empty label, accent, or glyph resets that field to its default.
- The gate: `mayShow` on the pane's file, at the effect, before any reply that depends on the document.
- A failed-read refusal is `failed` and names only "Go Back to the Last Readable Map". An opening refusal is
  `refused` with retry text.
- A shared `onePerTurn` flag on the message schema. The dispatcher delivers at most one flagged command per drain,
  per window. Order and every reply are kept.
- Command layers, the earlier-run mark, Clear Program Pins, the layer snapshot, `commandLayerCount`, and the layer UI
  are gone. A version 1 payload that holds the count still decodes.
- `add-pin`'s past-limit notice reads a cached range of shown points, set by the last read and widened by each edit.
  The patcher walks the document only when the range leaves the answer open.
- The per-command bound stays 624 pins. The `set-pins` envelope is 1,044 bytes.

### Measurements

`make map-cost MAP_COST_MIB=16`, Apple M3 Max, `-O`: place-new 29.5 ms, the worst of the rest 28.5 ms, the first edit
of a fresh process 32.6 ms. 32 `add-pin` through the dispatcher gave a longest gap of 29 ms. The same 32 in one turn
would take 430 ms.

### Checks

| Check | Result |
| --- | --- |
| `make lint`, `make check` | pass |
| full `make test-package` | pass, after one self-caused failure fixed (a stale "Clear Program Pins" title) |
| `make fuzz` | pass |
| `make build`, `xcodebuild build-for-testing` | pass |
| `make test-app-select UI_TESTS='MapViewerUITests'`, coordinator, before the fix round | 20 tests, 0 failures |
| `make test-app-select UI_TESTS='MapViewerUITests'`, coordinator, after the fix round | 20 tests, 0 failures |
| `proposals.py check` | no findings |

Scope: as planned. The coordinator viewed the `uterm-040-m2-program-pin-look` review screenshots in light and dark.
Program pins look like file pins, the callout offers Edit, and the status bar reads "Edited" and "10 pins".

### Best guesses and deviations

1. The names `add-pin`, `remove-pin`, `clear-pins`, `set-pins`, from the plan.
2. The `at` address shape, chosen so M3's `pins` and `pin-selected` can return the same address.
3. The shown-point count is cached, not walked. The lookahead's walk cost 9 ms per adding edit at 16 MiB, which put
   place-new at 38 ms, over the 30 ms bound.
4. The cache never widens by `changed`. MapKit refuses a document with an off-globe point, so no patch can move one
   onto the globe. `GeoJSONFileReaderTests.testTheDecoderRefusesADocumentWithAPointOffTheGlobe` pins that premise.
5. The granted driver case is proven at the applet level with a scoped `ReadAccess`, not through `request-read` end
   to end.
6. "An exec driver holds no path-reading power" was stale, since `request-read` gives drivers read grants. It was
   corrected in place in two autonomous decisions, with Decision Log entries.
7. The hand-check id `uterm-008-m3-program-pin-look` became `uterm-040-m2-program-pin-look`. No hand-check asset
   named it. UTERM-008's frozen text still names the old ids.

### Bugs found

- The default `readLayer` read back an edit with the default limits, not the pane's. Fixed with
  `MapReadLimitsTests`, which failed first. Its hunks in `MapViewerApplet.swift` sit among M2's, and the M2 tests
  depend on it, so it rides in the M2 commit, which names it.
- UTERM-063, implemented, named the map's command-pin snapshot among internal versions. M2 removed the snapshot. The
  implementer edited the frozen text as a correction of fact. The claim was true when UTERM-063 shipped, so the
  coordinator reverted that edit and logged a supersession by UTERM-040 instead.

### Review

- adr-impact: no conflicts. ADVISORY under ADR-15: only a program's edits can wait a turn. M2's As built now says a
  user's edit is one gesture per event, so a burst in one turn has no user counterpart, and the bound follows ADR-14
  P15 and ADR-08. Its two ADR candidates were checked against the ADR bar. Retired names refused by name restate
  UTERM-063's rule, and ADR-13 P4 leaves applet schemas to their own rule; the user declined this candidate on
  2026-11-21. The per-window delivery bound is covered by ADR-14 P15 and ADR-08. Neither recorded.
- Reviewer, five findings:
  1. The odd-shape rule widened to MultiPoint without a log line. Fixed.
  2. The shown-range cache ignored patches that move a pin onto the globe. Traced: not reachable. A comment and a
     premise test were added.
  3. No pane-level test of the cached range across an unsettled burst or after undo. Fixed, with a test that failed
     when the reset was removed.
  4. The prefix bound disagreed across the schema, the constant, and the scope. Fixed: one 62-byte rule.
  5. UTERM-017's two freeze hunks, origin `other`. Left for the user.

## M3: The listing

Commit: "List the map's pins for programs, and send the address with a selection".

### What was built

- `pins` replies at once with a handle. It snapshots the document as it is on receipt. `read-pins` takes the handle
  and an offset, may wait while the listing builds off the main thread, and answers `{pins, offset, total}`.
- Each entry carries `label`, `coordinate`, `editable`, and either `id` or `at`. Either passes straight back to
  `add-pin` and `remove-pin`. `id` appears only for a single Point whose stored ID no other pin holds and that passes
  the ID shape check.
- Points inside a GeometryCollection are listed with `editable: false`.
- Labels are cut to 1,024 bytes at a character boundary. A page holds at most 56 KiB and 1,024 entries.
- One listing per caller per pane. A new `pins` replaces it. Grant end, a control change, close, another file, and
  a driver's remembered read grant revoked mid-run each free it, and fail any waiting read.
- Each `read-pins` checks the gate on the snapshot's file and on the pane's current file. A waiting read is checked
  again when it settles.
- `pin-selected` carries `id` or `at` when the receiver may read the pane's file at emit time, and only `source`
  otherwise.
- The address index is built off the main thread beside every read.
- `grantDidEnd` moved into the shared `Applet` protocol with a no-op default. `ownerEnded` calls it for every pane's
  applet. `CallerOwning` keeps its requirement, and the map does not adopt it.

### Measurements

`make map-cost MAP_COST_MIB=16` on an idle machine, twice with the address index and twice with an empty-index
control. Every warm edit kind stayed under 30 ms with the index, at worst 29.4 ms. The first add of a fresh process
was 31.3 to 33.2 ms with or without the index. The warm second add was about 20 ms. M1 recorded that a cold first edit
does not set the bound, so the bound stays at 16 MiB. The control run went over 30 ms on delete by stored ID twice,
so this machine's noise crosses the line without the index. The index adds about 10% to a 32-command burst's total
time and nothing to the longest gap.

### Checks

| Check | Result |
| --- | --- |
| `make lint`, `make check` | pass |
| full `make test-package` | pass, before and after the fix round |
| `make fuzz` | pass |
| `make build`, `xcodebuild build-for-testing` | pass |
| `make test-app-select UI_TESTS='MapViewerUITests'`, coordinator, before the fix round | 20 tests, 0 failures |
| `make test-app-select UI_TESTS='MapViewerUITests'`, coordinator, after the fix round | 20 tests, 0 failures |
| `proposals.py check` | only the coordinator's two findings |

Scope: as planned, widened by WindowKit and ExecDriver tests, since the fix round changed the driver trust path.

### Best guesses and deviations

1. Commands `pins` and `read-pins`, no `discard-pins`, from the plan.
2. GeometryCollection points listed as not editable.
3. A listing's memory is part of the "Program-driven undo memory" risk, capped by the 16 MiB document bound. The
   72 bytes per pin is an estimate of the struct size, not a measurement.
4. A driver's listing is freed by the control generation bump on run end and revoke, and by a direct grant-end call
   when a remembered read grant is revoked mid-run. A driver's command grant is named by its pane, so `ownerEnded`
   alone never matches it.
5. The exec-JSON page proof builds control-character labels by hand, since the label rule turns control characters
   into spaces.

### Review

- adr-impact: consistent with ADR-05, ADR-08, ADR-11, ADR-14, ADR-15, ADR-17. The `grantDidEnd` lift changes a
  contract every applet implements. ADR-14 P6 and P11 state its invariant, that a grant end reaches everything the
  grant held, so it is covered and not recorded as a candidate.
- Reviewer, seven findings:
  1. The cost numbers crossed 30 ms and the As built blurred them. Rerun on an idle machine with a control. The bound
     holds on warm edits. The text now states the numbers plainly.
  2. The nested-collection and off-globe claims outran the tests. Fixed: real-reader nested test, patcher refusal
     test, off-globe index test, and the claims trimmed to match.
  3. A remembered read grant revoked mid-run left the driver's listing. Fixed, with a test that failed first.
  4. No tests freed a driver's listing, and the exec-JSON bound rested on arithmetic. Fixed: run end and revoke tests
     with a waiting read, and a worst-case frame test.
  5. The example-loop skip lacked a reason. Fixed.
  6. Test-only exports in `MapPinListings`. Removed.
  7. Proposal prose. Fixed.

## Row review

Range: from "Mark UTERM-076 implemented and move its row to history" to "List the map's pins for programs, and send the
address with a selection".

- Reviewer: no findings against the work. The single edit path, the address rules, the 16 MiB bound, the gate, and the
  shared AppletKit and WindowKit changes agree across the three milestones. The proposal's markers each match a
  Decision Log entry. One note: an unreachable final `else` in `addPin` in `MapViewerApplet+Remote.swift`. It is
  harmless, and the final review's fixes take it.
- adr-impact: no conflicts across the row. Two notes, recorded here for the user:
  - ADVISORY under ADR-15, which is proposed: `clear-pins` and `set-pins` act only on pins whose stored ID has the
    caller's prefix, while the user's Clear File Pins clears every pin. The proposal treats the prefix as a
    program-only namespace operation with no user counterpart. Clear File Pins may be read as that counterpart.
  - PLAUSIBLE under ADR-02 P6: a pin with no stored ID is addressed by position and coordinate, which the proposal
    accepts. ADR-02 covers pane-tree nodes and tabs, so a pin may not be a place it governs.
- `proposals.py freeze`: only UTERM-017's two hunks with origin `other`, which are not this run's work. They are left
  for the user.

### Checks

| Check | Result |
| --- | --- |
| full `make test-app`, coordinator | 383 tests, 0 failures, 48 minutes |
| full `make test-package` | passed in M3's fix round on the committed tree |
| crash reports during the UI run | none; the newest report predates the run |

UTERM-040 is now `implemented`, the index says so, and the row moved to `history.md`, in "Mark UTERM-040
implemented and move its row to history".

## Status

All three milestones are DONE, and UTERM-040 is implemented. For the user's review: the 16 MiB bound, with a margin
under 1 ms on warm stored-ID edits; the per-turn bound moving from M1 to M2; and the two adr-impact notes above.
