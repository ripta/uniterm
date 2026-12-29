# A terminal and the app can wait on each other's full queues

**Status:** open
**Validation:** traced through the Ghostty source by two readers, not reproduced

## Observed

By the code, uniterm can hang for good with no tab closing. It needs two full queues at once:

1. The app's mailbox is full, and a terminal's IO thread waits for room in it. The `commands_changed` message, which
   `012-command-api.patch` added, is one such push. Only the main thread empties this mailbox.
2. That terminal's own mailbox is full, and the main thread waits for room in it, in `queueIo`. Only the IO thread
   empties that one.

Nobody has shown that a program can bring both about together. That is the first thing to check.

## Expected

The main thread never waits on a thread that waits on the main thread.

## Related

[Closing a tab can hang the app](20261222-closing-a-tab-can-hang-the-app-while-a-program-floods-it.md) had the same kind
of wait, during a close. Its fix acts only on a closing terminal, so it does not cover this.

## Fix

Not designed. First try to reproduce it with a program that floods titles and queries while text is pasted.
