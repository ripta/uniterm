# A map can still lose its only copy after its file is removed

**Status:** open
**Observed:** 2026-12-25
**Validation:** case 4 reproduced by package tests run on the old code, and fixed. Cases 1 to 3 traced through the code,
not run. See Fixed.

## Observed

A map whose file was removed is kept in memory and counts as unsaved. Four paths could still let that copy go. The
fourth is fixed. See Fixed.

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
- A file that came back with other content was read again unless the tab held an undo or a redo.

## Fix

Cases 1 to 3 have one answer: the map in memory is the only copy, so it stays and counts as unsaved until it is saved or
the user lets it go.

Case 4 needed a design call. The user chose the first option.

1. Keep the map and say that the file changed on disk, as a tab with unsaved edits does. Save asks before it overwrites.
   The user picks Revert to see the new file.
2. Read the new file. A file that is only half written is then read again once it is whole.

## Fixed

Case 4. No file replaces a kept map on its own, whether its own file was removed or could not be read. Once another map
reads at the path, the tab says the file changed on disk. Save asks before it overwrites, and Revert reads the file. A
file that holds the map's own bytes still counts as saved. A file that does not read keeps the reason it was not read.

A kept map that is closed and reopened over another file keeps its pins the same way. A kept map whose file is found
under a new name, with other content, goes on with that name and keeps its pins.

The new and changed tests in `MapKeptFileTests` failed on the old code.
