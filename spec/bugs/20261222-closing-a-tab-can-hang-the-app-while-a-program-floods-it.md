# Closing a terminal tab can hang the app while a program floods it with messages

**Status:** open
**Validation:** the hang reproduced in the UI test VM with a temporary test, which is not in the repo. The cause below
is a reading of one sample, not confirmed. Nobody ran the repro on a build without the command marks.
**Observed:** 2026-12-22, while measuring the command stripes' redraw time

## Observed

The app stops answering when a terminal tab closes while its program sends a steady flood of messages that Ghostty
passes to the app, such as title changes. The main thread never comes back, so every window hangs.

## Cause

Not confirmed. `close()` in `Packages/UnitermKit/Sources/TerminalSurface/GhosttySurfaceView.swift` calls
`ghostty_surface_free` on the main thread, its only call there. A sample of the hung app shows the main thread in
`pthread_join` and Ghostty's IO thread asleep.

The reading: the output reader blocks while it pushes into the app's full mailbox. The main thread is the one that
drains that mailbox, and it is waiting in the join. So the child cannot exit and the join never finishes.

The title repro uses only messages upstream Ghostty sends, so the hang may predate the command marks. The command
change report allows one message in flight at a time, so it should not fill the mailbox by itself.

## Repro

1. Open a program tab that runs `while :; do printf '\033]0;t\007'; done`.
2. Keep the main thread busy for 2 seconds.
3. Close the tab.

Expected: the tab closes. Actual: the temporary test hung until its time limit.

A first measurement that flooded `133;C` and `133;D` marks hung the same way, with no forced stall.

## Fix

A patch to Ghostty, so that closing never waits on a push into the app's mailbox. It needs one design call:

- Stop the blocking push once the surface is closing, and drop what it would have sent.
- Drain the mailbox from the closing thread while it waits for the join.

Run the repro on a build without the command marks first, to learn whether the hang predates them.
