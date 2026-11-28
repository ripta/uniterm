# UTERM-042 M1-M3: actions for tabs and their markers

Started 2026-11-28, as the second row of a `/work-queue next 8` run. The run's state is in
[the UTERM-023 M1 report](20261128-uterm-023-m1-the-command-starts-clean.md). Every commit is in this repo, on
`agent/petunia`.

The row depends on UTERM-041 M2, which is DONE. Its base is "Move UTERM-023 M1's finished row to history".

## Best guesses from the plan

- M1 asks for a failing test first of `20261121-revoked-controller-stays-on-badge`. That bug was fixed on 2026-11-22,
  so its test pins the fix and is recorded that way.
- M2's tab menu is a host-supplied menu provider, per "The menu builds from host state".
- M2's checks that need UTERM-019's unsent-input question or UTERM-062's map Save are tested through the host API
  with fixture applets where the code exists. Otherwise the check moves by amendment to the milestone that builds what
  it needs. A user-decided decision is never reworded.
- A driver's number is its `GroupOwner.id`, unique within its window.

## UTERM-042 M1

### What was built

- A pane's badge lists one "Revoke <name>" item per controller, drivers included. Each item has a reach subtitle and
  sits beside "Revoke All Controllers". The palette lists the same entries for the target pane.
- Revoking one controller ends only its grant, in every window, per ADR-14 P6. A driver keeps its own pane's channel.
  Other controllers are untouched.
- A driver reads "<program> (driver N)" everywhere: the badge, the chip, suspension lines, status producer names, and
  permission subjects.
- "Revoke Controller" is "Revoke All Controllers" in the badge, the palette, and the File menu. Its ID is unchanged.
- An entry whose controller already ended changes nothing and posts a notice.

### Implementer best guesses

- `20261121-owner-end-withdraws-other-owners-launches` cannot happen. A pane belongs to exactly one group's members,
  so `owner(of:)` always names the group whose end releases it. The reviewer traced `PaneTree.releasing` and agreed.
  The nested tests pin the behavior and could not fail first. No owner was added to launch requests. If wrong, launch
  requests would carry their owner. The bug file is still open for triage to close.
- `20261121-revoked-controller-stays-on-badge` was fixed on 2026-11-22. Its test pins the fix. M1's two "a failing
  test shows" checks were amended to say so.
- A driver's reach line names "this window" and its applet type, since windows have no visible numbers.
- The two-driver test uses two slides panes, since no map pane takes a driver yet.
- UTERM-028's "Revoke Controller" mentions stay. One describes UTERM-004's shipped wording. The other is a dated log
  entry.

### Review

- Reviewer: no correctness or security defects.
  - PLAUSIBLE, fixed: the nested-launch test never revoked the inner owner from the outer pane. It is now two tests
    that cover both orders.
  - PLAUSIBLE, fixed: the driver test asserted only "this window". It now asserts the full reach line with the type
    name.
  - PLAUSIBLE, fixed: a driver in another pane read "Its grant ends everywhere" after "in this window". It now reads
    "Its grant ends in every window." The fallback with no type reads "Driver in this window."
  - CONFIRMED, fixed: two comments past the wrap width, and a bug link broken across lines in the As built block.
  - Noted: no UI test covers a per-controller revoke entry, since a UI test cannot start a live controller. The package
    tests own that contract.
- adr-impact: consistent with ADR-14 P6, P7, P8, and P11, ADR-17 P1 and P2, and ADR-04. No candidates.

### Checks

- `make fmt-check lint check`: pass. `make build` and UI `build-for-testing`: pass.
- Touched package classes: 190 tests before the review, and 83 after it, all passing.
- `make test-app-select UI_TESTS='PaneControlUITests CommandPaletteUITests'`: the first run had 16 tests and 1 failure,
  `CommandPaletteUITests/testCommandTAfterDismissOpensATabInThePriorPane`. It failed in its first `waitForTerminal`
  (`UnitermUITestCase.swift:221`): no terminal appeared within 15 s of launch, before the palette was shown. That
  path does not run this milestone's code. The test passed alone in 2.7 s. The ordered rerun after the review fixes
  passed all 16 tests. The cause is unresolved. A passing rerun proves nothing, so this is recorded as an unowned
  failure of the launch's first terminal.
- `caffeinate -dimsu make test-package`: 3506 tests, 10 skipped, 0 failures, in 306 s.
- Test cost: the new package tests finish in about 1 s each.

### Left to the user

- A visual check of the subtitled per-controller items on a real controller's badge.

