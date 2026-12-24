# A map save can replace a file changed after it was checked

**Status:** open
**Observed:** 2026-12-24
**Validation:** traced through the code, not run.

## Observed

A map save reads the file on disk and asks before it replaces a change made by another program. A second change made
while that question is open is replaced with no word. So is a change made between the read and the write. The other
program's work is lost.

A save to a new name has the same gap. When a file appears at that name after the save panel closed, it is replaced
without a question. Screenshots, canvas exports, and saved tab lists use the same writer, so they share this part.

## Cause

- `performSave` in `Packages/UnitermKit/Sources/MapViewerApplet/MapViewerApplet.swift:1723` compares the file with
  the last saved bytes once. After the answer at line 1739 it calls `write` with no second look. The question has no time
  limit.
- `writeSynchronously` in `Packages/UnitermKit/Sources/AtomicFile/FileReplacement.swift:60` replaces whatever file is
  at the path. When its move to a free name fails because a file has appeared, it replaces that file.

## Repro

Open a map, add a pin, and change the file from a shell. Press Save. While uniterm asks, change the file again. Choose
Overwrite. Expected: uniterm asks again, since the file is not the one it asked about. Actual, by the trace: the second
change is gone.

## Fix

- Keep the bytes the question was about. Read the file again in the check that runs just before the replacement, and
  decline when they differ. Then ask again.
- Give the writer a mode for a name that was free, which moves the file in only when nothing is there, with
  `RENAME_EXCL`. When a file has appeared, ask.

A change made during the replacement call itself stays possible, since the system has no call that compares and replaces.

No design call for the map. What a screenshot or an export says when a file has appeared follows the save panel's own
question.
