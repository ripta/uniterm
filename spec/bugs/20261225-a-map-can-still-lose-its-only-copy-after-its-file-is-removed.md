# A map can still lose its only copy after its file is removed

**Status:** open
**Observed:** 2026-12-25
**Validation:** traced through the code, not run.

## Observed

A map whose file was removed is kept in memory and counts as unsaved. Four paths still let that copy go.

1. A map with unsaved edits whose file is removed. Undo back to the saved state, and the tab counts as saved. A close
   drops it without asking.
2. A kept map that is closed and reopened before its file comes back. Its pins are dropped, with an error. A Save at
   that close can report success after the pins were dropped.
3. A reopened tab whose file has not been read yet, when another file is opened into it. Its unsaved pins are dropped
   without a question.
4. A kept map when another program writes a different map at its path. The kept map and its undo history are replaced
   without a question.

## Cause

In `Packages/UnitermKit/Sources/MapViewerApplet/MapViewerApplet.swift`:

- `isDirty` compares the document with the bytes last saved. A tab with edits is not marked as kept when its file goes.
- A reopen that cannot read its file lets its unsaved pins go. `saveForClose` reaches `guard let document else { return
  true }`.
- `load` drops the pins of a reopened tab before the new file is read.
- A file that comes back with other content is read again unless the tab holds an undo or a redo.

## Fix

Cases 1 to 3 have one answer: the map in memory is the only copy, so it stays and counts as unsaved until it is saved or
the user lets it go.

Case 4 needs a design call.

1. Keep the map and say that the file changed on disk, as a tab with unsaved edits does. Save asks before it overwrites.
   The user picks Revert to see the new file.
2. Read the new file, as today. A file that is only half written is then read again once it is whole.
