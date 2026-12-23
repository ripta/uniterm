# An edited map past 32 MiB saves, but cannot be reopened

**Status:** fixed 2026-12-23
**Fixed:** 2026-12-23, confirmed fixed. [UTERM-040](../proposals/UTERM-040-program-map-pins-edit-the-map.md) M1 landed the fix on
2026-12-06, in "Give the map one edit model, a measured byte bound, and a way back from an unreadable edit".
**Estimate:** small; the bound's value waits on UTERM-040 M1's measurement.
**Triaged:** 2026-11-22 (still reproduces by trace; fix stays with UTERM-040 M1)
**Found:** 2026-11-21, during the UTERM-040 review of the map's caps

## Observed

UTERM-016 M1 says "Save can therefore never write bytes the map could not read". That holds for bytes that do not
parse. It does not hold for size. A document edited past the reader's 32 MiB byte bound reads back, saves, and then
fails to reopen with `tooLarge`.

## Cause

- The 32 MiB bound is checked only in `GeoJSONFileReader.bytes(of:limit:)`, which runs when a file is read from disk
  (`Packages/UnitermKit/Sources/MapViewerApplet/GeoJSONFileReader.swift:60`, `:74`).
- The read-back of an edited document goes through `layer(of:)` and `replaceDocument`
  (`MapViewerApplet.swift:862-930`). Neither checks size.
- `performSave` and `saveAs` do not check size either.

By hand it is hard to reach, since it takes many edits on a file near the bound. The file on disk stays intact, so
nothing is lost. The map simply refuses to open what it saved.

## Options

- Refuse any edit whose result would pass 32 MiB, before any effect, for every source. Undo and redo are never refused.
  UTERM-040's caps decision settles this for program and user edits alike, as an addition the user rules on at that
  proposal's review gate.
- Refuse at Save instead, and leave the edit in place. The user then holds unsaved work the map will not write.
- Raise the reader's bound. That moves the edge without closing it.

## Investigation notes

Triage run on 2026-11-22.

- The trace still holds on the current code. `replaceDocument` hands the edited bytes to the read-back with no size
  check. `performSave` and `saveAs` only wait on that read-back through `readAccepts`. Only `GeoJSONFileReader.bytes`
  enforces `maxBytes`.
- No test covers an edit past the bound. `MapFileTests` covers only a file on disk past it.
- The fix is one size check before the edit applies. The bound's value is not settled. UTERM-040's review gate chose a
  bound that M1 measures over keeping 32 MiB. A fix now would pick that number early.
- UTERM-040 M1 is not started.

## Fix

UTERM-040 M1 took the first option. `applyEdit` in `MapViewerApplet.swift` refuses any edit whose result would pass the
reader's byte bound, before any effect, for the user's edit and a program's alike. The user sees a warning, and a
program's command fails as `refused`. Undo and redo are never refused. The bound is now a measured 16 MiB, down from
32 MiB.

Every other route that replaces the document puts back bytes the map already held: undo and redo, a restored unsaved
document, and "Go Back to the Last Readable Map". So a save can no longer write a document past the bound.

Three tests pin it, and they passed on 2026-12-23 in the UI test VM through
`make test-package-select PACKAGE_TESTS=ByteBound`:

- `MapEditModelTests.testAnEditThatWouldPassTheByteBoundIsRefusedBeforeAnyEffect`
- `MapEditModelTests.testUndoAndRedoAcrossTheByteBoundAreNeverRefused`
- `MapEditCommandTests.testAnEditPastTheByteBoundIsRefusedBeforeAnyEffect`
