# Opening files on a dead mount can park every shared thread

**Status:** open
**Observed:** 2026-12-24

## Observed

Confirmed by reading the code, not reproduced. To find the applet for a file, uniterm reads the file's kind and type
from disk. `decisions` and `inspection` in `Packages/UnitermKit/Sources/FileRouting/FileRouter.swift` do that on Swift's
shared pool, which has about one thread for each core. On a mount that stopped answering, each open parks one thread,
and nothing limits or ends the calls.

- **No limit:** an open from the File Explorer, a clicked path in a pane, a drop, File > Open, and Open With.
- **At most one thread:** opens from Launch Services and from `uniterm open`, which share one queue.
- **Less exposed:** a program's `open-file` skips the first read, but still resolves links and looks up the type.

With every thread parked, viewer loads, table sessions, image and PDF decoding, scoped opens, and any further routing
stop in every pane. The main thread goes on, and so do explorer listings and drag checks. ADR-07 says that one part's
failure never ends another part.

The File Explorer makes this easier to reach, since its rows stay on screen after the mount stops answering.

## Repro

Not run. Mount an NFS share, show a folder of it in the explorer, and stop the server. Press Return on a file about as
many times as the machine has cores. Then open a local image. Expected: the image shows.

## Fix

Do the disk work of those two entry points on a queue of their own, with a fixed number in flight, as
`FileExplorerApplet/FolderLister.swift` does. With every place taken, refuse the open with a message. One change there
covers every way in.

## Fixed So Far

Still open. UTERM-089 moves the look that picks a file's applet into a lookup helper for each drive, for every way in:
the File Explorer, a drop on a window or a viewer's pane, File > Open, Open With, a viewer's Open button, Launch
Services, `uniterm open`, a path clicked in a terminal, a saved tab file, and a program's `open-file`. A scoped path of
a program or a driver is walked there too. Opens stuck on a dead drive no longer delay a file of another drive.
`StuckOpenTests` and `ScopedLookupOpenTests` cover that with more stuck opens than there are shared threads. The router
reads nothing from disk itself.

Still open:

- A viewer's first read of a file it was routed or handed in its pane is from the file the helper opened, but the read
  itself can still block on a dead drive, on the thread it used before. UTERM-089 M9 gives viewers' reads turns for each
  drive.
- Two looks at the path still run from uniterm before that read, on Swift's shared threads. Every viewer resolves the
  path first. The data and image viewers then compare it with the file they were handed, through `FileIdentity.at`, to
  say that it was replaced. Moving that comparison alone would free no thread, since the resolver runs before it and the
  read after it on the same one. Both go with the viewers' reads, in M9.
- A tab file's read runs on a queue of its drive's own, and a call stuck there holds that one thread. M9 gives it a
  turn with the other reads.
- A text, data, or map file that was let go is looked at again before its tab waits its turn to read. A file past the
  limit of 64 held files is looked at once more at its turn, so a drive that stops answering between those two looks
  holds that turn.
- A viewer's later reads, its watches, and its restore still go by path from uniterm. So does the look for a new image
  folder and a saved bookmark. UTERM-089 M8 and M9 cover these.
- One walk in `ScopedOpen` still runs from uniterm. It opens the members of a folder that a program's open showed in the
  image viewer. UTERM-089 M9 covers that read.
- The image viewer opens a file's parent folder with the same walk, to list its images, under a read scope. UTERM-089 M8
  covers viewers' folder listings.
- `ImageFolderGrant` reads the images of a controller's input folder with that walk, on Swift's shared threads. UTERM-089
  M9 is the nearest milestone. Neither its checks nor M8's name this read.
