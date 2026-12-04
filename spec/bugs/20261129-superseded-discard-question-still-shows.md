# A map's superseded discard question still shows before the current one

**Status:** open, not confirmed
**Estimate:** small to medium; no open design decisions. Traced in code, not seen on screen.

## Observed

A map pane has unsaved edits. The user chooses a new file for it, then chooses another before answering the first
"Discard your changes?" question. The question for the first file stays queued on the window and shows first.
Answering it does nothing, since a later choice superseded that load. The question for the second file then appears.
The user answers a question that no longer means anything.

No data is lost. The stale answer is ignored.

## Cause

`MapViewerApplet`'s aside load asks through `host.applet(_:confirm:)`, which reaches
`MainWindowController.applet(_:confirm:)` and `CloseDialog.present`, an `NSAlert` sheet on the window. A second sheet
queues behind the first. A superseded load stops waiting on its answer, but nothing dismisses its sheet.
`AppletHost.confirm` has no way to end a question. `CloseDialog.presentEnding` with a `LinkLifetime` can end one, but
`confirm` does not use it.

A program's `send` is refused while a sheet is up, so only the user's own choices can queue this way.

## Fix

Let an applet end a question it asked. One design call: the host API's shape. Options are a confirm that takes a
lifetime the applet can end, or a confirm that returns a handle with a dismiss call. Either way, a superseded aside
load ends its question.

Found during UTERM-070 M1, whose aside load makes the queue reachable by a second choice during the question.

## Triage 2026-12-04

Traced again in the current code. The bug stands.

- `loadAside` in `MapViewerApplet.swift` awaits `host?.applet(self, confirm:)`. A later choice bumps `asideGeneration`. The earlier load only notices after the sheet is answered, in `requireCurrentAside`.
- `MainWindowController.applet(_:confirm:)` calls `confirmer(question, window)`. `CloseConfirmer` takes no lifetime, so nothing can end the sheet.
- `CloseDialog.presentEnding` already ends a sheet as a cancel when a `LinkLifetime` ends. The confirm path does not reach it.
- `MapAsideLoadTests.testASecondChoiceMakesTheEarlierAnswerDoNothing` covers the ignored answer. No test covers the sheet itself.

Design call resolved as trivial. A confirm that takes a `LinkLifetime` follows the existing lifetime pattern in `CloseDialog` and `RoutedOpener`. It needs no new handle type.

Fix would touch `AppletKit/Applet.swift` (confirm gains an optional lifetime), `WindowKit/MainWindowController.swift`, `WindowKit/PaneStatusHost.swift`, `MapViewerApplet.swift` (one lifetime per aside generation, ended on supersede and close), and the confirm conformers in tests (`RecordingHost`, `BrowserHarness`, `ReplProcessTreeTests`, `TerminalLinkClickTests`).
