# UTERM-018 M3-M5: open in the nearest capable pane

Date: 2026-12-12. A `/work-queue next 3` run, row 2 of 3. The run state is in
[the first row's report](20261212-uterm-006-m5-exec-driver-reads.md).

The row moves the remaining opens onto the nearest-pane walk: files from Finder, the Dock, and File > Open, then
terminal clicks, then a script's or controller's file open.

Check scope for each milestone: `make fmt`, `make lint`, `make check`, the full `caffeinate -dimsu make test-package`,
the UI test build, and the UI classes the plan names for the milestone.

## M3: files from Finder and File > Open

Commit: "Open the user's files as tabs in the nearest pane that takes them".

A file the user opens from Finder, the Dock, File > Open, or Open With now walks to the nearest pane of its applet and
lands there as a tab. A batch groups its files by applet and walks once per group. A group with no pane gets one new
pane holding its files as tabs. The type choosers ask first, then the confirmation, and nothing opens before both. The
confirmation counts tabs and new panes. No viewer code changed. Delivery uses the existing tab-adding calls.

### Checks

- `make fmt`, `make lint`, `make check`, and the UI test build: pass, after the last edits.
- `caffeinate -dimsu make test-package`: pass, 7,121 tests, 0 failures, 48 skipped, about 17 minutes. It ran twice,
  once per round of edits.
- `make test-app-select UI_TESTS='FileOpenUITests LaunchServicesOpenUITests OpenPanelUITests ScriptOpenUITests'`:
  pass on the tree before the review fixes, 18 tests, 128 seconds.
- The same UI run after the review fixes did not start. The runner reported "Timed out while enabling automation
  mode" after 61 seconds, and no test ran. The four classes are recorded as not run on the committed tree. The review
  fixes changed one UI test, by adding a screenshot, and one behavior the UI tests reach: the confirmation's title now
  counts only the files that would open. The run tries these classes again with M4's UI run.
- Crash folder after each UI run: no report newer than either run's start.
- The coordinator has not viewed a screenshot of the new UI test. The first run attached none, and the second did not
  start.

Scope: the plan's list. The changed files went past the predicted paths in `AppletCatalog/BuiltInApplets.swift`,
`App/AppDelegate.swift`, a new `WindowKit/RoutedOpener+Walk.swift`, and tests in `ScriptRuntimeTests` and
`MapViewerAppletTests`. The full package suite covers them, and no shared UI test helper changed, so nothing widened.
No reach check ran. The package suite ran in full, and the project's Test Scope rule keeps the UI run to the classes
that test the change.

### Tests

- `NearestOpenTests`, new: tabs in order in the one viewer, two types to the nearest pane of each, a saved choice with
  no pane, a group with no pane, groups with no room, folders, a new group pane never joining a controller group, the
  questions' order and counts, the sheet wait, a Finder open, Open With, and the placement of a new pane. Two tests pin
  what does not walk yet: a program's open, and a terminal click.
- Two catalog tests. One holds three facts together for every shipped applet: the walk takes a file in place, the
  applet adds tabs, and the applet is in the list the confirmation counts from. The other holds every applet that
  declares a scheme to opening a URL as a tab.
- A map test: a routed open over unsaved pins adds a tab, asks nothing, and leaves the edited tab as it was.
- A regression test, seen failing first: the question counts only what would open, and a decline still posts the
  refusals.
- `FileOpenUITests`: one new test and three updated.

### Review findings

- Reviewer: no correctness or security finding in grouping, order, selection, focus, window choice, authority, or
  spending.
- Reviewer: the placement of a new pane had no test through the walk's entry point. Fixed with five tests.
- Reviewer: "Sources" did not name Open With and Clear Saved Choice. Amended in place, with a Decision Log entry.
- Reviewer: the defensive fallback was missing from the Decision Log. Added.
- Reviewer: a stale doc on `open`, a ragged and ambiguous help line, a test-only export, and repeated comments. Fixed.
- Reviewer note, traced and confirmed: the question's title counted refused files, and a decline dropped the
  refusals. Fixed in the walk. A program's open asks before any path is read, so it has no refusals to drop, and it
  stays as it is.
- Reviewer note, traced: no test added a tab over a dirty map through the call the walk makes. Added. The behavior was
  already right.
- Reviewer notes left as they are: production builds the router with no type chooser, so the chooser checks are
  proven on fixtures only. A third copy of the sheet loop sits in `WindowScripting.swift` and predates this change.
  The markers in UTERM-015's M1 checks run on from their bullets, and fixing that means touching frozen text.
- `adr-impact`: no conflict. Consistent with ADR-02, ADR-05, ADR-14, and ADR-17. Advisory on ADR-15, which is
  proposed: a program's open and the user's open now differ until M5.

### Best guesses

All are in UTERM-018's Decision Log.

- Open With and Clear Saved Choice walk too. If wrong, Open With goes back to a new pane.
- A program's open does not walk or group until M5. That covers an allowed Launch Services sender and
  `uniterm open`. Each file keeps its own new pane. The plan expected `uniterm open` to change. The implementer left
  it, since "Scripts and controllers" says a program's open never walks and M5 owns where it lands. The help text now
  describes the placement it has. If wrong, program batches group into tabs, and their approval question changes.
- "Takes a file as a tab" means `SourceReplacing`.
- Choosers ask before the confirmation, so its counts are exact. The router reads the user's own batch's paths
  before the confirmation.
- The confirmation counts new panes from a static catalog list, held to the applets' real behavior by a test.
- A single file with no capable pane opens beside the origin. A batch's group pane splits the largest pane.
- A pane the walk finds that cannot add tabs gets no file, and its group opens a new pane. No shipped applet hits
  this.

### Left open

- After a declined batch, the summary reads "2 of 13 files were not opened", though none opened. The refusals are
  named correctly. A new sentence is a wording call the run did not make.

### Bugs found

None.

### ADR candidates

None.

### Left to the user

- A real Finder open and a real Dock drop, one file and a batch, landing as tabs in the nearest viewer.

### Lookahead

A read-only plan for M4 was written during this review. It changed no file.
