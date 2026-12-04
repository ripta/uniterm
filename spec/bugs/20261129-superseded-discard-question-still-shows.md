# A map's superseded discard question still shows before the current one

**Status:** open, not confirmed
**Estimate:** large; several open design decisions, named by the 2026-12-04 sweep's design check. Traced in code,
not seen on screen. The fix changes the public `AppletHost` contract and spans AppletKit, WindowKit, and the map
applet, so it likely needs a proposal, as earlier `AppletHost` changes did.

- The confirm's shape. A lifetime the asker passes, a dismiss handle, or ending the question when the asking task is
  cancelled. The superseded load's task is already cancelled (`MapViewerApplet.swift:405`, `:430`, `:784`), and
  `SourceReplacing.swift:132-136` uses that idiom. That shape needs no signature change, but it changes what `confirm`
  means for every caller.
- Whether a lifetime is optional or required. Required brings every other confirm site into this change. Optional
  leaves them unprotected without saying so.
- Whether `confirm` also joins the window's one-question queue. `RoutedOpener` pairs its lifetime with `HandoffQueue`.
  A question queued behind another origin's sheet may not be reachable by `endSheet`. This is untested.
- Whether `LinkLifetime` is reused, with a broader doc, or renamed. Its doc ties it to link opens.
- Which other confirm sites are in scope. `MapViewerApplet.swift:726` (`clearFile`) has the same supersede case with
  a drop. The terminal's close-tabs and paste questions (`TerminalApplet.swift` near 738 and 1261) can outlive their
  origin. The browser refuses a second question by design (`BrowserApplet.swift:68-71`).
- Whether a user can reach the bug at all. Program sends, pane actions, and the pane's Open command are refused while
  a sheet is up. Only a drop onto the map remains. Check by hand whether AppKit delivers a drop to a window with a
  document-modal sheet before building the fix.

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
