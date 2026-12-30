# About a hundred viewer tabs can use up the open file limit

**Status:** not-reproducible
**Observed:** 2026-12-25

## Triage 2026-12-29

The premise is wrong. uniterm does not run with a limit of 256 open files. libghostty raises the soft limit when it
starts, and `UnitermMain.main` in `App/Main.swift` starts it before any window or tab exists. So "no code in uniterm
raises it" holds for uniterm's own source, but not for the running app. The behavior never existed. No change fixed it.

The code, at the pinned Ghostty commit:

- `GlobalState.init` in `src/global.zig` calls `ResourceLimits.init`, which calls `fixMaxFiles` in `src/os/file.zig`.
  It raises the soft limit as far as the system allows.
- `src/Command.zig` puts the old limit back in each terminal child before the program starts.

Measured with a temporary package test in the VM, since removed:

- The test set its soft limit to 256, then started libghostty through `TerminalEngineStart`, as the app does.
- The soft limit was then 524288, the test process's hard limit. It opened 600 files.
- A program in a terminal session then printed 256 for `ulimit -n`.

The test process had a finite hard limit. An app that launchd starts has an unlimited one, which takes a search in
`fixMaxFiles`. A Python copy of that search, run on the Mac from an unlimited hard limit, ended at 1048575 and opened
1000 files. The limit of the running app itself was not read. The most one process can open is also capped by
`kern.maxfilesperproc`, which is 92160 on this Mac.

The lookup helpers hold the text and map watches. uniterm starts them with `posix_spawn`, so by the code they inherit
the raised limit, and `LookupFileLimit.raise` then has nothing to raise. That was traced, not run.

Is it a bug? No. The strongest case for one is that only a dependency raises the limit, so a Ghostty bump could drop
it without notice. That is a risk and not a present failure. About 200 to 250 image tabs are far below the raised
limit.

The sections below are the original report. Its claim about uniterm's own limit is refuted.

## Observed

A process that launchd starts gets a soft limit of 256 open files by default, and no code in uniterm raises it. Image
tabs keep files open in uniterm for as long as the tab is open. Text and map tabs keep theirs in the lookup helpers,
each of which is a process with a limit of its own. About 200 to 250 image tabs would reach uniterm's limit, with
the terminals and helpers that also need descriptors. What fails first past the limit was not tried. A new
terminal, a new watch, and a file that opens all need a descriptor.

## Cause

Each open tab holds these descriptors:

| Viewer | Held in uniterm for each tab | Held in a lookup helper for each tab |
|---|---|---|
| Text | 0 | 2, for the file and its folder. Each link on the path adds as much for its own name |
| Map | 0 | 2, as for text |
| Image | At most 1, for the image that shows | 0 |
| Data | 0 | 0 |

The counts are since UTERM-089 M8. Those for text and map tabs come from reading the code.

The image count was measured on 2026-12-27 in a macOS 26.6.2 VM, with `lsof` on the running app and three tabs of one
pane, each on its own folder of PNG images. A tab that had just opened its folder held one descriptor, for the image
that showed, and none for the folder. After a step to a prefetched image, no tab held a descriptor under its folder.
Before that change a tab held two, one for the image and one for its folder, by the code. A tab could also keep the file
of an earlier image open, which a test found and the same change fixed. Image tabs so reach uniterm's limit at about
twice as many tabs as before, somewhere near 200 to 250 by the code. That was not run.

## Repro

Not run. Open 260 PNG files as image tabs, then open a new terminal pane. Expected: it opens, and each tab still shows
its image. Read the limit in the running app first, since it was not measured there.

## Fix

This needs a design call:

- **Raise the soft limit at launch.** uniterm's shells and other child processes inherit the raised limit, unless
  uniterm sets it back for each one.
- **Hold fewer descriptors.** One watch on a folder could serve every tab of that folder. A hidden tab could give up its
  watch, and check its file when it is shown.
- **Move the watches out.** Done for text and map tabs by UTERM-089 M8. Many tabs on one drive can still reach that
  helper's own limit. The lookup helpers raise their own soft limit to 10240. Image tabs now hold at most one in uniterm.
- **What is left.** Many image tabs can still reach uniterm's own limit, so this stays open for them.
