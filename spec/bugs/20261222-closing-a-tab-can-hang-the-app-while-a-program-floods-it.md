# Closing a terminal tab can hang the app while a program floods it with messages

**Status:** fixed
**Fixed:** 2026-12-28
**Estimate:** medium; no open design decisions
**Observed:** 2026-12-22, while measuring the command stripes' redraw time

## Observed

The app stops answering when a terminal tab closes while its program sends a steady flood of messages that Ghostty
passes to the app, such as title changes. The main thread never comes back, so every window hangs.

## Cause

`close()` in `Packages/UnitermKit/Sources/TerminalSurface/GhosttySurfaceView.swift` calls `ghostty_surface_free` on the
main thread. That joins Ghostty's IO thread. Confirmed on 2026-12-28 by a sample and a process list of the hung test.
The wait is a cycle:

1. The main thread waits in `pthread_join` for the IO thread. Only the main thread drains the app mailbox.
2. The IO thread loops in `killPid` in `src/termio/Exec.zig`, sending SIGHUP until `waitpid` reaps the child.
3. The child, `login`, is stuck exiting, with state `E` in `ps`. The likely reason is that its terminal output has not
   drained.
4. The reader has stopped draining the terminal. It waits in a `forever` push into the full app mailbox, in
   `surfaceMessageWriter` in `src/termio/stream_handler.zig`. Ghostty's frames in the sample have no
   symbols. The function names here and in step 2 are read from the code, and match the system calls sampled.

The bug is in upstream Ghostty v1.4.0: `surfaceMessageWriter`, `Surface.deinit`, and `killPid` behave this way without
uniterm's patches. A title flood sends only upstream messages, so the hang does not depend on the command marks.

## Repro

1. Open a program tab that runs `while :; do printf '\033]0;t\007'; done`.
2. Keep the main thread busy for 2 seconds.
3. Close the tab.

Expected: the tab closes. Actual: the temporary test hung until its time limit.

A first measurement that flooded `133;C` and `133;D` marks hung the same way, with no forced stall.

## Fix

A patch to Ghostty. Once a surface is closing, its own threads stop waiting for room in the app mailbox, and drop what
they would have sent. The app discards messages for a freed surface already, so no behavior is lost.

- All of a surface's pushes go through `apprt.surface.Mailbox.push`, so one check there covers the reader, the IO
  thread, the renderer, and search.
- `Surface.deinit` marks the surface closing before it joins any thread. It must also wake a push that is already
  waiting, without a lost wakeup.
- A dropped message that owns memory is freed.

Draining the mailbox from the closing thread is the worse choice. It would run other terminals' actions inside
`ghostty_surface_free`.

The regression test runs the repro through a real session in `TerminalSessionIntegrationTests`. On the unfixed code the
close never returns, and the test's time limit aborts the run.

## Fixed

`ThirdParty/ghostty-patches/014-close-under-a-flood.patch` does what "Fix" says. `Surface.deinit` marks the surface
closing before its first join. The mark is set under the app mailbox's own lock, and it wakes every push that waits.
The closing surface's pushes are dropped, and the memory a dropped message owns is freed. A push from another terminal
goes back to waiting, so that terminal loses nothing.

The terminal's IO mailbox had the same hang, with a program that floods queries, such as `printf '\033[c'` in a loop.
The reader waited for room there while the IO thread waited for the child. The IO thread now closes that mailbox before
it ends the child.

The app also leaked the memory of a message it discarded for a freed surface. It now frees it. No test covers that
line, since Ghostty's test program builds without an app runtime.

`TerminalSessionIntegrationTests` closes a terminal under a flood of titles, and under a flood of queries. On the
unfixed code each close hung until the time limit aborted the test process. The patch's own Zig tests cover a push that
waits as its surface closes, another surface's push that must survive the wake, and a dropped message freed once.
