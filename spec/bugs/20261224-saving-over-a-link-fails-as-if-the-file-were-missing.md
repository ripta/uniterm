# Saving over a link fails as if the file were missing

**Status:** open
**Observed:** 2026-12-24
**Validation:** not confirmed in the app. A probe of the system call failed this way. Whether a save panel returns a
link's own path was not checked.

## Observed

When the target of a save is a symbolic link, the save fails and says that the file does not exist. The link and its
file stay as they were. A map saved again to its own file is not affected, since the map resolves the link first.

## Cause

`FileReplacement` in `Packages/UnitermKit/Sources/AtomicFile/FileReplacement.swift` passes the path to `replaceItemAt`,
which fails on a link. Map Save As, screenshots, canvas exports, and saved tab lists use it.

## Repro

Not run in the app. Make a link to a file, choose the link in the save panel of a screenshot, and agree to replace it.

## Fix

It needs a design call.

1. Resolve the link and replace the file it leads to. The link stays. A map saved to its own file does this today.
2. Replace the link itself with the new file. The file it led to stays as it was.
