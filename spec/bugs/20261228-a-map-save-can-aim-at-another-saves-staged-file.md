# A map save can aim at another save's staged file

**Status:** open
**Validation:** traced through the code by a reader, not reproduced

## Observed

By the code, a map's save can pick a hidden `.uniterm-<UUID>` name as the file to write, when another save is swapping the
same file at that moment. In most cases the comparison before the write should refuse it, and the save tries again. A
write to the hidden name that is reported as saved was not ruled out.

## Cause

`MapOnDisk.init(_:at:)` in `Packages/UnitermKit/Sources/MapViewerApplet/MapDiskRead.swift` and `unreadTarget(at:)` in
`Packages/UnitermKit/Sources/MapViewerApplet/MapViewerApplet.swift` find the file with `resolvingSymlinksInPath`. While
`replaceItemAt` swaps a file, that call can answer with the staged file's name. It did so 7 times in 200,000 calls in the
UI test VM. The lock in `AtomicFile/TargetLocks.swift` had the same fault, and now follows links by reading them.

## Expected

A map save writes the file the user opened, or the file its link names, whatever else is saving.

## Fix

Follow links as `TargetLocks` does, from one shared place. The regression test loops `replaceItemAt` on a second thread
and requires one target, as `TargetLocksTests.testAFileBeingReplacedKeepsOneKey` does.
