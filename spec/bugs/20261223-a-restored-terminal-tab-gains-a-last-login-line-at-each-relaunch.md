# A restored terminal tab gains one more "Last login" line at each relaunch

**Status:** open
**Observed:** 2026-12-23
**Estimate:** small to medium, by the option chosen. Open decisions: is this a bug at all, and if so, which lines a
restored tab shows.

## Observed

A terminal tab restored after a relaunch shows two "Last login" lines at its top. The newer one is above the older one,
so the lines read out of order. Each further relaunch adds one more.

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

## Verified on 2026-12-28

Run: a temporary package test in the UI test VM, since removed. It started a real zsh session, ran one command, and
then restored its saved scrollback three times. The top of the fourth session read:

```text
Last login: Tue Dec 29 06:56:41 on ttys000
Last login: Tue Dec 29 06:56:40 on ttys000
Last login: Tue Dec 29 06:56:38 on ttys000
Last login: Tue Dec 29 06:56:10 on console
```

Each restore added one line, and the newest was on top. The test drove the terminal engine, not an app relaunch.
Reopening a closed tab goes through the same replay, so it should add a line too. That is read from the code.

## Is it a bug?

No contract was found that it breaks. [UTERM-001](../proposals/UTERM-001-foundation.md) records the user's change of
2026-11-26: the launch "shows the text above the tab's first prompt". The code does that. The old lines are part of
the saved text. Nothing says whether the new session's own line shows, or where.

The harm is cosmetic. No text is lost. `clear` or the 1 MiB limit on saved text removes the lines in time. A new
login session printing a "Last login" line is normal. What can mislead is the order, with the newest time above the
older history.

## Options

- Keep it as it is.
- Keep the saved text, and hide the new session's line in a restored tab.
- Show the new line below the saved text, where it reads in order.
- Drop old "Last login" lines from the saved text. A match by text could also drop a program's own output.

`login` prints the line before the launcher runs, and libghostty starts `login`. So hiding or moving the line may
need a Ghostty patch. The launcher erasing the screen before it prints might also work, and might erase a message of
the day with it. Neither was tried.
