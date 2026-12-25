# A map file that is removed takes the undo history of its tab with it

**Status:** open
**Observed:** 2026-12-24
**Validation:** traced through the code, not run.

## Observed

A map tab with no unsaved edits reads its file again when the file changes. When the file is removed or cannot be read,
that read fails. The pins and the undo history are dropped before the read. A tab with unsaved edits keeps them.

## Cause

`applyDiskChange` in `Packages/UnitermKit/Sources/MapViewerApplet/MapViewerApplet.swift` calls `open` with nothing
checked first. `open` forgets the document, then reads the file. Revert had the same fault, and now reads first.

## Repro

Not run. Open a map, add a pin, save, and delete the file from a shell. Expected: at least the undo history survives, so
the pins can be saved again.

## Fix

It needs a design call.

1. Keep the pins and the undo history, say that the file is gone, and treat the map as unsaved. The user can save it
   again.
2. Show that the file is gone, as today, and keep the history for when the file comes back.
