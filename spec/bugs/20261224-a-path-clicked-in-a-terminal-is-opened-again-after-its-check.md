# A path clicked in a terminal is opened again after its check

**Status:** open
**Observed:** 2026-12-24
**Purpose:** a Command-click opens exactly the target uniterm showed, and a path that leads elsewhere opens nothing, per
`spec/proposals/UTERM-015-cross-applet-file-opening.md:433` and `:834`.
**Reach:** a user who Command-clicks a folder printed by a local program that is racing to swap a link into its place,
such as one that may write only inside its own folder. Traced, with the swap probed by a stand-in applet. Not observed
in use.
**Estimate:** medium to large; one open design decision: is the clicked folder case a bug at all? Files are by design.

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

Viewers' reads now take turns for each drive. That changes where a read runs, and not which file an open reads, so
nothing below changed with it.

What is left:

- The viewer then follows the path, as it does for any file. The text and map viewers compare the path with the file they
  read once their watch is on, see another file there, and load it again. After a swap, a link's target can so still end
  up on screen, after the checked file. This is traced through the code, not run.
- The data and image viewers keep showing the checked file, and say that it was replaced. A later reload, restore, or
  step reads by the path.
- A clicked folder is checked the same way, then listed by the File Explorer, or started in by a terminal, by its path. A
  link that takes the folder's place between the two leads to another folder.

## Design Call

The user decided on 2026-12-27 that a tab opened by a click follows its path like any other tab, with no rule of its own
for a click or a link. That is what the text and map viewers do now. UTERM-090 brings the data and image viewers in line.

A clicked folder still needs a call of its own: the File Explorer and the terminal take a path, not an open folder.

## Triage 2026-12-28

"Observed", "Cause", and "Repro" above describe older code. `check(_:)` is gone. A clicked path is now looked at by
`HelperFileLooker.shown`, and the viewer's first read uses the file that look opened.

Run in the VM with temporary probes, since removed:

- A clicked PDF, replaced by a link to another PDF before the viewer was made, ended up showing the link's target. The
  probe sampled after the open returned, so it did not see the checked file first.
- A clicked folder, replaced by a link to another folder, was handed to a stand-in folder applet by its path. That path
  listed the other folder.
- `testAClickedPathIsReadFromTheFileThatWasChecked`, `testTheDataViewerReadsTheCheckedFile`, and
  `testTheTextViewerFollowsAFileThatReplacedTheCheckedOne` passed.

Traced, not run: the real terminal and File Explorer go to the folder by its path and follow a link there.

### Is it a bug?

Files: no. The first read is from the checked file. Following the path afterwards is what UTERM-090 records under
"Every viewer follows its file in the same way", as the user's decision of 2026-12-27. It names a path clicked in a
terminal and a path with a link on the way. `CheckedFileViewerTests.swift:181` asserts it for the text viewer.

Folders: not settled.

- For a bug: the comment at `Applet.swift:212` says the host "opens what that check opened". A folder is opened again by
  its path. The "As built" notes of UTERM-089 M6 record that gap.
- Against: the program that swaps the folder already runs as the user. It gains no access and sees nothing. It could put
  what it likes in the folder it printed instead. The File Explorer follows its path after the first listing anyway.
- The harm left is that a new shell, which is what a clicked folder opens by default, can start in another folder than
  the name the user clicked. It needs a program to swap the folder between the check and the shell's start.

### Open decision

Is the folder case a bug at all?

1. Keep the behavior and close as by design. Reword the comments at `Applet.swift:212` and `HelperFileLooker.swift:15`
   to say that a folder is opened by its path. This withdraws that promise for folders. Recommended: the program gains
   nothing, and a clicked tab follows its path like any other.
2. Hold the first use to the checked folder's identity. The File Explorer's listing already takes an expected folder.
   The terminal hands libghostty a path, so it could only compare the shell's folder after the start. This is the
   complete option.
3. Check again just before the pane is made. The gap gets shorter and stays.

## Triage 2026-12-30

Traced against the current code, with no new run. A folder still goes to its applet by path:
`RoutedOpener+Wait.swift:203` hands a folder on without the checked folder. The commits since 2026-12-28 do not change
that. UTERM-089 records the gap at line 748 and says this bug stays open, so no contract makes it by design. No decision
by the user about folders is recorded.

The ranking differs from the recommendation under "Open decision". Option 2 is the only one that keeps what
`Applet.swift:212` promises, or detects that it was not kept. Option 1 withdraws the promise for folders. So option 2
ranks first, then option 3, then option 1. Option 2's limit is that a terminal's shell has already started when its
folder can be compared.
