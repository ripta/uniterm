# A restored terminal tab gains one more "Last login" line at each relaunch

**Status:** fixed 2026-12-29
**Fixed:** 2026-12-29
**Observed:** 2026-12-23
**Estimate:** medium; no open design decisions. The user chose: the tab comes back with its earlier output already
there, and the new session's own lines follow it. Hiding the message of the day was ruled out.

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

## Fix, 2026-12-29

A restored tab's saved output is now on the terminal before anything the new session writes. So `login`'s "Last
login" line and the message of the day come below the earlier output, in order, and each relaunch adds its line at the
bottom of the history.

- `ThirdParty/ghostty-patches/015-replay-text.patch` adds `replay_text` to the surface config. libghostty copies it,
  and its read thread feeds it to the terminal before it reads the child's first byte.
- `GhosttyTerminalEngine.makeSession` hands the composed text over with the surface. `ScrollbackReplay.compose` ends
  each line with a return and a line feed, since the text no longer goes through a pty.
- The launcher scripts and the replay files are gone, with their code in `ScrollbackReplay.swift`. The shell starts
  the way it does in a new tab. An engine removes the `replay` folder an earlier build left in the config folder.
- The new session's login lines belong to no command. They are listed as a stretch with no prompt and no result, as
  rows after a replay already were for a shell with no marks.

Checked in the test VM: `testAReplayShowsAboveTheNewSessionsOwnLinesAndKeepsShellIntegration` failed on the old code
with "Last login" on the first row, and passes. All 544 tests of the terminal applet and terminal surface test
targets, `make test-ghostty-patches`, and `TerminalUITests`, `TabsUITests`, and `CommandMarksUITests` passed.
`make ghostty-offline-check` was not run.

Not done: saved output is still plain text. Ghostty's source has a `src/terminal/snapshot` module that encodes a whole
terminal, colors included. The library uniterm embeds does not expose it. Using it would change the saved format and
is a design of its own.
