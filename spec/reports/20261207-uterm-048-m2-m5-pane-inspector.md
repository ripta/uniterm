# UTERM-048 M2-M5: the Pane Inspector

This is the second row of the `/work-queue next 2` run that started on 2026-12-07. The run state lives in
`20261207-uterm-050-m1-m3-current-directory-off-main.md`.

The row's base commit is "Date UTERM-050's last update". It runs in the main checkout.

The row waited in-run on UTERM-050, which fixed the directory-check bug that M2 depended on. The zero-width escape bug
was already fixed. UTERM-041 M1 is done.

The user decided one question at planning. `AppletUndoState` requires `Encodable`, so the panel and its Copy control
can show the undo part raw. The value is still stored as-is, and only the panel encodes it, off the main thread and
under the cap.

## M2: The panel, following focus

Commits: "Show a pane's state in a floating Pane Inspector that follows focus". A separate commit, "Wait for the first
read row before counting in the driver read test", fixes a flake found during the milestone's checks.

### What was built

- The panel:
  - It is a floating, non-activating `NSPanel` that never becomes key or main. It is shown with `orderFront`, joins
    full-screen Spaces, and hides when the app deactivates. AppDelegate owns it.
  - The Window menu and the palette list "Pane Inspector". It toggles the panel, its title never changes, and it has
    no default key.
- How the panel stays current:
  - `WindowSet.paneChanges` carries focus, title, segment, tab, control, key-window, close, and adoption-request
    changes.
  - The model reads once at the end of a turn. It also rereads every second while the panel is visible, and an
    unchanged read redraws nothing.
  - While the panel is hidden or the app is inactive, no observer and no timer runs. Hiding also releases what the
    panel drew.
- Each target is held by `scriptWindowID` and node ID.
- What the panel reads:
  - The snapshot gains panel-only fields for controller rows, the group record, the pending adoption request, and the
    control intent. `list-panes` is unchanged, and a test pins that.
  - A new `ControllerAuthority.controllerRunReport` labels a controller verified only for a package run or a signed
    script file. A package driver shows its package's ID, version, and key. Names are labeled as the controller's own
    claim.
- How each value is drawn:
  - Every value has its own cell under a label the panel draws.
  - Text goes through `LaunchApprovalText.escaped`. JSON is escaped once per key and string, and `quoted()` adds a
    quote escape on top.
  - A 256 KB cap cuts on a scalar boundary before escaping, and the panel says how much it cut. Non-UTF-8 verbatim
    bytes show as hex.
- The undo part:
  - `AppletUndoState` requires `Encodable`, as the user decided.
  - The panel encodes it off the main thread with a budgeted encoder, which builds at most the cap and counts what it
    cut.
  - Copy copies the whole value.
- Copy runs off the main thread, and only the latest press writes. A press is dropped if the pasteboard changed
  meanwhile. Tests use a private pasteboard, and debug builds take one from `UNITERM_TEST_INSPECTOR_PASTEBOARD`.
