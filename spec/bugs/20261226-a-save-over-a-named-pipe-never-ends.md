# A save over a named pipe never ends

**Status:** fixed
**Observed:** 2026-12-26
**Validation:** reproduced by tests run on the unfixed code. See "Fixed". Not run in the app

## Observed

A map is open with unsaved pins, and its file is replaced by a named pipe (FIFO) of the same name. A write that expects
the bytes the map last read then never returns. It holds the turn for that file, so every later save to the same path
waits behind it. Nothing at the path is replaced or lost.

## Cause

`FileReplacement.holds` opens the target for reading, to compare its bytes. Opening a named pipe waits until a program
opens it for writing. The wait happens inside `TargetLocks.holding`.

## Repro

Make a FIFO with `mkfifo`, then call `FileReplacement.writeSynchronously(_:to:over:)` on it with `.bytes`. Expected: it
fails and leaves the pipe. Actual: it does not return.

Whether a map's Save reaches this was not tried. Save reads the file before it writes, and that read may stop on the
pipe first.

## Fix

Open the target with `O_NONBLOCK`, and treat anything that is not a regular file as not holding the bytes. The write
then fails with `TargetChanged`. Check the map's own read of its file before a save for the same wait.

## Fixed

`FileReplacement` opens the target with `O_NONBLOCK`, and reads it only when it is a regular file. A pipe holds no
expected bytes, so the write fails with `TargetChanged`. A save that had seen the pipe as a file it could not read
fails instead with words that name no change, so nothing asks about it again. The map's own read of its file before a
save did not wait: `Data(contentsOf:)` gives an error for a pipe at once.

`FileReplacementTests` has both cases. On the unfixed code, the write over expected bytes did not return. The write
over a pipe seen as unreadable returned an error that said the file did not exist.
