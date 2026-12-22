# A save can fail with "no such file" when several saves replace one path at the same moment

**Status:** open
**Validation:** reproduced outside the repo, with a scratch program that races the same Foundation calls in the UI test
VM on macOS 26.6.2 (25G83). The package test itself failed once and was not made to fail again.
**Observed:** 2026-12-22, in a full package run in the UI test VM

## Observed

`FileReplacementTests.testTwoSavesToOnePathEachReportTheirOwnResult` failed once, at round 6, with Cocoa error 260, no
such file, on `race-6.png`. Three reruns of the class alone passed.

A save to a path that already holds a file can report a failure while other saves to the same path run. The file is
never lost: it holds one of the concurrent saves whole, and no staging file is left. The save that failed tells the
user "Any earlier file of that name is unchanged", which is false here, since another save did replace the file.

With only two saves at once, no save fails, but the path is absent for a moment to anything that reads it.

## Cause

`FileReplacement` in `Packages/UnitermKit/Sources/AtomicFile/FileReplacement.swift` calls
`FileManager.replaceItemAt` (line 61) when the destination exists. On macOS 26.6.2, overlapping `replaceItemAt` calls
on one destination leave the path absent for a moment. A further call that reads the destination in that gap gets
ENOENT and throws Cocoa error 260. The error carries `NSFileOriginalItemLocationKey` and `NSFileNewItemLocationKey`,
which only that call sets.

The doc comment on the type (lines 19 to 21) says two writes to one path each succeed and both report a write. The code
does not keep that on this macOS.

"Make a close, a quit, and a discard wait for a map save under way" changed this file the same day, and did not cause
this. It added a check before the replace that always passes on this path, and the lines from the existence check
through the replace are unchanged. The scratch program has no such check and fails the same way.

What Foundation does inside `replaceItemAt` to make the path absent was not traced. Whether CI's macOS behaves the same
is not known. On macOS 27.0 the scratch program saw no failure in 62,000 rounds and never saw the path absent.

## Repro

The scratch sources are not in the repo. They race the calls `FileReplacement` makes, in the VM:

| Scenario on macOS 26.6.2 | Result |
|---|---|
| 8 writers to a new path, 120,000 rounds | 5 failed rounds, all Cocoa 260 from the replace |
| 3 writers, 100,000 rounds | 0 failures |
| 2 writers, 20,000 rounds | 0 failures |
| 1 replacer and a thread that only reads the path's status, 30,000 replaces | the path was never absent |
| 2 replacers and that thread, 300,000 replaces | the path was absent 2 times, with no failure |
| 8 replacers and that thread, 320,000 replaces | the path was absent 75 times, with 7 failures of Cocoa 260 and 3 of Cocoa 4 |

Expected: every save reports a write, and the path always names a whole file. The 8-writer rate is about 1 failed
round in 24,000 on an idle VM, so about 1 failure in 600 runs of the 40-round test.

## Fix

One design call: how a replace stays atomic for every reader and every other writer.

- Stop using `replaceItemAt`. Copy the old file's metadata onto the staging file, then `rename(2)` it over the
  destination. The swap is atomic, so the path is never absent, and it holds across processes. Not tested, including
  which metadata it keeps. The agent that diagnosed this recommends it.
- Serialize writes to one path inside `FileReplacement`. This covers saves from one uniterm process. A save from
  another process to the same path still races.
- Narrow the doc comment and the test to what the code does. This withdraws the contract and leaves the behavior as it
  is.

A retry on error 260, or fewer writers in the test, would hide the failure.

The callers that can overlap on one path are the screenshot save, the browser's Save Tabs As, the map save, and the
canvas export. A failure needs three or more saves to one existing path within microseconds. Which caller can issue
that was not traced. A script or a controller program is the likely source.

## Workarounds

Save again. The file on disk is whole either way.
