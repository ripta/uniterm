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
