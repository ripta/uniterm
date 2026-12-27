# A map save can replace a file changed after it was checked

**Status:** fixed
**Observed:** 2026-12-24
**Validation:** reproduced by tests run on the unfixed code. See "Fixed".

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

## Fixed

Every write through `FileReplacement` now says what it may replace: nothing, the bytes the caller read, or the file as
it was seen when the save panel closed. No caller can ask for whatever happens to be there. The writer compares once the
new file is complete, and looks at the target's size, identity, and times once more just before the replacement. Writes
of one uniterm process to one file take turns across those steps, so two tabs or panes cannot both replace it.

- A map Save reads the file, and writes over exactly those bytes. When the file holds something else by then, it reads
  again and asks about the new state, for as long as the file keeps changing. A removed file is asked about as removed,
  with no Revert.
- A map Save As that finds a file at its new name, or a change to the file the panel asked about, asks Save As, Cancel,
  or Replace.
- A tab or pane that closes while its write is refused says that the file was not saved.
- A screenshot, a canvas export, and a saved tab list say that nothing was replaced, and let the user save again.
- A new name is taken with an exclusive rename. ExFAT has none, so there the name is first claimed with an empty file
  that is created only while nothing is there.

What was run on the unfixed code:

- The map, screenshot, canvas, and tab list tests of the first four points were run on the code as it was before the
  fix, rewritten for the writer's old interface. That copy had no question about a new name, and left out the test of a
  stop between two questions. Seven of its eight map tests failed, as did the screenshot, canvas, and tab list tests of
  a file that appears. The tests of a save the panel had agreed to passed. The committed tests use the new interface
  and were not run on that code.
- The tests of two writes at once, of a change after the comparison, and of a refused save whose tab or pane closed
  were run on a first version of the fix that lacked those parts, and failed there.

What stays possible:

- Another program's change can be lost from the moment the comparison starts to read the file. The look just before
  the replacement catches a change made since then, unless the size, identity, and times do not show it. A change that
  lands after that look, or during the replacement call, is lost, since no system call compares and replaces.
- A file the panel asked about is compared by its identity, size, permissions, and times, not by its bytes. A write of
  the same size within one step of the volume's clock goes unseen. A change to its metadata alone counts as a change.
- A file that appears between the panel closing and the look that follows counts as agreed to.
- On a volume with no exclusive rename, what another program writes over the claim before the rename is overwritten.
  A crash between the claim and the rename leaves an empty file at the name, as does a failed rename whose cleanup
  fails.
