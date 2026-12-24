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
