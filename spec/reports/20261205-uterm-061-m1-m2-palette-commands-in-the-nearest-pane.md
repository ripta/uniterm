# UTERM-061 M1-M2: Palette commands run in the nearest pane of their type

Run: the 2026-12-05 work-queue run, which the user extended with this row and UTERM-043 M2. The run's state and check scope are in `20261205-uterm-066-m2-m3-remembered-driver-approvals-and-script-drivers.md`.

## M1: Palette commands run in the nearest pane of their type

Commit: "Run a palette command in the nearest pane of its type".

### What was built

- A command row of another applet type now runs in the nearest pane of that type in the same window. It is measured with the scripts' nearest-pane order, and skips panes a controller owns. The row names that pane, for example "Terminal 2 of 2", and the pane gets a dashed outline while the row is selected.
- Choosing a row looks again for its pane. When the nearest pane changed, the row updates in place and nothing runs. When the pane the palette opened from has closed, a message names it.
- With no pane of the type, the row dims and says why, such as "No Image Viewer pane in this window".
- Ranking puts a foreign row just below its own-type match, then sorts by recency, distance, registration order, and title.
- The pointer selects a row only after it really moves. A click on an unselected row only selects it.
- VoiceOver hears the selected row's label, kind, and target on every selection move.
- The `applet:` filter chip admits commands as well as tabs.

### Screen captures

The coordinator viewed `.build/uterm061-captures/`:

- The floating palette and the docked palette each showed the walked pane's peach outline beside the blue focus marker.
- The outline still shows when the pane is partly under the palette.
- A list held an own-type row, a foreign row, and a dimmed row whose reason now dims with its title, in light and dark.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint` | clean |
| full `make test-package` | exit 0, before and after the review fixes |
| `make test-app-select` CommandPaletteUITests, DockedPaletteUITests, TextViewerUITests, BrowserUITests, ImageViewerUITests, TerminalUITests, DataViewerUITests | exit 0 after the last edit. The first round also ran FileOpenUITests, PresentationUITests, ShortcutOwnershipUITests, and two ExecPaneUITests palette tests |

### Best guesses

All are in the proposal's Decision Log.

1. The query-time "focused pane's own commands first" tier is removed. The spec's M1 check requires typing "open" to select uniterm's Open File or Folder first, and the tier broke that. It came from the commit "Put the focused pane's own commands first in the palette, and wrap its arrow keys", which no decision records. Typing "open" over an image pane now lists the pane's own "Open in This Pane…" below uniterm's. The run's final report asks the user.
2. Zoom takes the plain behavior. A pane hidden by a zoom stays a candidate. Choosing its row ends the zoom, as focusing it already does. The outline cannot show on a hidden pane.
3. Rows count as foreign by the type recorded when the palette opened.
4. Wording: "Type N of M" layout names, the two no-pane reasons, the "now runs in" and gone-pane messages, and the chip's text.
5. A sheet that begins while the palette shows hides it.

### Review findings

- The work had narrowed the user's kept VoiceOver decision in place, so typing would not announce. That text is restored, and the code announces on every selection move. A **Pending override:** line recommends no announcement on typing, since it interrupts the echo of typed characters. The run's final report asks the user.
- The `SPRoundedWindow` from SafariPlatformSupport intercepted hover over palette rows in UI runs with a web view. Whether users meet it is unknown. It is recorded in `spec/flaky-tests.md`, the hover tests say why they avoid web views, and M2 gains a hand check: "With a browser pane open, the pointer still selects palette rows."
- A disabled row's reason text was more prominent than its dimmed title: fixed.
- Two proposal texts were inaccurate: the gone-pane name, and "Open…" after the pane-local retitle. Fixed with notes, and no user text changed.
- adr-impact: consistent with ADR-04, ADR-14, ADR-15, and ADR-17. It named "Type N of M" pane names as a borderline candidate, below the bar.

## M2: The user's check

Marked DONE with nothing to build. Its checks are left to the user, as the run's rules ask for a check only the user can perform. It now includes checking by hand that the pointer selects palette rows with a browser pane open, and that VoiceOver reads rows well.

## Final review fixes

Commit: "Keep a closing tab's palette row and bring the app forward before typing".

The full `make test-app` after the final review failed 2 of 331 tests, both in `CommandPaletteUITests`:

- `testATabThatClosesWhileThePaletteShowsKeepsItsRowUntilTheQueryChanges` failed. M1 had made every control-mark refresh update the palette in place. That refresh runs while a tab exits, so it renamed the row before the tab closed. Rows now update in place only when a controller's owner is released or a group is adopted. A package test failed on the committed code and passes now.
- `testClearScreenFromABrowserClearsTheOutlinedTerminal`, a new M1 test, typed into terminal 1 without bringing the app forward first. After the Browser classes, the keys went nowhere. It now brings the app forward, as the shared terminal wait does. The cause is inferred from the code and the failure: the failed run's logs were not kept.

The Browser and palette classes, run in the full suite's order, then passed. The full `make test-package` passed too. `make fuzz` passed, and no crash report landed during the full run.

## Row review

M1 is the row's only code milestone, so its review covered the row. The row stays in the queue for M2, the user's check.
