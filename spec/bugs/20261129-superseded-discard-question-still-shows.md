# A map's superseded discard question still shows before the current one

**Status:** fixed 2026-12-05
**Fixed:** 2026-12-05
**Estimate:** large; design settled by the user on 2026-12-05 (see "Decisions"). One hand check stays open: whether a user can reach the bug. Traced in code,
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

## Estimate review 2026-12-05

`make build` passes. The code is unchanged from the 2026-12-04 trace. `loadAside` (`MapViewerApplet.swift:473`) and `clearFile` (`:726`) still ask through `host.applet(_:confirm:)`. `MainWindowController.applet(_:confirm:)` (`:1847`) still calls `confirmer(question, window)` with no lifetime. `CloseDialog.presentEnding` still ends a sheet when a `LinkLifetime` ends, but only hand-offs reach it. The bug was not seen on screen.

Size stays large. The fix adds to the public `AppletHost` requirement at `Applet.swift:107`. It reaches AppletKit, WindowKit, the map applet, and every `AppletHost` conformer in tests.

The 2026-12-04 note called the whole design call trivial. Each decision judged again:

- The confirm's shape. Trivial. A `LinkLifetime` that `CloseDialog.presentEnding` already honors follows the existing pattern, and needs no new handle type.
- Whether `LinkLifetime` is reused or renamed. Trivial. Reuse it. Its doc names link opens, so the doc widens.
- Whether the lifetime is optional or required. Trivial for this bug. Optional keeps untouched callers working. Required drags every confirm site into the change.
- Whether `confirm` joins the window's one-question queue. Non-trivial. Joining changes the order and timing of every caller's question. Not joining may leave a queued sheet that `endSheet` cannot reach. This is untested.
- Whether other sites are in scope. `clearFile` in the same applet is in. The terminal and browser questions are a different bug class, and including them is a scope addition. Non-trivial.
- Whether a user can reach the bug. Unresolved. The Open command, pane actions, and program sends are refused while a sheet is up. A drop onto the map is the one path left. Whether AppKit delivers a drop to a window with a document-modal sheet needs a hand check on screen. If it does not, the bug is only reachable in tests.

Because the contract change is public and two decisions stay open, this run reports needs-design.

## Decisions

Settled by the user on 2026-12-05:

- Confirms that carry a lifetime join the window's one-question queue, as `RoutedOpener`'s hand-off questions do
  through `HandoffQueue`. A superseded question that is still waiting never shows. Confirms with no lifetime keep
  today's behavior.
- The fix covers both map sites, `loadAside` and `clearFile`. The terminal's close-tabs and clipboard questions are
  filed as their own bug, `20261205-terminal-questions-outlive-their-tab`.

The decisions the 2026-12-05 review judged trivial stand. `confirm` takes an optional `LinkLifetime`, reused with a
wider doc, and the window ends the question through `CloseDialog.presentEnding`.

The reach check stays open. Check by hand whether AppKit delivers a drop onto the map to a window that has a
document-modal sheet up.

## Fix note

`AppletHost.confirm` takes an optional `LinkLifetime`. `MainWindowController` queues a question that carries one behind the window's other such questions. It shows the question through the ending confirmer, so ending the lifetime takes the sheet down as a cancel. A question that waited and was superseded never shows. A question without a lifetime asks as before.

The map applet keeps one lifetime for its discard question. A later choice, a pane close, and a clear each end it. `loadAside` and `clearFile` both ask with it.

Files: `AppletKit/Applet.swift`, `WindowKit/MainWindowController.swift`, `WindowKit/PaneStatusHost.swift`, `MapViewerApplet/MapViewerApplet.swift`. Regression tests: `MapAsideLoadTests` (two) and `LifetimeQuestionTests` (four). Each map test failed before the fix because the question carried no lifetime.

Not checked: whether AppKit delivers a drop onto the map while a sheet is up. The fix holds either way. `replaceSource(with:)` in the map still asks with no lifetime. It is a program-driven path and was out of the settled scope.
