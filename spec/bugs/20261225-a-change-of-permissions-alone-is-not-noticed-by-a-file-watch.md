# A change of permissions alone is not noticed by a file watch

**Status:** open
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
