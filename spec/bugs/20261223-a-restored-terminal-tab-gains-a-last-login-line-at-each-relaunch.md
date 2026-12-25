# A restored terminal tab gains one more "Last login" line at each relaunch

**Status:** open
**Validation:** seen once, in review screenshots of a restored tab in the UI test VM. A second relaunch was not run, so
"one more each time" is read from the code.
**Observed:** 2026-12-23

## Observed

A terminal tab restored after a relaunch shows two "Last login" lines at its top. The newer one is above the older one,
so the lines read out of order. Each further relaunch should add one more.

## Cause

`login` prints its line when the tab's session starts, before the launcher runs. The launcher then prints the tab's saved
text, and that text already holds the "Last login" line of the session before. The launcher and the way it is started
are older than the command marks, which only added marks inside the replayed text.

## Repro

1. Open a terminal tab and run a command.
2. Quit uniterm and start it again.

Expected: the tab's earlier text, with at most one "Last login" line. Actual: two, the new one first.

## Fix

One design call: which line a restored tab shows.

- Keep the saved text as it was, and do not show the new session's line.
- Show the new line below the saved text, where it reads in order.
- Drop the old line from the saved text, and keep the new one.
