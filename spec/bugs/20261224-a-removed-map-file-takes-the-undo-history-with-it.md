# A map file that is removed takes the undo history of its tab with it

**Status:** fixed
**Observed:** 2026-12-24
**Validation:** reproduced by package tests run on the old code. Not run by hand in the app. See Fixed.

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

Not run by hand. Open a map, add a pin, save, and delete the file from a shell. Expected: the pins and the undo history stay,
and the map can be saved again. Actual, by the trace: both are gone.

## Fix

- Read the file before anything is dropped, as Revert does. When the read fails, keep the document, the pins, and the
  undo history, and say why.
- Count the map as unsaved then, so a close asks and Save can write it again.
- Keep watching the path, so the tab notices when the file comes back.

A reload that succeeds clears the undo history too. Whether an undo should reach back past it is a separate question.

## Fixed

A change on disk now reads the file before anything is dropped, and shares that read with Revert. When the read fails,
the tab keeps the document, the pins, and the undo history, says why, and counts as unsaved. Save asks its question for
a removed or a changed file, and writes the map again. A file that comes back with the map's own bytes counts as saved.
One that comes back with other content is read again, unless the tab holds an undo or a redo made since.

The map's watch now covers the file's folder, so a removed file is seen whenever it comes back. It also covers the
folder of the file a link names.

A Revert that Save As overtook could put the old file's pins under the new file's name. The shared read drops it.

The new tests in `MapKeptFileTests` and `FileWatcherTests` were run with the old `MapViewerApplet.swift` and
`FileWatcher.swift`. Two additions let them compile there: the watcher became readable by tests, and the map's watch
policy got its new name as an alias of the old one. Thirteen of the fifteen new tests failed. The one for a tab with
unsaved edits passed, since that behavior is unchanged. The one for a reopened tab passed, since the old code kept no
map to reopen. It failed with the new code once its guard was taken out.

A review then found four faults in the fix:

- A change could be dropped when a load finished while the change check was still reading.
- A kept map with an undo went on saying its file could not be read after the file came back.
- A kept map went on saying its file was missing after an unreadable file took its place.
- A link with a missing target, pointed into another folder, left the watch on the old folder.

Six tests for these failed before their fixes. They were run on the fix as it stood, not on the old code. Three more
tests cover a save that meets a reload and a second change during one. They passed as written, and failed once the code
they cover was taken out.

Three things stay as they were:

- A reopened tab whose file does not open still lets its unsaved pins go, with an error. That covers a kept map that was
  closed and reopened before its file came back.
- A tab that had unsaved edits when its file was removed counts as saved again once undo takes those edits back.
- A file whose permissions alone change raises no event. This was fixed later. See
  [20261225-a-change-of-permissions-alone-is-not-noticed-by-a-file-watch](20261225-a-change-of-permissions-alone-is-not-noticed-by-a-file-watch.md).
