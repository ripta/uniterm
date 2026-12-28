# Opening files on a dead mount can park every shared thread

**Status:** fixed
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

## Fixed

UTERM-089 moves the look that picks a file's applet into a lookup helper for each drive, for every way in: the File
Explorer, a drop on a window or a viewer's pane, File > Open, Open With, a viewer's Open button, Launch Services,
`uniterm open`, a path clicked in a terminal, a saved tab file, and a program's `open-file`. A scoped path of a program
or a driver is walked there too. The router reads nothing from disk itself.

Viewers' reads of file contents then take turns for each drive: 4 places, on the drive's own threads. That covers
saved tab files and the images of a program's run folder and of a controller's input folder. The looks by path that
viewers made before and after a read are gone or run in the helper.

`StuckOpenTests` and `ScopedLookupOpenTests` cover more stuck opens than there are shared threads. In a test VM with a
frozen NFS server and a frozen SMB server, a sample showed only the drive's threads in a call on the share. Files of
the startup disk opened at once. See the M9 part of
[the report](../reports/20261224-uterm-089-m1-m9-lookup-helper.md).

Not part of this bug, and still open: [reading a driver's package on a dead
drive](20261227-reading-a-driver-package-on-a-dead-drive-holds-a-shared-thread.md) holds a shared thread.