- `PaneInspectorUITests`:
  - Menu and palette open and close.
  - A remap opens the panel from a terminal pane and from a browser pane.
  - The panel follows focus within a window and across windows.
  - A focus-reporting terminal shows that opening, clicking, scrolling, and Copy send it no focus change.
  - The panel shows over a full-screen window.
  - Review captures are kept.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check lint check`, `make build` | pass |
| `make test-package-select PACKAGE_TESTS='WindowKitTests'` | 1308 tests, pass, 191 s |
| scoped inspector, snapshot, description, and producer classes | 153 tests, pass |
| five-module run: WindowKit, AppletKit, Terminal, Browser, Map | 2523 tests, 1 failure, which led to the flake fix below |
| `make test-app-select UI_TESTS='PaneInspectorUITests MenuBarUITests CommandPaletteUITests ShortcutOwnershipUITests'` | 49 tests, pass, 360 s |
| fix round: fmt, lint, check | pass |
| fix round: inspector classes plus `ExecDriverReadTests` | 121 tests, pass |
| fix round: `make test-app-select UI_TESTS='PaneInspectorUITests WindowsUITests PaneTreeUITests TabsUITests PaneControlUITests'` | 40 tests, pass, 209 s |

Scope widened at the fix round, for two reasons:

- The change feed hooks into every window's focus, title, and tab paths, so WindowsUITests, PaneTreeUITests,
  TabsUITests, and PaneControlUITests joined.
- The edits to `WindowSet` and `MainWindowController` brought in the whole WindowKitTests module.

The reach check was not run, since nothing here reaches security, persisted data, or a wire. `list-panes` is pinned
unchanged.

The implementer viewed the review captures:

- The terminal capture shows the panel's sections: pane, controllers, and description, with JSON payloads.
- The browser capture shows two tabs, one collapsed and the selected one expanded.
- The full-screen capture shows the panel over the window.

Two defects from the first capture run were fixed:

- Copy buttons hugged short values.
- The panel opened centered over the panes.

### The flake

- What failed: `ExecDriverReadTests.testASecondRequestIsRefusedWhileTheFirstWaitsAndAfterItIsAllowed` failed once in
  the five-module run. One more run in the same order did not repeat it.
- The cause, found by reading the code: the test was missing a completion signal.
  - A first read request goes pending at once. It then resolves links off the main thread before its panel row exists.
  - The test counted rows as soon as the second request was refused.
- The fix: the test waits for the first row. A new test sends both requests in one turn, which forces the refusal
  before the row exists.
- The record: `spec/flaky-tests.md` has a Potential entry for it.

Unrelated: the module-name filter pulled `WebContentProcessLogStoreTests` into one run, and it failed there.
`make test-package` runs log-store classes alone, so this is not a regression.

### Best guesses

These are logged in the proposal:

- UTERM-033's per-pane state is shown raw in the panel, as an addition. `list-panes` is untouched.
- The controller report member and its split by kind.
- A quote escape on top of the shared helper. The helper itself is unchanged.
- The kind of a verbatim value is judged on the bytes the cap keeps. So a value whose tail is not UTF-8 shows as text
  but copies as hex.
- Tab sections are collapsible, and the selected tab starts open.
- The menu title has no ellipsis.
- The panel is 460 by 620 points, at least 360 by 240, at the top right of the main screen.

The panel never takes key status, as the user's floating-panel decision requires. So its buttons are reachable only
by pointer. This conflicts with the UI standard's rule about moving focus into an opened panel. The final report
raises it.

### Review

- Reviewer, with the dispositions:
  - CONFIRMED, fixed: the undo encode was uncapped, a shortcut the plan did not approve. The proposal text had also
    dropped the user's "under the cap". Both are restored.
  - Fixed: an untagged Decision Log entry is now tagged autonomous. The panel's position is recorded.
  - Fixed: the `InspectorText.json` doc was wrong.
  - PLAUSIBLE, confirmed by trace, fixed: main-thread work past the cap. It was the remainder array, the full key
    sort, per-byte hex formatting, and redrawing unchanged fields.
  - Fixed: a test waited on real time.
  - Fixed: a hidden panel was redrawn, and stored properties were scattered.
- adr-impact: consistent with ADR-03, ADR-04, ADR-05, ADR-08, ADR-12, ADR-13, and ADR-14, with no conflict.
  - ADR candidate: `AppletUndoState` requiring `Encodable` binds every applet. The user decided it at planning, and the
    proposal records it. It was not recorded as an ADR candidate.
  - ADR candidate: "a display never labels a claim as verified". This is narrow, so it was not recorded.

## M3: Pick mode

Commit: "Pick a pane or tab for the Pane Inspector with a click that touches nothing".

### What was built

- Tab lookup: `AppletTabItem` stores its tab ID. One public `AppletTabBar.tabID(under:within:)` maps a hit view to a tab,
  so WindowKit never names the item type.
- Resolving a pick: `MainWindowController.pick(atWindowPoint:)` finds the pane from its whole frame, then the tab. It
  keeps the tab only when the applet still publishes it.
- The model holds a picked tab. A picked tab that closes shows "The picked tab is gone", and its pane stays shown.
- `PanePicker` filters events through one gate, in a new `UnitermApplication`. That is now `NSPrincipalClass`, and
  `RecordingApplication` subclasses it. The gate runs ahead of every local monitor. In pick mode:
  - It drops whole clicks, from press through drag to release, for every button.
  - It drops motion, enter, exit, cursor updates, and scroll everywhere except the panel.
  - It takes only an unmodified Esc, along with that key's repeats and its key-up.
  - A held press keeps draining until its release comes, unless the app deactivates.
- Overlay windows: a transparent window sits just above each main window while picking. It never becomes key, is
  non-activating, has an alpha of 0.01, joins full-screen Spaces, and is left out of the Window menu. It follows its
  window, and leaves the screen when that window closes or minimizes.
- The panel gains a Pick button and a "Follow focus" toggle. Pick mode ends on deactivate, on panel close, or when the
  covered window under the pointer closes.

### Evidence for the two conditional choices

- The gate, Option B: a probe showed that local monitors run inside `sendEvent`, in no stable order. So the map's
  own monitor could act on a pick click before a pick-mode monitor. `testAMapsOwnMonitorNeverSeesAPickClick` shows that
  a pick on a map opens no pin menu and changes no focus.
- The overlay: a pick click on a non-key window raised it, because the window server raises a window before the app
  sees the click. A child overlay still raised its parent. Standalone overlays held. As a positive control, the same
  click outside pick mode raised and keyed the window.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check`, `make build` | pass |
