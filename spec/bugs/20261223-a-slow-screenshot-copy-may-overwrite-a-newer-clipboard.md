# A slow screenshot copy may overwrite something copied after it was asked for

**Status:** fixed 2026-12-28
**Fixed:** 2026-12-28
**Estimate:** small; no open design decisions
**Observed:** 2026-12-23, while checking the terminal's copy commands against the ADRs

## Observed

Not seen in the app. From the code, a screenshot copy that takes a while to finish writes the clipboard when it is done,
whatever the clipboard holds by then. If the user copied something else in between, the screenshot would replace it.

## Cause

Not confirmed. `deliverCopy` and `write` in `Packages/UnitermKit/Sources/WindowKit/Screenshots/ScreenshotService.swift`
order screenshot copies only against each other. Neither compares the pasteboard's `changeCount` with its value when
the copy was asked for.

`InspectorCopier` in `Packages/UnitermKit/Sources/WindowKit/InspectorCopier.swift` and the terminal's command copier both
make that comparison, and write nothing when the clipboard changed meanwhile.

## Repro

Not reproduced. A likely path: ask for a screenshot copy of a pane that is slow to capture, copy some text before the
capture finishes, then paste. Expected: the text. Suspected: the screenshot.

## Fix

Read `changeCount` when the copy is asked for, and write only if it is unchanged when the image is ready, as the two
copiers above do. One design call: whether a skipped screenshot copy says so, as the terminal's copy does, or stays
silent, as the inspector's does.

## Triage, 2026-12-28

### Reproduced

A temporary package test in `ScreenshotCommandTests` ran in the VM, and was removed afterwards. It ran Copy Screenshot
on a capture that was held, wrote text to the test's private pasteboard, then finished the capture. The text was gone,
the pasteboard held the PNG, and the status bar said "Copied a screenshot of “Capture 1”." The test ran 1 test with 2
failures.

The delay was forced by the test. How long a real capture takes was not measured, and the app was not driven by hand.

### Is it a bug?

Yes. The user loses what they copied last, and the status message reports success. A macOS pasteboard keeps no history,
so uniterm cannot give it back. Any user of a Copy Screenshot command hits it by copying something, in uniterm or in
another app, before the capture ends. A capture may run for up to 10 seconds. A full page of a long web page is the
likely slow one. This last point was read from the code, not timed.

No proposal or ADR states the rule for screenshots. UTERM-054 accepts that Copy Screenshot replaces what the clipboard
held, and says the Copy run last owns the clipboard. The first is about the explicit command, not about something copied
after it. The second was written for two screenshot copies that overlap. Read plainly, it also favors the later copy.
The inspector and command copiers each state that a copy never overwrites what was copied after it was asked for, in
`InspectorCopier.swift` and `TerminalCommandCopier.swift`. UTERM-085 records that rule as an undecided ADR candidate
and names this bug. Fixing this does not need the ADR.

### Fix

- Read `changeCount` when a copy capture begins, keep it with a held copy, and write only if it is unchanged. Keep the
  sequence check first, so a copy that a later screenshot replaced stays silent.
- Say when a copy is skipped, with a warning such as "Nothing was copied. The clipboard changed while the screenshot of
  “…” was being taken." This settles the design call above. The error handling standard allows no silent failure, the
  terminal's command copy already says so, and a failed screenshot already posts a warning.
- Files: `Screenshots/ScreenshotService.swift`, `MainWindowController+Screenshots.swift`,
  `ScreenshotCommandTests.swift`, and `ScreenshotSaveTests.swift` if the signature of `deliverCopy` changes.
- Regression test: the probe above. Add a case where a held earlier copy is released after the clipboard changed.
- Checks: package classes `ScreenshotCommandTests`, `ScreenshotSaveTests`, `BrowserScreenshotTests`, and
  `ProgramCaptureTests`. No UI test runs a Copy, so no UI class checks this.

## Fix note, 2026-12-28

A Copy Screenshot reads the pasteboard's `changeCount` when its capture begins. It writes only when the count has not
moved since, whether it writes at once or after being held behind a later copy. A skipped copy posts a warning:
"Nothing was copied. The clipboard changed while the screenshot of “NAME” was being taken." A copy that a later
screenshot replaced stays silent. A failed pasteboard write of uniterm's own does not count as a change for the held
and pending copies.

Changed: `Screenshots/ScreenshotService.swift`, `MainWindowController+Screenshots.swift`,
`ScreenshotCommandTests.swift`, and `ScreenshotSaveTests.swift`.