## UTERM-042 M2

### What was built

- Right-click or Control-click on a tab, on a marker inside a tab, or on a pane-level marker opens the tab's menu. The
  click selects nothing. The host builds the menu from published tabs and host state through a new
  `AppletHost.applet(_:menuForTab:)` call, and never waits.
- Close Tab, Close Other Tabs, and Close Tabs to the Right go through one new applet call, `closeTabs(ids:)`, in the
  terminal, browser, and Questions applets. It asks one question that lists each tab's reason. A decline closes none.
  Tabs close from the right, so newest-first reopen restores their places. A set holding every tab answers
  `nothingToClose`, so only Close Tab closes the pane.
- "A question is already up" is its own close result, and every route posts its notice.
- Close Other Tabs, Close Tabs to the Right, and Rebuild Tab are palette commands on the selected tab, with no key.
- Rebuild Tab calls `performMarkerAction` from the menu and the palette.
- A left-click on a marker opens nothing. At the pane level, a transparent cluster view spans the markers and their
  gaps.
- Every item has an identifier and an explicit accessibility label, and answers `accessibilityPerformShowMenu`.
- Every menu item is disabled while a sheet holds the window.

### Amendments

- M2's check that Rebuild Tab goes through UTERM-019's unsent-input question moved to UTERM-019 M3, which builds that
  question. The "How marker-kind actions join the menu" bullet and the map-tab Save sentence in "Which general tab
  actions" were amended to match. UTERM-062 M5 already carries the map check. No user-decided text was reworded.
- ADR candidate recorded as Undecided in UTERM-042's Decision Log: the host owns every tab and marker menu, and applets
  add no items of their own. It cuts across every applet, and nothing outside this proposal states it. The
  adr-impact agent also named the one-call multi-tab close and the shared marker click route. Neither passed the bar,
  since each shapes only this proposal's contract.

### Implementer best guesses

- The bulk-close sets are read when the item is chosen, not when the menu opens. If wrong, they would be captured at
  menu build.
- The applet, not the host, posts the "question already up" notice, so every route has one owner.
- The set question reads "Close N tabs?" and lists up to eight reasons, then "N more tabs would lose work too."
- The three palette commands get no File menu item.
- UTERM-062 will need a three-button question for the map tab's Save, since `AppletConfirmation` has two buttons.

### Review

- Reviewer: no CONFIRMED defects.
  - Fixed: a decision bullet still named UTERM-019's question.
  - PLAUSIBLE, confirmed and fixed: the VoiceOver menu anchored at the top of the unflipped tab item. It now hangs
    from the bottom edge, with a test.
  - PLAUSIBLE, confirmed and fixed: the cluster's 2pt halo swallowed left-clicks on applet pixels outside the markers.
    The inset is gone, with a test. That test was not run against the inset first.
  - Fixed: menu items ran while a sheet held the window. They are now disabled then, with a test.
- adr-impact: consistent with ADR-04, ADR-05, ADR-08, ADR-11, and ADR-17. ADVISORY: whether a deferred `closeTabs`
  reply counts under ADR-11 was not traced. Its reply names the close's outcome, so no failure follows an effect.

### Checks

- `make fmt-check lint check`, `make build`, and UI `build-for-testing`: pass.
- Package classes in AppletKitTests, WindowKitTests, TerminalAppletTests, BrowserAppletTests, and QuestionsAppletTests:
  pass, before and after the review fixes.
- `make test-app-select UI_TESTS='TabsUITests MarkerUITests CommandPaletteUITests'`: 32 tests, 0 failures, before the
  review fixes. `TabsUITests MarkerUITests` after them: pass.
- `caffeinate -dimsu make test-package`: 3543 tests, 10 skipped, 0 failures, in 305 s.

### Left to the user

- VoiceOver speaks each menu item, and VO-Shift-M opens the menu on a background tab and on a pane-level marker.
- Control-click in the real app opens the menu. Both AppKit delivery paths are handled and covered by package tests.

## UTERM-042 M3

### What was built

- The tab menu gains controller sections. Authority items come from the tab's published marker owners, intersected with
  the owners the window grants now. Chip items come from host state. Both share one owner-keyed computation with the
  chip.
- "Go to <name>'s Tab" goes from a controlled tab to the controller's tab. The "Go to Tabs <name> Controls" submenu
  goes the other way, under "This Window" and "Window N" headers. Palette entries cover both directions.
