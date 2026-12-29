# The raw inspector is off on macOS 27.3

**Status:** fixed 2026-12-28
**Fixed:** 2026-12-28. Tested with simulated drift, not on macOS 27.3, since no machine here runs it. See "Resolution".

## Observed

On macOS 27.3 (26C62), a program cannot use the raw inspector. `make test-webkit-smoke` recorded `browser/raw-inspector` as
fail there, so the compatibility record turns it off on that build. The other private capabilities pass there, as they do
on 26.6.2 and 26.7.4.

## Cause

The smoke run's detail reads `raw-drift: raw command Canvas.requestClientNodes is not registered for the page target; raw
command Canvas.requestNode is not registered for the page target`. WebKit 22626 no longer registers those two commands.
`InspectorRawAdmission` admits a fixed table of raw commands, and its drift check fails raw readiness whenever an admitted
command is missing from the live page target. The UTERM-020 decision on drift says so on purpose.

Traced in code and in the smoke log. Not checked: whether WebKit replaced the two commands with others.

## Repro

1. Run `make test-webkit-smoke` in a VM on macOS 27.3.
2. Expected: `browser/raw-inspector` passes, as on 26.7.4. Actual: it fails with the drift detail above.

## Fix

This needs a design call:

- **Allow a missing command that only reads.** Readiness fails only when an admitted command that changes something has
  drifted. The two missing commands become refusals that name the build. The raw inspector comes back on 27.3.
- **Keep the drift check strict, and update the table for each WebKit.** The table gains the build's commands, so the record
  holds no stale names. Each new WebKit needs a person to review the table before raw access returns.
- **Leave it off on builds that drift.** No change. Raw access stays off on 27.3 and later until the table catches up.

## Workarounds

On macOS 27.3, use the named commands, such as `evaluate-on-frame`, which do not go through the raw table.

## Resolution

Raw access starts when some admitted commands are missing or changed, and only those are refused. `send-raw` answers
`method-refused:webkit-changed` at once, with what differs. Raw access still fails to start, with `raw-drift`, when
`Runtime.releaseObjectGroup` is the one that changed, since nothing else releases what raw calls make.

"Stop turning private browser features off by macOS version" had already kept the compatibility record from turning
raw off. The check when raw starts still did. The record's entry for 27.3 stays a fail until the smoke tests run there
again, and it turns nothing off.

The change is in `InspectorRawAdmission.swift`, `InspectorConnection.swift`, `InspectorConnection+Raw.swift`,
`InspectorTabSession.swift`, `InspectorRaw.swift`, and `BrowserApplet+Raw.swift`.
`testACommandThatDriftedIsRefusedAloneAndTheRestAnswer` failed before it.
