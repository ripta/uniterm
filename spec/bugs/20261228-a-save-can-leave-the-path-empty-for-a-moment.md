# A save can leave the path empty for a moment, even when saves take turns

**Status:** open
**Validation:** seen by a temporary probe in the UI test VM on macOS 26.6.2; the cause inside `replaceItemAt` was not traced
**Observed:** 2026-12-28, while fixing [three saves to one path](20261222-three-saves-to-one-path-at-once-can-fail-one-of-them.md)

## Observed

A thread that only runs `lstat` on a path sometimes finds nothing there while uniterm replaces the file. It happens even
when no two writes run at once.

| Writers | Saves | Looks | Absent |
|---|---|---|---|
| 8, taking turns | 116,218 | 44 million | 5 |
| 1, beside 7 more threads that look | 44,984 | 16 million | 2 |

No save failed in these runs. Triage of the older bug saw no absence with one writer over 160,000 saves, so it is rare.

## Expected

The path names a whole file at every moment, the old one or the new one. A program that opens the file during a save
should never be told that it does not exist.

## Cause

Not traced. `FileReplacement` in `Packages/UnitermKit/Sources/AtomicFile/FileReplacement.swift` replaces the file with
`FileManager.replaceItemAt`. In the same VM, `resolvingSymlinksInPath` gave no wrong name in 200,000 calls beside a
looping `rename(2)`, and 7 beside a looping `replaceItemAt`. That suggests the call and not the file system, but nobody
has looked for an absence beside `rename(2)`.

## Fix

First run the same `lstat` probe beside `rename(2)`. If the path is never absent there, the choice is a design call:

1. Replace with `rename(2)`, and copy the old file's permissions and other metadata by hand. `FileReplacement` promises
   to keep them, so a missed attribute would be a new bug.
2. Keep `replaceItemAt`, and say in its doc that a reader may briefly find nothing.
