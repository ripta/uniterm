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