| `make test-package-select PACKAGE_TESTS='AppletKitTests WindowKitTests'` | pass, 201 s |
| scoped UI: PaneInspector, Tabs, Marker, DockedPalette, MapViewer, TerminalLink, Questions | pass, 618 s, on the tree before the fix round |
| full `make test-app`, final tree | pass, 2988 s |
| `proposals.py check` | clean |

Scope: the planned classes plus QuestionsUITests. The full UI suite ran, as the approved worst case required, because
the principal-class gate and the overlays are app-wide. An earlier full run found two failures in the new tests,
and both were fixed:

- A menu pop-up closing under the pointer ended pick mode.
- The close check read a window list the controller had already left.

### Best guesses

These are logged in the proposal:

- One pick ends pick mode.
- Only a primary press picks.
- A press on a window with no pane is dropped and picks nothing.
- A picked tab opens even if the user collapsed it.
- The follow toggle only turns following on.
- Only an unmodified Esc is taken.
- The gate and the overlay, with the evidence above.
- A held press drains across the end of pick mode, unless the app deactivates.

The proposal records these gaps:

- No UI test covers a web page's pointer events.
- A scrolled bar and a marker pick are covered by package tests only.
- A controller's synthesized input is not blocked.
- A window opened during pick mode gets no overlay.

The pick pointer is a hand check. The UI test runner cannot read the cursor.

### Review

- Reviewer:
  - CONFIRMED, fixed: an overlay stayed on screen after its window closed or minimized. Two tests failed before the
    fix.
  - PLAUSIBLE, confirmed, fixed: ending pick mode forgot a held press. Two tests cover the drain rule.
  - PLAUSIBLE, not confirmed by trace: a stuck hover. Pick mode starts from the panel, so every pane has already seen
    its mouse-exit.
  - Fixed: the window settings saved per window are now keyed by window number.
  - Fixed: the doc on the AppKit premise test now says what it guards.
  - Reworded: the Decision Log entry on "A floating panel". That user decision is honored in substance, since Esc is
    still the only key taken. Only the mechanism changed, from a monitor to a `sendEvent` gate. No Pending override
    was needed.
