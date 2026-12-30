# A failed write of the replay file at a restore loses the tab's history at the next quit

**Status:** fixed 2026-12-29
**Fixed:** 2026-12-29
**Observed:** 2026-12-23
**Estimate:** medium; no open design decisions. The answer that loses nothing was taken for each.

## Observed

Not seen in the app. A package probe reproduced it on 2026-12-28. A restored terminal tab whose replay file cannot be
written starts without its earlier output. Its saved files are already gone from the scrollback folder by then. At the
next quit the tab saves only what the new session showed, so the earlier output is lost for good. The failure is only
logged, and the user is told nothing.

## Cause

The restore build removes a tab's saved files in the two `scrollbackStore?.remove(id)` calls in
`Packages/UnitermKit/Sources/TerminalApplet/TerminalApplet.swift`. The text then lives only in memory, as the tab's
pending replay. `prepareReplay` in `Packages/UnitermKit/Sources/TerminalSurface/GhosttyTerminalEngine.swift` returns
nil when the replay file or the launchers cannot be written. `makeSession` still succeeds. `startSession` then sets
`pendingReplay` to nil, and nothing else holds the text.

The replay file is `replay/replay-<UUID>.txt` in the terminal's config folder, not in the temporary folder. A full
disk or a `replay` folder that cannot be written reaches the failure. A config folder path that cannot be quoted
takes the same path, at every restore. That last case was traced only.

A reopened closed tab goes through the same `startSession`, so it drops its in-memory copy too. That was traced only.

The restore of command marks did not add this. It makes the replay file larger.

## Is it a bug?

Yes. The user loses terminal history that uniterm saved, and is not told.

- [UTERM-001](../proposals/UTERM-001-foundation.md), Decision Log 2026-12-23, records that "a replay not yet shown is
  saved again". This replay is never shown and is not saved again. The entry of 2026-11-26, recorded as the user's
  change, says the next launch shows the text above the tab's first prompt.
- The error handling standard says every error path gives user-visible feedback. This one only logs.
- The applet already keeps `pendingReplay` when `makeSession` throws, and saves it again at quit.

The case for intended: `prepareReplay`'s comment says the shell starts without the output, "since saved output is
never worth a tab that fails to open". `ScrollbackStore` says the text is on disk only between a quit and the launch
after it. Neither asks for the text to be thrown away. The first is about opening the tab, and keeping the text in
memory satisfies both. The failure is rare, which bounds the harm but does not remove it.

## Repro

A temporary package test restored a one-tab terminal with the saved text `EARLIER-OUTPUT`, on a real Ghostty engine in
the VM, then called `willQuit`. It was removed afterwards.

- With a normal config folder, the screen and the next saved text held `EARLIER-OUTPUT`.
- With a plain file in place of the `replay` folder, neither held it. The scrollback folder was empty after the start,
  and `pendingReplay` was nil. The quit saved only the new shell's login line and prompt.

Every restored tab starts its session at launch, so the user need not select the tab.

## Fix

Open design calls. None is made.

- Where the undelivered text is kept. In memory, with the next quit saving it again, or in the saved files until the
  replay is written. Keeping the files is not enough by itself. The next quit names a new file for the new session's
  text, so the old files would be orphaned and swept.
- What the next quit saves. The session has its own new output by then. The choices are the old text followed by the
  new output, the old text alone, or the new output alone as today. Joining them loses nothing. It has to shift the new
  commands' mark offsets and keep within the saved text's size limit.
- What the user is told, and whether there is a way to try again. A notice is new user-visible text.

## Fix, 2026-12-29

A session that starts without the tab's earlier output now hands the output back, and the tab keeps it.

- `GhosttyTerminalEngine.makeSession` sets the session's new `undeliveredReplay` when the replay file or the
  launchers could not be written, or the folder's path cannot be quoted.
- `TerminalApplet.startSession` keeps that text as the tab's `pendingReplay`, and warns once on the status bar: "A
  terminal tab's earlier output could not be shown. It is kept for the next launch."
- A quit, and a tab close, save the earlier output followed by the session's own, through the new
  `TerminalScrollback.followed(by:)`. It moves the later commands' marks past the earlier text. The size limit is the
  one the next launch already applies.
- The tab's next session is given the text again. A reopened closed tab goes through the same code.

Tests: `testAReplayTheSessionCouldNotShowIsSavedAgainAheadOfTheNewOutput` failed before the applet change, with only
the new output saved and no warning. `testOutputFollowedByLaterOutputMovesTheLaterMarks` covers the join.
`testAReplayThatCannotBeWrittenIsHandedBackAndTheShellStillStarts` runs a real engine with a plain file where the
replay folder goes.

Checked in the test VM: 454 terminal package tests in the classes the change reaches, and `TerminalUITests`,
`TabsUITests`, and `CommandMarksUITests`, 37 tests. No test restarts a session in a tab that still holds the text.

## Superseded the same day

The fix of [the stacked "Last login" lines](20261223-a-restored-terminal-tab-gains-a-last-login-line-at-each-relaunch.md)
removed the replay file and its launcher. The saved output now goes to libghostty with the surface, so there is no
file whose write can fail. The `undeliveredReplay` report, the join at a quit, and the status bar warning described
above were removed with it, since nothing could raise them. This bug stays fixed, by the removal of its cause.
