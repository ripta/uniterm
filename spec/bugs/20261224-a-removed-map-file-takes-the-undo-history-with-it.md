# A map file that is removed takes the undo history of its tab with it

**Status:** open
**Observed:** 2026-12-24
**Validation:** traced through the code, not run.

## Observed

A map tab holds its document, its pins, and its undo history in memory. A tab with no unsaved edits reads its file again
when the file changes. When the file was removed, cannot be read, or is no longer a valid map, that read fails, and the
tab has already dropped all three. uniterm then holds no copy of the map. The tab also stops watching the file, so the
map does not come back when the file does.

A tab with unsaved edits keeps them.

## Cause

`applyDiskChange` in `Packages/UnitermKit/Sources/MapViewerApplet/MapViewerApplet.swift` calls `open`. `open` runs
`resetFileState` and `forgetDocument`, which also stops the watch, and only then reads the file. Revert had the same
fault, and now reads first.

## Repro

Not run. Open a map, add a pin, save, and delete the file from a shell. Expected: the pins and the undo history stay,
and the map can be saved again. Actual, by the trace: both are gone.

## Fix

- Read the file before anything is dropped, as Revert does. When the read fails, keep the document, the pins, and the
  undo history, and say why.
- Count the map as unsaved then, so a close asks and Save can write it again.
- Keep watching the path, so the tab notices when the file comes back.

A reload that succeeds clears the undo history too. Whether an undo should reach back past it is a separate question.
