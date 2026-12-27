# A map follows its file into the Trash

**Status:** fixed
**Observed:** 2026-12-25
**Validation:** reproduced by package tests run on the old code, with the system's own move to the Trash in the UI test
VM. Not run by hand in the app, and Finder was not tried. See Fixed.

## Observed

A map's file is moved to the Trash in Finder. The tab finds the moved file through its bookmark, reads it, and clears
the undo history. It shows as saved, and Save writes into the Trash. A file moved or renamed elsewhere is followed the
same way, which is wanted.

## Cause

`SourceResolver` followed the bookmark when the stored path was missing. `commitReread` in
`Packages/UnitermKit/Sources/MapViewerApplet/MapViewerApplet.swift` then took the new path.

## Fix

It needed a design call. The user chose the first option.

1. Treat a file in the Trash as removed: keep the map, and count it as unsaved. A move elsewhere is still followed.
2. Follow every move.

## Fixed

The map's two reads that follow a bookmark, the load and the reload, now refuse a file that was moved to the Trash from
elsewhere. That covers a restore, a reopen, a Revert, and a change on disk. `TrashLocation` tells a Trash by its folder
name, `.Trash` or `.Trashes`, and then by asking the system. The name is looked at first, since it needs no right to
look into the folder. The tab keeps its path and its map, counts as unsaved, and says the file was moved to the Trash.
Save asks as for a removed file. A map opened from the Trash opens as usual, and is followed within it.

A change check asks the bookmark where the file went when nothing reads at the path, so a tab with unsaved edits says it
too.

A save replaced the file and left the bookmark naming the file that was gone. So a saved map was not seen going to the
Trash, and was not followed when renamed. Save As left no bookmark at all. The bookmark is now renewed after a write,
and whenever the file at the path holds the map.

The bookmark follows and Trash checks run on a dispatch thread, off the main thread and Swift's shared pool. The load of
a file opened by name still resolves on the shared pool, as before. It follows no bookmark.

Tried: the system's move to the user's Trash and to the Trash of a disk image volume, both in the VM. Not tried: iCloud
Drive's Trash, which is checked by its path alone, Finder's own command, and the app without access to the Trash.

The text, data, and image viewers still follow a file into the Trash. None of them holds the only copy of a document.

The new tests in `MapKeptFileTests` for the Trash failed on the old code, except the one for a map opened from the
Trash, which holds behavior that stays.

A review found two more faults, fixed with tests that failed first. A file opened from a Trash through a link to its
folder, and renamed there, was reported as moved to the Trash. A slow renewal of the bookmark could end after a later
one and store the bookmark of a replaced file.

The system's move to the user's Trash is now tried only where the test can take its file out again. The map's test uses
the Trash of a disk image volume of its own.