- adr-impact: consistent with ADR-02, ADR-04, ADR-05, ADR-07, and ADR-08.
  - ADVISORY, ADR-04: Esc is taken from the focused applet only while picking, and the only notice is the Pick
    button's tooltip.
- ADR candidate recorded as Undecided in the proposal: "app-level input suppression happens only in the one
  `UnitermApplication` `sendEvent` gate, never in per-applet monitors".
- Captures viewed by the implementer:
  - After a pick, the panel shows the picked pane and that pane is not focused.
  - A picked background tab shows "Showing the picked tab", while its pane's selected tab is unchanged.
  - The panel shows over a full-screen window.

## M4: Per-applet inspection

Commit: "Let each applet publish its own sections to the Pane Inspector".

### What was built

- The contract:
  - The `Applet` protocol gains `inspectionSections()` and `inspectionSections(of:)`, each with an empty default.
  - Both are synchronous, read only in-memory state, and start nothing.
  - `AppletInspectionSection` and `AppletInspectionField` take `StaticString` IDs and labels, so program text can never
    reach a label. A value is text, JSON, a flag, or none.
- How the panel reads them:
  - The snapshot reads pane sections, plus tab sections only for tabs that draw open. Both come from the one
    `publishedTabs` read, so a gone picked tab is never asked for.
  - Tab expansion moved into the model. Expanding a tab reads and draws its sections on the same turn.
- What each applet publishes:
  - Terminal, per tab: process ID, start time, OSC 7 directory, start directory, remote source, last failed exit
    code, three state flags, and the owning grant. The OSC 7 value is none until the shell reports.
  - Browser, per tab: current and committed address, security warning, load state, history size, loading, load
    origin, error page, whether the web view is built, generation, and both grants. It never touches the web view.
  - Viewers, at pane level: their file and their position in it, plus phase and failure state.
  - REPL, Questions, launcher, and placeholder: each publishes at least one value shown nowhere else. These are the
    REPL's phase, helper PID, and capabilities; the requester keys; the typed filter and command; and the placeholder's
    reason.
- `list-panes` and `adopt-group` are unchanged, and tests pin that.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check`, `make build` | pass |
| the plan's inspection and inspector package classes | 170 tests, pass |
| whole modules: AppletKit, WindowKit, Terminal, Browser, the four viewers, REPL, Questions | pass, 593 s |
| `make test-app-select UI_TESTS='PaneInspectorUITests TabsUITests LauncherUITests'` | 37 tests, pass |
| full `make test-app` | 410 tests, pass, 2970 s |
| fix round: fmt, lint, check, `TerminalAppletTests`, `PaneInspectorUITests` | pass |

Scope: as planned. The full UI suite ran, because the protocol change reaches every applet. The module runs excluded
the browser's log-store class, which `make test-package` runs alone.

The implementer viewed the captures. The terminal capture shows the process fields after `cd /tmp` and `false`. The
browser capture shows the fixture page's address and load state. Captures now scroll the panel to the end first.

### Best guesses

These are tagged in the Decision Log:

- Labels are `StaticString`.
- There is no raw-bytes value case.
- A tab's fields sit inside the tab's section, labeled "Heading: label".
- Each applet publishes its own owning grant.
- The test fixtures keep the empty default.
- Expansion moved from the controller to the model.
- The REPL and the image viewer publish their phase by name, not their problem message.
- Questions publishes its requester keys as one list, which the book's cap bounds.

### Review

- Reviewer:
  - CONFIRMED, fixed: the terminal's "Directory the shell reported" showed the launch directory before any report. A
    new stored value now records only what the shell reports, and a test covers a fresh tab.
  - Noted, no action: the expansion overrides are never cleared on a retarget. The old controller behaved the same
    way.
- adr-impact: consistent with ADR-02, ADR-03, ADR-05, ADR-08, ADR-13, and ADR-14, with no conflict.
  - The inspection contract cuts across every applet. The proposal's Decision Log covers it, so no ADR candidate was
    recorded.

## M5: Markers

Commit: "Show each tab's markers in the Pane Inspector as raw state".

### What was built

- Tab markers ride the tabs the snapshot already holds. Each tab section lists them after "Selected".
- A new panel-only snapshot field holds the pane-level markers, the driver chip included. It is computed by
  `paneLevelMarkers`, the same function the window draws from. It shows as "Markers beside the badge", after the
  controllers.
- Raw state only. Kind and action show as their raw words, and no marker view, symbol, or color is drawn. A test walks
  the panel and finds no marker view.
- Chip names show as one JSON array, labeled as claims, and are never joined to a controller row.
- Authority grants show sorted. Under each grant a note gives the standing of the controller row holding that grant.
  When no row holds it, the note reads "Not a controller of this pane now".
- `list-panes` is unchanged. A new test lists a pane with and without all three marker kinds and finds equal records.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check`, `make build` | pass |
| `make test-package-select PACKAGE_TESTS='WindowKitTests'` | pass, 203 s |
| `make test-app-select UI_TESTS='PaneInspectorUITests MarkerUITests'` | 41 tests, pass, 319 s |
| fix round: fmt, lint, check, marker, inspection, and listing classes | pass |

