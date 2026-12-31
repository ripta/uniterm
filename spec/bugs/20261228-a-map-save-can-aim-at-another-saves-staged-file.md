# A map save can aim at another save's staged file

**Status:** fixed 2026-12-30
**Purpose:** A map's Save writes the open file, or the file its link names, per
`spec/proposals/UTERM-016-map-pin-editing.md:57` ("Save writes the open file"), the doc comment at
`Packages/UnitermKit/Sources/MapViewerApplet/MapDiskRead.swift:10`, and `testSaveThroughASymlinkKeepsTheLink` at
`Packages/UnitermKit/Tests/MapViewerAppletTests/MapPinEditingTests.swift:1306`.
**Reach:** a person who presses Cmd-S on an edited map while another save is replacing the same file through
`replaceItemAt`, such as a save of that file from another map tab. The window is very narrow: the one recorded rate is 7
wrong names in 200,000 back-to-back calls.
**Estimate:** medium; no open design decisions. See "Triage 2026-12-30".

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

## Triage 2026-12-30

Still a bug by trace. The map's own path was not reproduced.

Both call sites still use `resolvingSymlinksInPath`, at `MapDiskRead.swift:36` and `MapViewerApplet.swift:2344`. The
wrong answer itself was measured in the VM on macOS 26.6.2, in
[Three saves to one path](20261222-three-saves-to-one-path-at-once-can-fail-one-of-them.md), lines 88-91. A script on
the host, on macOS 27, got no wrong name in 1,000,000 calls beside a loop of `replaceItemAt`.

By the code, the save writes over `.bytes` it read (`MapViewerApplet.swift:2227-2228`), so a staged name that is gone by
then fails the comparison and the save reads again. After a `.missing` or `.unreadable` read, `unreadTarget` can hand
back a staged name that is gone, with `.nothing` expected. The map then says the file is no longer on disk, and Save
would create the hidden name and report success.

### Fix shape

- Make the link following of `TargetLocks.followingLinks` one public function of `AtomicFile`, and use it in
  `TargetLocks`, `MapDiskRead.swift`, and `unreadTarget`.
- The map still needs the links of the folders resolved, as today: the write's wait banner names a drive from the
  written path. Resolve the folder of the followed path, which no file swap touches, and keep the last name.
- Regression test in `Packages/UnitermKit/Tests/MapViewerAppletTests/MapDiskReadTests.swift`. The race is in the
  kernel's timing, so the unfixed code can pass it.

### A link to a missing name

One behavior changes beside the race. `resolvingSymlinksInPath` leaves a link to a missing name as the link, checked on
the host. By the code, a map opened through a link whose file was then removed asks about a changed file on Save, and
Overwrite fails with "doesn't exist". Following the link, the map asks as for any removed file, and Save creates the file
the link names. That is what "Expected" says, what a removed plain file gets, and nothing is written before the answer.
The prompt's words stay as they are (`MapViewerApplet.swift:3519-3521`).

[Saving over a link](20261224-saving-over-a-link-fails-as-if-the-file-were-missing.md) leaves open whether a link to a
missing name creates that file, for a save through a save panel. This fix does not change `FileReplacement`'s write and
settles none of that file's calls. Its line "A map saved again to its own file is not affected" does not hold for this
case.

### Recorded decisions

No ADR and no user answer covers how a map's save finds its file.

- `spec/proposals/UTERM-089-folder-and-file-lookups-run-in-a-helper-uniterm-can-end.md:1867-1869`, a run best guess:
  "A save writes where the path's links lead, as before."
- `spec/proposals/UTERM-016-map-pin-editing.md:279-282`, a review fix: "a save replaced a symlink with a plain file".
- `MapDiskReadTests.swift:417` and `MapPinEditingTests.swift:1306` assert that a link is followed. No test covers a
  link to a missing name.

## Fixed 2026-12-30

A map's save now finds its file by reading links, and never asks the system for the file's own name.
`AtomicFile.followingLinks`, in the new `AtomicFile/LinkFollowing.swift`, is shared with `TargetLocks.swift`.
`MapOnDisk.writtenURL(for:)` in `MapDiskRead.swift` follows the links, resolves only the folder's, and is used by the
read and by `unreadTarget` in `MapViewerApplet.swift`.

A map opened through a link whose file was removed now asks as for any removed file, and Save creates the file the link
names and keeps the link. The regression test is
`PinEditReviewTests.testSaveThroughALinkToARemovedFileCreatesTheFile`. The race itself has no test on the map's path.

The file's name now keeps the letter case that the path or the link gave it. A path typed as `pINS.geojson` for
`Pins.geojson` can show the typed case in a save's messages. The file keeps its name on disk when saved: `replaceItemAt`
under another case left the name as it was, checked on the host.
