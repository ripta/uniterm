# A change of permissions alone is not noticed by a file watch

**Status:** fixed
**Fixed:** 2026-12-27, by UTERM-089 M8. A file's signature holds its mode, owner, and group, and the helper's watch asks
for attribute changes. See "Resolution".
**Observed:** 2026-12-25
**Validation:** traced through the code, not run.

## Observed

A map or a document whose file could not be read stays that way after the file is unlocked. The viewer reads it again
only once something else changes the file.

## Cause

`Packages/UnitermKit/Sources/FileWatching/FileWatcher.swift` compares a signature of the file that holds no permissions,
and its event mask does not ask for attribute changes.

## Fix

Ask for attribute events, and count a change of mode or owner as a change. No design call.

## Resolution

A viewer now watches through a lookup helper. The helper reports a change of mode or flags, and the signature that
uniterm compares holds the mode, the owner, and the group. Tests cover a change of mode through a real helper, and a
change of mode that happens while no watch runs.
