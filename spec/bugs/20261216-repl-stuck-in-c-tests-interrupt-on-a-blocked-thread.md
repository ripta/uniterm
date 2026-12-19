# Two REPL stuck-in-C tests send the first interrupt on a blocked thread, not a started read

**Status:** open
**Validation:** not confirmed. No sighting yet. The same check failed in its script twin, in
`20261114-second-ctrl-c-test-flaky-under-full-suite`.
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
