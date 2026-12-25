# A map can still lose its only copy after its file is removed

**Status:** fixed
**Observed:** 2026-12-25
**Validation:** all four cases reproduced by package tests run on the old code. Not run by hand in the app. See Fixed.

## Observed

A map whose file was removed is kept in memory and counts as unsaved. Four paths could still let that copy go. All
four are fixed. See Fixed.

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

- `isDirty` compared the document with the bytes last saved. A tab with edits was not marked as kept when its file went.
- A reopen that could not read its file let its unsaved pins go. `saveForClose` then reached `guard let document else {
  return true }`.
- Opening a file into a reopened tab that had not read its own dropped its pins with no question, since the discard
  question looked only at a document.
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

Case 1. A tab with unsaved edits is now kept once it finds that its file no longer holds what it last read or saved. The
file may be removed, unreadable, no longer a valid map, or hold another map. Undo back to the saved pins then leaves the
tab unsaved, so a close asks. The mark is also set by a Revert that cannot read the file, by a Save that finds the file
changed, and by a reopen over a changed file. A Revert or a Save can find a change that no event reported. The file that
comes back with those bytes, or with the tab's pins, counts as saved and no longer reads as changed.

The new tests for this case in `MapKeptFileTests` failed on the code before it.

Case 2. A reopened tab whose file does not read takes the pins it was closed with as its map. It is kept, says why the
file was not read, and watches the path. That covers a file that is missing, unreadable, not a map, or moved and not a
map where it is found. No error drops the pins. A Save at a close asks about the file as it does for any kept map.

A trace and a test confirmed the false success: `saveUnsavedWork` returned true for a removed file, with nothing
asked and nothing written. A Save now reports failure while the carried pins are not the map yet, and a save for a close
reports failure when they were let go during it. Pins that name another file than the tab's are still let go, with an
error.

The new tests for this case failed on the code before it. `testUnsavedPinsThatCannotComeBackPostAnError` pinned the
old error and is removed, and `testARestoreOriginErrorTakesATurn` became
`testARestoreThatCannotReadItsFileKeepsThePinsAndRaisesNoError`.

Case 3. A file opened into a reopened tab that has not read its own now asks the discard question a tab with edits asks.
A decline keeps the pins, and a discard drops them with no error. Clear File Pins had the same gap and asks too. `load`
is unchanged. It asks no tab anything, and the app calls it only on a new tab.

A save for a close whose tab closed while the file was still being read returned true with nothing written. The close
and the quit that asked for the save act on that answer, and a quit would have lost the pins the closed record carries.
It now returns false while the closed tab holds unsaved pins.

The new tests for these failed on the code before them.

A review of the fixes found three gaps, fixed with tests that failed first. A write during a Revert of a kept map started a
reload over it, so the Revert did nothing. Go Back after a reader refused carried pins left no map, so a close did not
ask. A close or quit stopped by a tab closing mid-read said nothing. It now warns that the map was not saved.
