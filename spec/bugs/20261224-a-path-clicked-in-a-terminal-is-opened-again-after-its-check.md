# A path clicked in a terminal is opened again after its check

**Status:** open
**Observed:** 2026-12-24
**Validation:** traced through the code, not run.

## Observed

A Command-click on a path first checks that the path names the file it shows, with no link to another file. The viewer
then opens the path again. A program that swaps in a link between the two makes another file open under the path the user
clicked. The file is only shown to the user, and nothing runs or changes.

## Cause

`check(_:)` in `Packages/UnitermKit/Sources/TerminalApplet/TerminalLinks.swift:225` opens the file, compares it, and
closes it. `openLink` in `TerminalApplet.swift:2013` beside it then hands the host a URL made from the path. The router
looks at that path again to choose a viewer, and may wait for the user. The viewer opens the path last.

## Repro

Not run. Print a path from a program that replaces the file with a link to another file just after the check. Command-click
the path. Expected: the file that was checked opens, or nothing does. Actual, by the trace: the link's target opens.

## Fix

It needs a design call, since the open passes through the host:

1. Carry the checked file's identity, its device and file number, with the open. The viewer compares it with the file it
   opened, and refuses when they differ.
2. Hand the opened file itself to the viewer. No second open is left, and every applet's open contract changes.
3. Check again just before the viewer opens. The gap gets shorter and stays.
4. Keep the behavior.

## Fixed So Far

Still open. A clicked file is looked at by a lookup helper, which follows no link, and the viewer makes its first read
from the file that the helper opened. That is the second fix above, for that read.
`testAClickedPathIsReadFromTheFileThatWasChecked` in `StuckOpenTests` puts a link at the path after the check, and fails
when the viewer is handed the path alone.

What is left:

- The viewer then follows the path, as it does for any file. The text and map viewers compare the path with the file they
  read once their watch is on, see another file there, and load it again. After a swap, a link's target can so still end
  up on screen, after the checked file. This is traced through the code, not run.
- The data and image viewers keep showing the checked file, and say that it was replaced. A later reload, restore, or
  step reads by the path.
- A clicked folder is checked the same way, then listed by the File Explorer, or started in by a terminal, by its path. A
  link that takes the folder's place between the two leads to another folder.

## Design Call

Whether a clicked file should follow its path at all is for the user to decide. Nothing is built for it yet.

1. A tab opened by a click follows its path like any other tab. This is what happens now.
2. A tab opened by a click follows its path only while no link is on the way, and otherwise keeps what it read and says
   so.
3. A tab opened by a click never follows its path. It says when the path holds another file, and reads it only when the
   user asks.

A clicked folder needs a call of its own: the File Explorer and the terminal take a path, not an open folder.
