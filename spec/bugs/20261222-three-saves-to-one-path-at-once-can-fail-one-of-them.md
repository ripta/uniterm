# A save can fail with "no such file" when several saves replace one path at the same moment

**Status:** fixed 2026-12-28
**Fixed:** 2026-12-28
**Estimate:** small; no open design decisions. Key the per-file lock without reading the entry's own name through
`resolvingSymlinksInPath`. See "Triage on 2026-12-28", which replaces "Cause" and "Fix" below.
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

## Triage on 2026-12-28

Still a bug, in a narrower form. Run in the UI test VM on macOS 26.6.2 (25G83) with a temporary package test, since
removed.

"Ask again when a file changes while a save waits for an answer" added `TargetLocks`. Writes of one uniterm process to
one file now take turns around `replaceItemAt`. The lock can still be missed. `TargetLocks.target(of:)`
(`Packages/UnitermKit/Sources/AtomicFile/TargetLocks.swift`, lines 64 to 75) takes the entry name from
`url.resolvingSymlinksInPath()`, and computes it before the lock is held. While `replaceItemAt` swaps a file onto
`target.png`, that call can return the staging name, `.uniterm-<UUID>`. The writer then takes a different lock and
replaces beside the writer that holds the real one.

| Probe | Result |
|---|---|
| 200,000 calls of `resolvingSymlinksInPath` beside a loop of `replaceItemAt` | 7 wrong names |
| The same beside a loop of `rename(2)` | 0 wrong names |
| 8 writers, 320,000 saves through `FileReplacement`, two runs | path absent 2 times and 1 time; 11 and 8 saves failed with `TargetChanged` |
| 8 writers, 160,000 saves, one outer lock around each whole save | path never absent, no failure |
| 1 writer, 160,000 saves | path never absent, no failure |
| 8 writers, 320,000 direct `replaceItemAt` calls, no lock | path absent 51 times; 6 saves failed with Cocoa 260 or 4 |
| 2 and 3 writers expecting the same old bytes, 60,000 rounds each | never two winners |

Each writer in the 8-writer rows expected the bytes that every writer wrote, so no save had a true reason to fail. The
8-writer probe also logged the lock names, and saw staging names among them.

Cocoa 260 itself was not seen through `FileReplacement`. It needs more overlap than these runs produced. Two winners
among writers that expected the same file were not seen either. The missed lock allows both. The flaking test now
saves to a new path, which takes the exclusive rename and never calls `replaceItemAt`.

### Estimate

Small. One design choice, which is settled:

- Take the entry name from the URL itself, and follow it only when `lstat` says it is a link, by reading the link.
  The folder's identity already comes from `stat`, which follows links. This keeps the documented rule that writes of
  one process take turns, and changes nothing a caller sees. Not tested.
- Replacing `replaceItemAt` with `rename(2)` is not needed for that rule. It would mean copying the old file's metadata
  by hand, which puts the "keeps its permissions and other metadata" rule at risk. Other programs take no turn by the
  type's documented contract.

Files: `TargetLocks.swift` and a test in `Packages/UnitermKit/Tests/AtomicFileTests`. The entry for this test in
`spec/flaky-tests.md` then needs its status updated.

Regression test: replace one file over and over with `replaceItemAt` on a second thread, compute the lock's key many
times, and require one key throughout. `target(of:)` needs to be internal for it. The race is in the kernel's timing,
so the unfixed code fails it with high probability and not with certainty. The fixed code cannot fail it.

Check with `FileReplacementTests` and `KeptCopiesTests`. No UI test checks this behavior.

## Fix note

The lock's key now takes the entry name from the URL itself, and follows a link only when `lstat` says it is one, by
reading the link. It no longer calls `resolvingSymlinksInPath`, which could answer with the staged file's name while
the file was being swapped. So writes of one uniterm process to one file take turns again. A link to a file that is
not there yet now shares that file's lock too. `replaceItemAt` stays.

Files: `Packages/UnitermKit/Sources/AtomicFile/TargetLocks.swift` and
`Packages/UnitermKit/Tests/AtomicFileTests/TargetLocksTests.swift`.

Two uniterm processes, or another program, can still make the path briefly absent for each other.

A reader in the same process can also still find it absent for a moment. With the fix, a temporary probe saw one key
and never two writes inside the lock. A thread that only ran `lstat` on the path still found nothing there 5 times in
44 million looks beside 8 writers, over 116,218 saves. Beside 1 writer and 7 more threads running `lstat`, it did so 2
times in 16 million looks, over 44,984 saves. No save failed. So the expectation that the path always names a whole file
is not met by this fix. What `replaceItemAt` does inside to cause this was not traced.
