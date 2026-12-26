# A save over a named pipe never ends

**Status:** open
**Observed:** 2026-12-26
**Validation:** reproduced in `FileReplacement` with a temporary test. Not run in the app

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
