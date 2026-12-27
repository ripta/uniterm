# A repaired file name shares its pick with a real one

**Status:** fixed
**Observed:** 2026-12-24

## Observed

Not confirmed. Found by reading the code. The File Explorer keeps the picked rows by name. A name on disk that is not
valid UTF-8 shows with replacement characters. When another entry really has that name, both rows have the same text. A
reload of the listing can then select both when the user picked one.

The effect is small. The repaired row is never opened, entered, or dragged, and the pane says so.

## Repro

Not run, since APFS refuses such names. It needs a volume that allows them, such as some network mounts. In one folder,
make a file whose name holds an invalid byte, and a second file whose name has U+FFFD in that place. Pick one, and let
the folder refresh. Expected: only that one stays picked.

## Fix

The pick is restored by name in `Packages/UnitermKit/Sources/FileExplorerApplet/FolderTableView.swift`. It needs a
choice of what identifies a row:

- The name's raw bytes. Two entries in one folder never share them. This also gives later work on moves and renames an
  exact name to act on.
- The name with a mark for "repaired". It is smaller, and two repaired names can still match each other.

## Fixed

A row is now picked by the bytes of its name on disk, so a repaired name never shares a pick with another entry. A test
with an injected listing showed the fault before the fix: picking the repaired row picked the other too, and Return then
opened the file that really has the name. So the effect was larger than the one described above.
