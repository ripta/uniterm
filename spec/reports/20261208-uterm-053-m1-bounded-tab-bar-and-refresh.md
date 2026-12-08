# UTERM-053 M1: bounded tab bar and refresh

Third row of the `/work-queue next 3` run of 2026-12-08. The run's state and its planning notes are in
`20261208-uterm-029-m1-m3-presentation-extras.md`.

The row starts after the commit "Finish the browser description work, and pass the tab bar's timing on".

## Best guesses from the plan

- The tab-set checks pass to UTERM-049. No tab-set open exists yet. The 10,000-address open and the 32 MiB timing
  are a note for UTERM-049 in the As built block. The held-tabs splice check stays.
- The show-menu check stays in M1, since UTERM-042 M2 has landed.

## Findings before M1 started

A planner read the code for M1.

- The proposal would move the saved-state revision in the refresh's declared change. UTERM-052 M2 moves it at the
  write, in property observers, after a lost save on the pop-up path. M1 keeps it at the write. The decision is the
  user's, so the proposal carries a Pending override and the user's text is unchanged.
- The deviation's "7 ms for 10,000 tabs" covers tab objects alone. UTERM-052 M2 measured 1,379 ms for the whole
  restoring init, most of it the bar's first update.

## M1: Bound the bar and the refresh

Commit: "Window the tab bar, and bound the browser's refresh by the change".

### What was built

- `AppletTabBar` is windowed and pooled. Frames are arithmetic. The bar binds only the tabs in view, and guarded
  setters skip unchanged values.
- `AppletTabList` reads through to its applet's `AppletTabStore`. It is `.owned` or `.following` a store held
  weakly. `AppletTabSnapshot` is the value copy for a reader that holds one.
- The bar vends one accessibility element per tab, keyed by tab ID and built on first query. Press, show-menu, and
  the marker children act by ID. Item views are hidden from accessibility.
- The browser has one `splice` writer for every insert and remove, an ID map, stored positions, group member sets,
  and a refresh that takes a declared change. Owner changes go through a per-tab setter with an owner index.
- The terminal and questions applets each keep one long-lived store, updated in place.

### Numbers

The 1,000, 10,000, and 50,000 tab timings are in the proposal's Decision Log entry for 2026-12-08. Tab, no-tab, and
selection refreshes are constant in the tab count. The restoring init and a pane-level refresh stay linear, as the
ADR-08 deviation declares. The restore's tab objects measured 35 ms at 10,000 tabs in a debug build, against the 7 ms
the deviation quotes. That figure is a Pending override.

Reproduce the numbers with `UNITERM_BROWSER_TAB_COST=1 make test-package-select PACKAGE_TESTS='BrowserTabScaleTests'`.
The scale tests skip without that variable. The bound tests need no gate. Run them with
`make test-package-select PACKAGE_TESTS='BrowserTabBoundTests'`.

### Best guesses during M1

- The 1,000-opens check runs 200 opens. A 1,000-open run passed the 120 s test limit in a debug build, and the
  counted work is linear in both.
- The new-tab button is vended as `NSAccessibility.unignoredDescendant(of:)`. Vended as a plain view from a
  non-view parent, AppKit wrapped it in a second element with the same identifier, and a marker UI test found two.
- A `scriptGroupReads` counter is new. The group-size bound cannot be counted without it.
- The random-sequence drift check has no title change on a page that cannot be stored and no address-only change.
  A tab's record has no setter a test can reach. The check is amended.
- The terminal's working-directory check sits at the applet boundary. The palette search has its own test.

### Review

The reviewer found no must-fix in the save path, the wrong-tab path, or the owner change. The fix round handled:

- A popup tab a run spared got no run-ended marker until its next refresh. `endRun` now reports the tabs it marked.
  `BrowserRunEndTests.testASparedPopUpShowsTheRunEndedMarkerAtOnce` failed first.
- The terminal and questions applets rebuilt their list on every read, so their accessibility elements were
  recreated on each title or selection change. Each now keeps one store. Both element-identity tests failed first.
- Eleven M1 checks had no test. Each has one now. Checks that say 10,000 tabs run at 10,000.
- The user's "one record choke point" decision had been reworded in place. The original sentence is restored, and
  only the Pending override stays.
- A pooled item whose close button held focus stayed bound at a stale frame after its tab left the window. It is
  now released, and the window takes the keyboard.
- Test counters are narrowed to `package` or internal access.

The ADR check found no conflict and recommended no new ADR. Four per-tab scans were not in the ADR-08 deviation
list. Each caller was traced. None runs per tab event: each runs once per command, per question, per pane close, or
per inspection read. They are listed under ADR Deviations as a best-guess note.

### Row review

The row review found no must-fix. Two should-fix items were done.

- The close-by-ID check had one assertion on the item's `tabID`. Two tests now fire the reused item's close control
  after a tab is inserted before it. `AppletTabBarWindowingTests` asserts the bar's close callback names the inserted
  tab. `TerminalAppletTests` closes the inserted terminal tab through the bar and asserts that tab's session closed and
  the shifted tab stayed. Each failed against a temporary break that made the close name the ID the item first held, then
  passed with the break removed.
- `AppletTabStore.reconcile` now has a precondition that its IDs are unique, beside its non-empty precondition.
- UTERM-053 M1's two checks that pass to UTERM-049 were missing there. Both are now UTERM-049 M2 checks, amended in
  place with a Decision Log entry. UTERM-049 is `accepted`, so it is not frozen.
- The row closed: UTERM-053 is `implemented`, and its queue row moved to `history.md`.

### Checks

- `make fmt-check`, `make lint`, `make check`: pass.
- Full `make test-package`: pass, after the fix round.
- The coordinator's rerun of 14 touched classes: 422 tests pass.
- `make test-app-select` over `TabsUITests`, `MarkerUITests`, `QuestionsUITests`, `TerminalUITests`,
  `CommandPaletteUITests`, `PaneInspectorUITests`, and `LayoutUITests`: pass, after the fix round.
- Before the fix round, `BrowserUITests`, `BrowserPageUITests`, and `BrowserRemoteUITests` also passed.

### Three palette failures that were not this milestone's

Three `CommandPaletteUITests` foreign-row tests failed on the first UI run. The owner was the earlier commit "Read
and decode the layout off the main thread at launch". A restored window became key as it showed, AppKit gave the
keyboard to another pane, and the focus mark followed. One failing layout had no browser pane. The fix, "Keep a
restored window's saved focus when it opens into an active app", was already merged upstream and was cherry-picked
onto this branch. The three tests pass with it.

### Left to the user

- A manual VoiceOver session, to record whether VoiceOver reads the bar's children by range.
- Two Pending overrides on UTERM-053: the 7 ms restore figure, and where the revision moves.
- The ADR candidate the Decision Log records: a read-through list that follows its applet's store weakly, with value
  snapshots for readers that hold one, as the contract every applet's tab list follows. The ADR check declined it. It
  is not written.
- The wall time of 1,000 live web views. A 1,000-open run passed the 120-second package-test limit in a debug build.
  The cause looks like WebKit's own cost, and it was not traced.
