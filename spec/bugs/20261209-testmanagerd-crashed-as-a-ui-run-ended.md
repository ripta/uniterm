# testmanagerd crashed as a local UI run ended

**Status:** open
**Validation:** not confirmed; seen once, and the crash sits in Apple's daemon
**Estimate:** unknown; no fix on uniterm's side is known, and the cause sits in Apple's code
**Found:** 2026-12-09, in the work for UTERM-062 M5
**Triaged:** 2026-12-12 (inconclusive; trace only, no repro tried; see investigation notes)

## Observed

`make test-app-select UI_TESTS='MapViewerUITests LayoutUITests FileOpenUITests PaneInspectorUITests'` ran from
22:13:09 to 22:21:40 local time. `testmanagerd`, Apple's test daemon, crashed at 22:21:29.61. Automation mode had
turned off 0.03 s before, by the `automation-enabled` file event at 22:21:29.583. The report is
`testmanagerd-2026-12-09-222141.ips`, under `~/Library/Logs/DiagnosticReports/Retired`. The machine ran macOS
26.7.3 (25G342) and Xcode 26.6.

The daemon had run since 2026-11-24 22:59, as pid 17272. Its main thread died calling through a function pointer
that failed pointer authentication:

```
EXC_BAD_ACCESS (SIGKILL), KERN_INVALID_ADDRESS at 0x772f800000000000 -> 0x0000000000000000
  (possible pointer authentication failure)
??                                    0x0
HIServices      _XXMIGPostNotification + 928
HIServices      _XPostNotification + 352
HIServices      mshMIGPerform + 208
CoreFoundation  __CFRunLoopDoSource1 + 504
testmanagerd    -[XCTDDaemon run] + 352
```

`_XPostNotification` delivers an accessibility notification to a process that observes one. The pointer it called
held garbage, so the callback it found was already gone. That reading comes from the stack alone.

## Why it matters

This crash restarted the daemon. Every UI run that crashed another app came after a restart. See "What makes a
second session" in `spec/bugs/20261209-ui-test-run-crashed-finder-and-the-frontmost-app.md`. A daemon that crashes
at a run's end can set up the next run to crash the user's apps.

## Repro

None. It was seen once, after a daemon that had run for 15 days.

## Investigation notes

2026-12-12, by reading only. No test, app, or daemon was run.

- `~/Library/Logs/DiagnosticReports` holds no `testmanagerd` report. Its `Retired` folder holds one, the report this
  bug names. So the crash was seen once in 3 days.
- Nothing under `scripts/run-ui-tests.sh` or the `Makefile` signals or restarts the daemon. The script only keeps the
  daemon's log after a failed run.
- No commit since 2026-12-09 changes the daemon's use. The rule in `CLAUDE.md` only covers what follows a restart.
  The guard that stopped local UI runs was removed again.
- The report `spec/reports/20261210-ui-run-app-crash-cause.md` agrees with this file. The daemon does not restart on
  its own, and this crash is the only unasked restart in 17 days.
- The crash is in Apple's `HIServices`, on the daemon's main thread. Nothing in uniterm's code runs there.

The cause sits in Apple's code and no repro exists. A fix on uniterm's side would be a guess. The bug stays open and
unconfirmed. A second `testmanagerd` report would give a second stack to compare.

## Fix

No fix on uniterm's side is known. On 2026-12-10 the user decided not to report it to Apple.