- A go-to resolves its target by window, pane, and tab ID. It selects the tab, raises the window when it differs, and
  then focuses the pane. A gone target or an ended controller changes nothing and posts a notice.
- Drivers are searched in their own window only, since a driver's number is unique only there.
- In a pane with a tab bar, the pane-level chip opens the selected tab's menu. The driver's items ride on that tab.

### Amendments

- "Going to a tab across windows" and M3's go-to check now give the order resolve, select, raise, focus. It was
  resolve, raise, focus, select. The new order never raises a window for a gone target.
- "One item per controller of the tab" now excludes a controller that runs in the tab itself.
- "Panes with no tab bar" now says a bar pane's chip opens the selected tab's menu. This is a work-queue best guess.

### Implementer best guesses

- "Window N" is the window's place in the opening order, taken as the Window menu's order. If wrong, only the label
  changes.
- A controller under both the authority and the chip markers gets one revoke item, in the first section it appears in.
- A driver's go-to target is its pane's selected tab when the menu is built.
- The controlled-tab list uses only tabs with an authority marker. Terminal tabs carry none, so they are never listed.
- A bar pane's chip opens the selected tab's menu, from the reviewer's confirmed gap and the settled "Panes with no tab
  bar" text.

### Review

- Reviewer:
  - Fixed: the go-to order and the own-tab omission narrowed settled text without an amendment. Both were amended.
  - CONFIRMED, built: a driver's chip in a pane with a tab bar opened nothing, against the settled text. The test was
    not run against the old code first. The old closure returned nil for a bar pane.
  - Refuted by trace: a driver's chip could post "already ended" for an adopted group. Drivers are never adoption
    candidates, and a driver group's source is its attachment pane.
  - Fixed: no test proved a go-to never raises a window before it resolves. A recorded raise seam now proves the order.
  - Fixed: a stale doc comment, a dense doc block, duplicate heading identifiers, a "Window 1" fallback, and empty
    window headers.
- adr-impact: consistent with ADR-02, ADR-04, ADR-08, ADR-12, ADR-14, ADR-16, and ADR-17. No candidates. The M2
  candidate still stands.

### Checks

- `make fmt-check lint check`, `make build`, and UI `build-for-testing`: pass.
- Touched package classes: 185 tests before the review, 201 after it, all passing.
- `make test-app-select UI_TESTS='MarkerUITests PaneControlUITests'`: 12 tests, 0 failures, before the review fixes.
  The new `testGoToRunsFromTheControllersTabToItsBrowserTabsAndBack` passed in 13.5 s.
- `caffeinate -dimsu make test-package`: 3558 tests, 10 skipped, 0 failures, in 304 s.

### Left to the user

- VoiceOver reads the controller sections and the submenu, and they look right on screen.

## Row review

- Reviewer, over the row's range: no code defects. One owner-keyed source feeds the badge, the chip, the tab menu, and
  the palette. Every driver name goes through one function. Every M1-M3 check holds at HEAD.
- Fixed, proposal text: an untagged run Decision Log entry, two decisions that each carried two Amended markers, a
  sentence on disabled bulk closes that read wrong after M3, M2 and M1 As built lines that M3 made untrue, and a stray
  blank line in the Decision Log.
- Fixed, code: the "neutralized title, else Untitled" computation was repeated three times. It is now
  `PaletteText.tabTitle(_:)`.
- adr-impact, over the range: no conflicts. Consistent with ADR-02, 04, 05, 08, 11, 12, 14, 16, and 17.

### Row checks

- `caffeinate -dimsu make test-app`: 231 tests, 0 failures, in 1172 s.
- After the row fixes: `make fmt-check lint check` pass, and `TabMenuTests`, `ControllerTabMenuTests`, and
  `ControllingChipTests` pass.
- Crash folder: one `xctest` report at 01:24, from `TabMenuTests.testTheSetIsReadWhenTheItemIsChosen` indexing out of
  range. It came while the M2 implementer was still working, and every later run passes that test. DocumentDecoderHelper
  and ImageDecoderHelper aborts recur once per package suite. They began before this run, at 2026-11-27 23:10, so this
  row did not cause them. They were not traced further.

## Found along the way

- `20261121-owner-end-withdraws-other-owners-launches` cannot happen. A pane is a member of exactly one group, so its
  innermost owner is always the one whose end releases it. The M1 reviewer confirmed the trace. The bug file is still
  open for `/bug-triage` to close.
- The driver chip in a pane with a tab bar opened nothing. Fixed in M3, "Go between a controller's tab and the tabs it
  controls from the menu".
