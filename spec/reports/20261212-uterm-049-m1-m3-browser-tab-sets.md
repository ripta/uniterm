# UTERM-049 M1-M3: save and open browser tab sets

Date: 2026-12-12. A `/work-queue next 3` run, row 3 of 3. The run state is in
[the first row's report](20261212-uterm-006-m5-exec-driver-reads.md).

The row adds tab-set files to the browser: Save Tabs As in three formats, opening tab files back into a pane, then a
program's save and open.

Check scope for each milestone: `make fmt`, `make lint`, `make check`, the full `caffeinate -dimsu make test-package`,
the UI test build, and the UI classes the plan names for the milestone.

The UI runner could not start at any point in the row before this one. Each attempt reported "Timed out while enabling
automation mode" after 61 seconds. The row tries its UI classes again at each milestone.

The runner started again at 11:39, after the user re-authorized it.

## M1: save tabs in three formats

Commit: "Save a browser pane's tabs as a tab set, a URI list, or bookmarks".

Save Tabs As writes the pane's tabs as a uniterm tab set, a `.uris` list, or a bookmark HTML file. The codec is pure
and lives in `BrowserModel`. The save panel request that returns a content type moved to AppletKit, and the map viewer
uses it too. `App/Info.plist` exports `dev.uniterm.tabs` and `dev.uniterm.bookmarks-html`, and imports
`dev.uniterm.uri-list`.

### Checks

- `make fmt`, `make lint`, `make check`: pass.
- `caffeinate -dimsu make test-package`: 7,198 tests, 0 failures, before the review fixes.
- After the review fixes: `BrowserModelTests`, `AppletCatalogTests`, and `BrowserTabSaveTests`, 265 tests, 0 failures.
  The fixes changed comments, the proposal, and two retired tests, so the full suite did not run again.
- UI test build: succeeded.
- `BrowserUITests`: 17 tests, all passed, at 11:39. The run held six classes owed from the row before, on the same
  tree. No crash report is newer than the run.
- `proposals.py check`: nothing on UTERM-049. `proposals.py freeze`: clean for this row.

### Screenshot

`browser-save-tabs-panel`, viewed. It is the system's save panel, as a sheet on the window. File Format reads
"uniterm Tab Set", the name is `Tabs.uniterm-tabs`, and the message reads "Save the tabs of this browser pane".

### Best guesses

- The selected tab's key is `selected`, an index from zero. It rests on M2's check wording. The v1 shape is
  top-level `type`, `version`, `selected`, `tabs`, and entries with optional `url` and `title`.
- The bookmark format is an exported type, `dev.uniterm.bookmarks-html`, that conforms to `public.html` and claims no
  extension. The save writes `.html` itself. If wrong, a `.html` file could resolve to it; a plist test pins that it
  claims no tag.
- `dev.uniterm.uri-list` is imported in M1, not M2, since the save panel needs the type. It conforms to
  `public.plain-text`, which no applet claims.
- The panel starts in the browser's downloads folder, since a browser pane has no current directory.
- A pane closed during the write still gets its outcome, in the window's status bar. This goes past the map viewer's
  save, which drops it. The M1 check is amended to say so.

### Review findings

- M1 `DONE` with the screenshot check unmet: dismissed. The UI class ran and passed after the review started. The
  Safari and Firefox import is left to the user, as the plan says.
- The check claimed the map viewer's save still alerts after a close: fixed, by amending the check.
- The keys `tabs` and `title` were recorded nowhere: fixed, in the Decision Log.
- `testTheTabSetVersionAndTagAreTheFormatsOwn` could not fail on its regression: retired. The golden test pins both.
- `testAnHTMLFileStillResolvesToTheSystemsHTMLType` read this machine's Launch Services database: retired. The
  plist test owns the contract.
- Four comment and As built format findings: fixed.
- Trace, a notice lost when the window closes during the write: confirmed by trace, not reproduced. Filed, not fixed.
- ADR check: no confirmed conflict. One plausible point is under "Left to the user".

### Bugs found

- A map save that fails after its pane closed says nothing. Filed as
  `spec/bugs/20261212-a-map-save-that-fails-after-its-pane-closed-says-nothing.md`.
- A tab save that ends after its window closed says nothing. Filed as
  `spec/bugs/20261212-a-tab-save-that-ends-after-its-window-closed-says-nothing.md`. The proposal's check, As built
  block, and Decision Log say the outcome is dropped in that case.

Both need the same design call: where a save's outcome shows once its pane or window is gone.

### Left to the user

- The bookmark file imports into Safari and Firefox with its titles.
- The tab-set file carries `"version": 1`. The External Versions rule keeps external versions at 0. The proposal's
  2026-11-27 entry says this file's version is not an external one, so the run left it.
- `.uniterm-tabs` files open in the data viewer until M2, since the type conforms to `public.json`.

### ADR candidates

None.

### Lookahead

The M2 plan was written during this review. It wrote nothing. Its ambiguities go to M2 as best guesses. It raised one
risk for the user: with no tab ceiling, a 32 MiB file of empty entries could make about 10 million tabs.

## M2: open tab files back into a pane

Commit: "Open a tab set or a URI list into a new browser pane".

A `.uniterm-tabs` file and a `.uris` file open into a new browser pane beside the origin, from File > Open, a drop,
Finder, the Dock, and `uniterm open`. Only the selected tab loads. A file past 15 tabs asks first.

- The reader is in `BrowserModel`. It keeps every address as written, and the scheme policy decides at load.
- An applet type can register a prepare step in a table beside the factories. The router reads off the main thread,
  asks the step's question, then builds the rest once the user confirms. Every router path goes through it.
- `RegularFile.read` reads at most the limit plus one byte, for every caller.
- A file drop on a browser pane's tab bar or toolbar opens through the router as one batch.
- Waiting `uniterm open` requests are bounded at 16.

### Checks

- `make fmt`, `make lint`, `make check`: pass.
- `caffeinate -dimsu make test-package`, after the review fixes: 7,243 tests, 49 skipped, 0 failures.
- UI test build: succeeded.
- UI classes at 13:17, before the review fixes: `FileOpenUITests`, `LaunchServicesOpenUITests`, `ScriptOpenUITests`,
  `BrowserUITests`, 38 tests, all passed. No crash report is newer than the run.
- `proposals.py check`: nothing on UTERM-049. `proposals.py freeze`: clean for this row.

The scope ran as planned. The changed files went past the plan's list into `AppletKit/Applet.swift`,
`WindowKit/PaneStatusHost.swift`, `MainWindowController+Links.swift`, `RoutedOpener+Route.swift`, `Package.swift`, and
package test fixtures. No shared UI test helper changed, so the UI scope did not widen.

### Unowned failure

`BrowserInspectorTests.DebuggerTests.testAStepPausesAgainInTheSameEpisodeWithoutRestartingTheDeadline` failed once, in
the second of three full package runs, at `DebuggerTests.swift:712`. It waited 20 seconds for a pause notice and saw
only `breakpointResolved(breakpoint: 1, line: 2, column: 2)`. It passed in the first and third full runs, and its
class passed alone, 15 of 15. The milestone touches no inspector code. The cause is unknown. It is not in
`spec/flaky-tests.md` yet.

### Screenshots

All viewed.

- `tab-file-threshold-sheet` and `script-open-tab-threshold-sheet`: "Open 16 tabs?", the file's name, eight
  addresses, "and 8 more", "Open 16 Tabs", and Cancel as the default.
- `tab-set-opened-beside-terminal`: a three-tab browser pane beside the terminal, the file's selected tab selected.
- `browser-opened-tab-file`: the visited tabs show their pages, and the address bar shows the selected tab's address.

### Timing

Debug build, gated test.

- 32,337 addresses near 1 KiB each: read 60 ms, trees 11 ms, pane build 473 ms, first tab 51 ms.
- 863,217 short addresses: read 0.72 s, trees 0.28 s, pane build 7.7 s on the main thread, first tab 0.19 s.

### Best guesses

- `dev.uniterm.uri-list` conforms only to `public.plain-text`. A drift test checks no applet claims it or a type
  above it.
- "A drop on a pane" means a browser pane's tab bar and toolbar. The page keeps WebKit's own drop, so page uploads
  work. The check is amended.
- Each tab file in a batch makes its own pane.
- The prepare step is registered in a table, not on the type declaration. "Bounds on opening a file" is amended.
- The bound on waiting questions: queued plus running program opens are capped at 16. A command past it is refused
  as busy before any question. An open the user has just allowed is queued past it, on the script path and the
  Launch Services path alike, since it waited on the user's own answer.
- A script's `open-file` of a tab file is refused until M3.
- A missing `selected` is 0. A known key of the wrong type refuses the file. A null or empty `url` is a blank tab.
- Both new document types take rank Alternate.
- Sheet wording, as the screenshots show.

### Review findings

- The bound refused only after the user clicked Allow: fixed, test first.
- A sheet address was cut by character, so stacked combining marks passed whole: fixed, cut by Unicode scalar. The
  router's link-refusal message shares the helper and now cuts the same way.
- The Launch Services after-Allow rule was only in As built: fixed, in the Decision Log.
- Comment width and packed doc comments, six places: fixed.
- Note, trees adopted with no check: fixed with a test that compares the canonical tree with the encoder's.
- Note, a cancelled open still built every tab: fixed. Trees are built after Confirm, off the main thread.
- Note, a `version` too large for an integer read as "not valid JSON": fixed.
- Note, a 3-second absence wait in a UI test: fixed with a positive signal.
- Note, raw file names in refusal messages: left. The existing route refusals do the same.
- Trace, the selected tab reads "Browser": not a divergence. A restored tab does the same once an untitled page
  commits. A test pins that the two agree.

### ADR check

No confirmed conflict. Two advisory points, both against proposed ADRs.

- ADR-15: a script's `open-file` of a tab file is refused while the user's open works. M3 replaces the refusal.
- ADR-18 P4: the reader drops unknown keys inside a tab entry. The proposal settles "Readers ignore keys they do not
  know". A tab-set file is a document the user holds, and this build never writes one back over it.

### Left to the user

- A Finder double-click of a `.uniterm-tabs` file, a real Dock-icon drop, a real drag onto a browser pane's tab bar,
  toolbar, and page, and a `.uris` file whose preferred type comes from another app.
- With no tab ceiling, a confirmed open of about 860,000 tabs blocks the main thread for 7.7 seconds, and a 32 MiB
  file of empty entries could make about 10 million. The proposal settles "no tab ceiling", so nothing was built.
- No test pins the user load origin at the window level. It rests on `startPendingApplets`.

### Bugs found

None outside the milestone.

### ADR candidates

None.

### Lookahead

The M3 plan was written during this review. It wrote nothing. It raised two risks for the user: a cancelled
threshold sheet spends no budget, so a script can raise it again and again, and a program's save panel reads exactly
like the user's.

### UI classes after the review fixes

- 13:58, `FileOpenUITests` and `ScriptOpenUITests`: 18 tests, 1 failure.
  `FileOpenUITests.testCommandOOpensEachTypeBesideTheTerminalInItsViewer` failed with "the app never asked for an open
  panel". The runner's `[frontmost]` log names the cause. Chrome took the front 0.7 seconds after the test's fifth
  Cmd-O, and WezTerm took it 3 seconds later. The keystroke went to another app. The passing runs show no other app
  in front during the test. Nothing on the Cmd-O path reads the code the fixes changed. No file changed for it.
- 14:02, `FileOpenUITests` alone: 15 tests, all passed. `ScriptOpenUITests` passed in the 13:58 run, 3 of 3.
- No crash report is newer than either run.

## Rebase, between M2 and M3

The user asked for `develop` to be rebased onto the mainline when safe. It ran right after M2's commit, on a clean
tree. There were no conflicts. Git skipped 44 commits that had already landed. Two snip markers the rebase left
adjacent were dropped, and the tree did not change. The rebase brought in `.github/workflows/ci.yml`,
`UITests/MarkerUITests.swift`, and `spec/flaky-tests.md`.

Baseline on the rebased tree, before any M3 edit: `make check` passed, and the full package suite ran 7,243 tests with
0 failures.

## M3: program save and open

Commit: "Let a program save a pane's tabs and open a tab file".

- A program can ask a browser pane to save its tabs. The user's save panel shows, and the program gets a handle. It
  waits on the handle for the outcome, or discards it.
- A script's `open-file` of a tab file opens it the way the user's open does, with the same sheet past 15 tabs.

### Checks

- `make fmt`, `make lint`, `make check`: pass.
- `caffeinate -dimsu make test-package`, after the review fixes: 7,272 tests, 49 skipped, 0 failures. The run before
  the fixes had 48 skipped. The extra skip was not identified.
- UI test build: succeeded.
- UI classes at 15:16, before the review fixes: `BrowserRemoteUITests`, `ScriptOpenUITests`, `BrowserUITests`,
  `MapViewerUITests`, 55 tests, all passed.
- UI class at 15:53, after the review fixes: `ScriptOpenUITests`, 5 tests, all passed. No UI test file changed in
  the fix round.
- No crash report is newer than either run.
- `proposals.py freeze`: clean for this row.

The scope widened by two UI classes. The milestone rebuilt the shared save panel, which the user's Save Tabs As and
the map's Save As both use. `BrowserUITests` and `MapViewerUITests` cover those. The changed files went past the
plan's list into `BrowserServices.swift`, `BrowserCapabilities.swift`, `BrowserApplet+RunEnd.swift`,
`BrowserApplet.swift`, and package test support. No shared UI test helper changed.

Package suite time: 1,072 seconds before the milestone, 1,071 after, with 25 more tests.

### Screenshots

All viewed.

- `browser-program-save-panel`: the program's panel is the user's, with the same message and File Format control.
- `browser-program-save-discarded`: after `discard-save` the panel is gone and the pane is as before.
- `script-open-file-tab-threshold-sheet`: the same "Open 16 tabs?" sheet as the user's open, Cancel as the default.

### Best guesses

- A waiting `wait-save` whose save ends fails with a new applet error code, `ended`. It reaches a script as
  ScriptWire's existing `ended` kind. It lands in place at version 0, and no external version moves.
- The cap of 32 handles counts per connection, across panes.
- Outcomes are `saved` with the path, `cancelled`, and `failed` with the message the user saw. Nothing to store and
  a file past 32 MiB are both `failed`.
- `wait-save` takes no timeout.
- The tab-file open spends one opening turn. With a sheet, it spends the turn when the sheet shows, and a cancel
  keeps it spent. With no sheet, it spends at the make. This reverses the first guess, that a cancel spends nothing.
  The review and the ADR check both found that a script could then raise the sheet without limit. ADR-14 P15 asks
  for a bound on how often a program claims attention.
- A second script open while a sheet is up in the window gets the existing "waiting for an answer" refusal.
- A revoke while the sheet is up leaves the sheet. The answer meets the re-check and makes nothing.
- The opened tabs are not controller tabs.
- A malformed tab file is `refused`, with the reader's message.
- The program's save panel uses the user's message. A user may not see that a program raised it.
- A pane close tells the applet before the exec driver hears of it, so a waiting `wait-save` ends as `ended`.
- With no window on screen, `save-tabs` fails and shows nothing. An app-modal panel would block the main thread.
- The powers are checked again after the off-main build step, since it is a later wait than the sheet.

### Review findings

- A cancelled sheet spent nothing: fixed as above, test first.
- The "late answer writes nothing" test could not fail: fixed. The fake panel keeps the real completion, and the
  tests fail with the guard removed.
- The As built block listed symbols and run details: rewritten.
- A wide comment with a comma splice, and a stale doc comment: fixed.
- Note, path-read was not checked again between the route and the read: fixed, with a test.
- Note, a repeated inline comment and a sentence on the wrong type: fixed.

### ADR check

No confirmed conflict. One plausible conflict with ADR-14 P15, the same sheet point, now fixed. Everything else is
consistent, including ADR-13 on versions and ADR-14 P8 and P11.

### Left to the user

- The program's save panel reads exactly like the user's.
- The real dismissal of the panel is proven only by the discard UI test.
- A pane moved to another window while a program's panel is up is not handled as a close. The sheet blocks the
  window, so the risk is low.

### Bugs found

None outside the milestone.

### ADR candidates

None.

## Row review

Commit: "Correct comments and proposal text the tab-set review found".

The review found no correctness or security failure in how the three milestones fit together. One write at a time
holds across the user's save and a program's save. The script's open reuses the user's read, ask, and build steps,
with no second code path. Nothing of the M2 refusal is left behind. `docs/scripting.md` matches the build.

### Findings

- A doc comment stated the wrong order for a run's end: fixed.
- Two save doc comments went stale once a program could save: fixed.
- A sentence on the router's read described its caller: cut.
- "The extension and the type identifiers" had no "Decided by" line: added.
- The M3 As built block stated a plan for the UI classes, not their results: fixed.
- The M3 check on the opening turn still named the older timing: amended.
- The decision "A program saves tabs through the user's save panel" says the command shows the user's panel. The
  build fails and shows nothing when the pane's window is not on screen. The user confirmed parts of that decision in
  November, so its text is untouched. It carries a Pending override line with the run's best guess. `proposals.py
  check` reports the override as unanswered, and it stays for the user.

### Notes left to the user

- A script's tab-file open in a minimized window can raise an app-modal "Open N tabs?" question, as the user's open
  does. `save-tabs` refuses the same case. The two differ.
- The 2026-12-12 Decision Log entry on the off-screen window is not tagged `override pending`.

### ADR check

No confirmed conflict. The sheet fix is confirmed in the final code.

- The tab-set file writes `"version": 1`. The check reads this as a plausible clash with the External Versions rule.
  The proposal's 2026-11-27 entry says the format's version is not an external version. Left as built, for the user.
- ADR-18 P4, advisory: the reader drops unknown keys inside a tab entry.
- ADR-16, advisory: the open's reply names the new pane and its first tab, not every tab.
- ADR-08: the pane build after a confirmed sheet runs on the main thread, bounded by the 32 MiB cap.

### Checks

`make fmt`, `make lint`, `make check`: pass. No test suite ran, since the fixes are comments and prose.

## A flaky test fixed during the row

Commit: "Count the debugger deadline from the pause, not from its timer's first turn".

The unowned failure in M2 has a cause. The deadline that resumes a paused page counted from its timer task's first
turn, not from the pause. The test moves its clock right after the pause. When the clock moved first, the deadline
never fired. A new test forces that order. It failed before the fix with the sighting's text, and passes after. The
full package suite ran 7,273 tests with 0 failures. The entry in `spec/flaky-tests.md` stays under Potential with no
Count line, since the one sighting was local.

The recover step's cleanup timer uses the same pattern. Nothing has failed from it, so it was left.

## Final review of the run

Range: the whole run, all three rows, 19 commits at the time of the review.

Commits: "Leave a closing image pane's driven load out of the grant's end" and "Correct what the final review found
in the open-file help, the docs, and two proposals".

The rows fit together. `open-file` is coherent for every file type after all three rows. Pane close orders the save
ends before the driver teardown. No ADR file changed in the range, so no ADR needed review.

### Findings

- The `open-file` help text in Janet was stale after the tab-set work: fixed.
- `docs/scripting.md` said a missing power is `:refused`. A missing pane-control is `:not-found`: fixed.
- The nearest-pane proposal's As built held claims the tab-set work made false, and "Not run" lines for UI classes
  that ran: corrected as corrections of fact.
- "Bounds on opening a file" carried one "Decided by" line, the agent's, over a section that holds the user's
  2026-11-22 direction. It is split. "A file past the tab threshold asks first" is the user's. The threshold of 15,
  the prepare step, and the read bound stay the agent's.
- Plausible, then confirmed by a failing test: closing an image pane while a driver lists a folder into it posted
  "The driver's read grant ended" for the pane the user had just closed. Fixed. The image viewer lets go of each
  tab's driven load as the pane closes. A second test checks that a real grant end still posts its notice.
- Note, `uniterm open` can be refused as busy, with exit 77: documented, in the docs and the usage text.
- Note, how a driver's waiting `wait-save` ends when its read grant ends: documented, and see the bug below.
- Note, a helper's doc comment described its caller: trimmed. The adapter digest and the WebKit record moved with it.

### ADR check

- ADR-05 P1, confirmed conflict. P1 lists the applet lifecycle events as start, willQuit, and close. The run added a
  fourth event the host sends, as a pane is about to close. The browser uses it so a waiting `wait-save` ends as
  `ended`, and the image viewer now uses it for the fix above. The tab-set proposal records the deviation. No ADR
  was edited. Whether to amend ADR-05 is the user's call.
- ADR-18 P1, weak advisory: the tab-set reader refuses a whole file for one wrong-typed entry.
- ADR-15, advisory: a program's ambiguous file fails where the user's open shows a chooser, and `save-tabs` is
  refused as busy while a question is up.

### Checks

- `make fmt`, `make lint`, `make check`: pass.
- Full package suite: 7,275 tests, 48 skipped, 0 failures. Two small edits came after it. The classes that cover
  them, `ExecDriverReadTests`, `ImageViewerControlTests`, `ScriptOpenCommandTests`, and `ProgramBudgetDocsTests`,
  ran after: 88 tests, 0 failures.
- WebKit smoke check: passed. UI test build: succeeded.
- UI classes at 17:18: `ScriptOpenUITests`, `ScriptRunUITests`, `ImageViewerUITests`, `ExecPaneUITests`, 43 tests,
  all passed. No crash report is newer than the run.
- `proposals.py check`: four unanswered Pending overrides, on UTERM-048, 049, 052, and 053.
- `proposals.py freeze`: two additions to the tab-set proposal show, the ADR Deviations section and the split-out
  decision. Both are this review's fixes. The freeze has no form for an added section.

### Bugs found

- Fixed: the stray grant-ended notice on an image pane's close, in "Leave a closing image pane's driven load out of
  the grant's end".
- Filed: `spec/bugs/20261212-a-drivers-wait-save-fails-as-refused-when-its-run-ends.md`. Traced, not reproduced.
  Its fix changes the dispatcher's order for every applet, which is a design call.

### Left to the user

- Amend ADR-05 P1 for the new event, or not.
- The Pending override on a save asked for while the pane's window is off screen.
- The tab-set file's `"version": 1` against the External Versions rule.
- The type chooser has no production caller.
- The two freeze additions above.

## Close of the run

- UI classes at 17:27, on the final tree: `FileOpenUITests` and `LaunchServicesOpenUITests`, 17 tests, all passed.
  They had not run since M3 split the shared prepare step. No crash report is newer than the run.
- The last full package run predates two small edits, a usage-text paragraph and one widened test assertion. The
  classes that cover them ran after.
- Filed: `spec/bugs/20261212-the-webkit-record-of-a-deep-profile-differs-between-runs.md`. Two smoke runs of the
  same code wrote different outcomes for one profiler measurement, and the second is the one committed.
- `proposals.py freeze` on the final tree shows the split-out decision "A file past the tab threshold asks first"
  with origin `row`. The run wrote its "Decided by: user" line, from the 2026-11-22 Decision Log entry. The user
  should confirm it.
- The run was rebased once, at the user's request. No commit was pushed.
