# A map follows its file into the Trash

**Status:** open
**Observed:** 2026-12-25
**Validation:** traced through the code for a moved file. The Trash itself was not tried.

## Observed

A map's file is moved to the Trash in Finder. The tab finds the moved file through its bookmark, reads it, and clears
the undo history. It shows as saved, and Save writes into the Trash. A file moved or renamed elsewhere is followed the
same way, which is wanted.

## Cause

`SourceResolver` follows the bookmark when the stored path is missing. `commitReread` in
`Packages/UnitermKit/Sources/MapViewerApplet/MapViewerApplet.swift` then takes the new path.

## Fix

It needs a design call.

1. Treat a file in the Trash as removed: keep the map, and count it as unsaved. A move elsewhere is still followed.
2. Follow every move, as today.
