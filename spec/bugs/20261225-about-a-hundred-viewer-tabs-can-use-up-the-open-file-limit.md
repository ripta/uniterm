# About a hundred viewer tabs can use up the open file limit

**Status:** open
**Observed:** 2026-12-25
**Validation:** not confirmed by a run. The counts come from reading the code

## Observed

A process that launchd starts gets a soft limit of 256 open files by default, and no code in uniterm raises it. Text,
map, and image tabs each keep files open for as long as the tab is open. About 100 to 125 such tabs reach the limit,
with the terminals and helpers that also need descriptors. What fails first past the limit was not tried. A new
terminal, a new watch, and a file that opens all need a descriptor.

## Cause

Each open tab holds these descriptors:

| Viewer | Held for each tab |
|---|---|
| Text | 2, for a watch on the file and one on its folder. A link into another folder adds one |
| Map | 2, as for text |
| Image | 2, for the image that shows and its parent folder |
| Data | 0 |

## Repro

Not run. Open 150 Markdown files as tabs, then open a new terminal pane. Expected: it opens, and each tab still notices
a change of its file. Read the limit and the count in the running app first, since neither was measured there.

## Fix

This needs a design call:

- **Raise the soft limit at launch.** uniterm's shells and other child processes inherit the raised limit, unless
  uniterm sets it back for each one.
- **Hold fewer descriptors.** One watch on a folder could serve every tab of that folder. A hidden tab could give up its
  watch, and check its file when it is shown.
- **Move the watches out.** UTERM-089 M8 moves the viewers' watches into the lookup helpers. Each helper then has a
  limit of its own, which many tabs on one drive could still reach. Look at this bug again after that.
