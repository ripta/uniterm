# About a hundred viewer tabs can use up the open file limit

**Status:** open
**Observed:** 2026-12-25
**Validation:** not confirmed by a run. The counts come from reading the code

## Observed

A process that launchd starts gets a soft limit of 256 open files by default, and no code in uniterm raises it. Image
tabs keep files open in uniterm for as long as the tab is open. Text and map tabs keep theirs in the lookup helpers,
each of which is a process with a limit of its own. About 100 to 125 image tabs reach uniterm's limit, with the
terminals and helpers that also need descriptors. What fails first past the limit was not tried. A new
terminal, a new watch, and a file that opens all need a descriptor.

## Cause

Each open tab holds these descriptors:

| Viewer | Held in uniterm for each tab | Held in a lookup helper for each tab |
|---|---|---|
| Text | 0 | 2, for the file and its folder. Each link on the path adds as much for its own name |
| Map | 0 | 2, as for text |
| Image | 2, for the image that shows and its parent folder | 0 |
| Data | 0 | 0 |

The counts for text and map tabs are since UTERM-089 M8, and come from reading the code.

## Repro

Not run. Open 150 Markdown files as tabs, then open a new terminal pane. Expected: it opens, and each tab still notices
a change of its file. Read the limit and the count in the running app first, since neither was measured there.

## Fix

This needs a design call:

- **Raise the soft limit at launch.** uniterm's shells and other child processes inherit the raised limit, unless
  uniterm sets it back for each one.
- **Hold fewer descriptors.** One watch on a folder could serve every tab of that folder. A hidden tab could give up its
  watch, and check its file when it is shown.
- **Move the watches out.** Done for text and map tabs by UTERM-089 M8. Many tabs on one drive can still reach that
  helper's own limit. Image tabs stay as they were until M8's last part.
