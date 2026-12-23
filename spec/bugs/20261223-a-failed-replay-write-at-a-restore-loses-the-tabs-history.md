# A failed write of the replay file at a restore loses the tab's history at the next quit

**Status:** open
**Validation:** not confirmed; traced in the code while building the restore of command marks, and not reproduced
**Observed:** 2026-12-23

## Observed

Not seen in the app. From the code, a restored terminal tab whose replay file cannot be written starts with an empty
scrollback. Its saved text is already gone from the scrollback folder by then. At the next quit the tab saves its empty
scrollback, so the earlier output is lost for good.

## Cause

Not confirmed. The restore reads a tab's saved scrollback and removes its files, in the two
`scrollbackStore?.remove(id)` calls in `Packages/UnitermKit/Sources/TerminalApplet/TerminalApplet.swift`. The text
then lives only in memory, as the tab's pending replay. When the session starts, `prepareReplay` in
`Packages/UnitermKit/Sources/TerminalSurface/GhosttyTerminalEngine.swift` writes it to a temporary file for the
launcher. If that write fails, such as on a full disk, the session starts without it, and nothing keeps the text to
save again.

The restore of command marks did not add this. It makes the replay file larger, so a full disk fails the write a little
sooner. The loss itself is unchanged.

## Repro

Not reproduced. A likely path: quit with output in a terminal tab, make the temporary folder unwritable, relaunch,
select the tab, quit, restore the folder, and relaunch. Expected: the earlier output. Suspected: an empty tab.

## Fix

One design call: what the session does when the replay file cannot be written.

- Keep the text and its marks as the session's pending replay, so the next quit saves them again. The tab shows no
  history this time, and says so.
- Leave the saved files in the scrollback folder until the replay file is written, and remove them only then.
