# Two REPL stuck-in-C tests send the first interrupt on a blocked thread, not a started read

**Status:** fixed 2026-12-23
**Fixed:** 2026-12-23. See "Resolution".
**Estimate:** small; no open design decisions
**Observed:** 2026-12-16, while fixing that bug

## Observed

Two tests in `ScriptReplLimitsTests` write a form that prints `reading`, flushes, and then calls
`(file/read stdin 1)`. They wait for the output, then for `waitUntilBlocked(pid)`, and then press Ctrl-C:

- `testASecondCtrlCEndsAFormStuckInACallTheInterruptNeverReaches` (`ScriptReplLimitsTests.swift:886-895`)
- `testCtrlCOnASuspendedHelperResumesThenStopsAndDoesNotCountTowardTheKill` (`ScriptReplLimitsTests.swift:554-564`)

`waitUntilBlocked` says only that the main thread is in some kernel wait. A short wait between the flush and the read,
such as a write or a lock under load, passes it. The script twin failed four times in full runs this way. A 0.5 s sleep
between its marker and its read reproduced that failure on every run. An early press here would end the form at the
call, and the test would read the first press as having ended a call it cannot reach.

## Why it was not fixed with its twin

The script twin now writes one byte to a two-byte read, and waits until its own end of the pipe shows nothing unread.
A REPL's standard input also carries the forms the test types. The REPL's line reader could take that byte instead of
the form's read, so the handshake does not carry over as it is. The test needs some other proof that the form's own call
has begun.

## Next step

Read how the REPL helper takes its input, through `ReplSupport.start` and the line reader in `uniterm_janet.c`. Find
a signal that only the form's read can give. One candidate is a form that reads from a second pipe, if a form can be
handed one.

## Resolution

Triage run on 2026-12-23. The early interrupt is reproduced in one of the two tests, and both are fixed.

- Reproduced: with only `(os/sleep 0.2)` added between the flush and the read,
  `testASecondCtrlCEndsAFormStuckInACallTheInterruptNeverReaches` failed five assertions on its one run. The form was
  no longer evaluating after the first press, the second press read `ignore` and not `kill`, and the helper stayed. The
  blocked check passed during the wait, so the first press ended the form at the call.
- `testCtrlCOnASuspendedHelperResumesThenStopsAndDoesNotCountTowardTheKill` passed with the same wait. Its presses
  follow each other with no wait between them, so the channel had not yet heard that the form ended. Its change pins
  the fix, not the bug. No run showed it fail.
- The line reader does not stand in the way. With a pipe for input, Janet's editor reads a line with `fgetc`, on the
  main thread, and only between forms. Once the form has printed `reading`, its own read is the only one that can
  take a byte from standard input.
- Fix: both forms read two bytes in one `file/read`. The test writes one byte once `reading` shows, and sends the
  first press once its own read end of the pipe holds nothing unread. `ReplProcess` keeps that read end open only for
  a test that asks, with `countsInput`, since a write to a helper that has gone then no longer fails.
- The forms keep the 0.2 s wait before the read, so a test that went back to the blocked check would fail.
- `waitUntilBlocked` and `mainThreadIsWaiting` had no caller left, and are removed from `Support.swift`.
- Files: `ScriptReplLimitsTests.swift`, `ReplSupport.swift`, and `Support.swift`, all in `ScriptHostTests`. No
  product change.
- Checks, in the VM: `ScriptReplLimitsTests`, `ScriptEventLoopTests`, `ScriptAskReplTests`, `ScriptReplTests`,
  `ScriptReplGrantTests`, `ControllerConsentTests`, and `ScriptLimitsTests`, 116 tests, 0 failures, with no crash
  report. `make lint` passes.