Scope: as planned. `launchInspecting` took an `environment:` parameter instead of hoisting a shared helper, so no
shared UI helper changed and the full suite was not needed.

The implementer viewed the capture. An expanded second tab lists "Marker: runEnded" and its actions. The pane-level
section reads none, and no indicator appears.

### Best guesses

These are tagged in the Decision Log:

- Tab markers need no new mask bit.
- The pane-level markers get their own section. This one is tagged as an addition.
- Raw words only, with no indicator.
- Claims stay apart from verified identities. This one is tagged as an addition.
- The actions field is shown only for kinds that can have actions.

### Review

- Reviewer: no blocking issues. Fixed:
  - The pane-level section is now tagged as an addition, and M5's bullet covers it.
  - The note "published earlier" claimed more than the join knows, and was removed.
  - A test comment overstated what its test checks.
  - Two amendment markers for one edit became one.
- adr-impact: consistent with ADR-13 and ADR-14. It is also consistent with ADR-15 and ADR-17, which are proposed.
  - ADVISORY, ADR-17: the panel shows a marker's raw kind word, not the badge's wording. That is deliberate, but if
    ADR-17 is accepted, raw words become a second name for the same marker.

## Row review

Commit: "Bring UTERM-048's notes in line with the built inspector".

- Reviewer: no code defect, and every M2-M5 check is met. These proposal fixes were made:
  - The queue note still said M2 waited on two bug fixes. Removed.
  - The ADR candidate named its mechanism. It now names the invariant.
  - The "Floating panel" decision is the user's, and its line says "Only pick mode installs an app-level key monitor,
    and only for Esc". M3 built a `sendEvent` gate, not a monitor, and the gate also owns pick mode's mouse events.
    The line stays as written. A `**Pending override:**` line beside it recommends "Only pick mode intercepts input
    app-wide, and the only key it takes is Esc". The user rules on it.
  - The closed Risks entry now quotes its original "event monitor".
  - An over-long line was rewrapped.
  - The overlay amendment now states the bullet's earlier conditional form.
  - PLAUSIBLE, accepted: every read builds host fields for every tab, collapsed ones included, so the poll's work
    grows with the tab count. Applet sections are read only for open tabs, and every field is capped. As built and the
    Decision Log record this.
- adr-impact over the row: consistent with ADR-02, ADR-03, ADR-04, ADR-05, ADR-06, ADR-07, ADR-08, ADR-13, ADR-14, and
  ADR-18.
  - ADVISORY, ADR-17, which is proposed: the panel's raw marker words. The proposal now records why they are raw on
    purpose.
  - ADR candidates are noted for the final report: the app-wide input gate, which is already recorded as Undecided,
    and the inspection contract as display-only.
- No code changed, so no tests ran.
