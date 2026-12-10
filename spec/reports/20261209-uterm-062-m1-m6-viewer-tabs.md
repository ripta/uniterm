# Work-queue run: UTERM-062 M1-M6, viewer tabs

Fourth row of the run that began 2026-12-08. The run state and the held rows are in
[the first row's report](20261208-uterm-068-m1-m4-browser-content-blocking.md). The user added this row on
2026-12-09 and approved a plan addendum for it. The row before it,
[the palette tab work](20261209-uterm-058-m1-m3-palette-tab-work.md), changed how every applet reports its tabs.
This row reports in that form.

Row base: the snip commit after "Mark the palette tab work implemented". The branch was rebased onto
`upstream/main` before the row began. One conflict in `spec/flaky-tests.md` kept both entries.

## Plan for the row

- **M1** is the shared groundwork: read scope and owners per tab, every program command names its tab, a new
  `open` command on the text, image, and map viewers, and sent files kept per tab.
- **M2 to M5** give the data, text, image, and map viewers tabs, one viewer a milestone.
- **M6** is the user's own check in the running app. The run does not do it. It stays `NOT STARTED`, so the row
  stays in the queue and the proposal stays `accepted`.

Check scope: `make lint`, `make check`, `make test-package` each milestone, plus the UI classes of the viewer the
milestone changes, and `LayoutUITests` for restore. M1 runs the full UI suite once, `make test-app`, because it
edits `UITests/UnitermUITestCase.swift`, a shared helper.

## Best guesses from the addendum

- **Captures hide the title of a tab the caller may not read.** UTERM-054 settled this for the day viewers get
  tabs, and no milestone here carries it. It goes into M1. This adds scope the later decision already asked for.
- **Viewers get their own owner contract**, not an amended `CallerOwning`, whose rule ends owners at any change of
  control.
- **"Has tabs" stops meaning "adopts TabOpening"** in the command target check, so a command with no tab sent to a
  viewer is refused.
- **The tab-array payload version is one above each viewer's current version**, written only when a pane holds
  more than one tab.
- **Each Save As panel names the tab it saves** in its message text, in M5.
- **External interfaces change in place at version 0.** The three viewer command schemas gain `open`, replies and
  events gain a tab identity, and `send` stops falling back to the selected tab. Nothing joins the declared-stable
  list.
- **M2 measures memory without real pressure**, by the user's answer. It measures footprint per file, injects the
  pressure signal in tests, and builds the physical-memory backstop. The 20-file observation under real pressure
  is a hand check left to the user.

## M1: Shared tab groundwork and the program boundary

Commit: "Make every viewer command name its tab, and scope reads and owners per tab".

### What was built

- A viewer's commands name a tab. `send` no longer falls back to the selected tab. A command with no tab sent to a
  viewer is refused.
- Viewers have their own owner contract, beside the terminal's and browser's. Give Group and reclaim hand every tab
  to the controller. Enabling or running a pane hands over nothing. A closed tab's owner is forgotten, and a
  reopened tab is the user's. That rule lives in shared code the viewers will call.
- Read scope is judged per tab. List, find, and capture blank the title of a tab the caller may not read.
- The text, image, and map viewers gain `open`. The data viewer refuses a program's tab open and names `send`.
- Replies and events carry a tab identity. The script host keeps sent files per tab.
- The multi-tab pieces are proven on a test fixture that reports through the shared tab store, since no real
  viewer holds several tabs until M2 to M5.

### Checks

`make fmt`, `make lint`, `make check` pass. The full `make test-package` ran 6,705 tests with no failure. The full
UI suite, `make test-app`, passed once on the first build, about 55 minutes. It ran because the shared helper
`UITests/UnitermUITestCase.swift` changed. After the review fixes, which touched no file under `UITests/`, seven UI
classes passed: `TextViewerUITests`, `ImageViewerUITests`, `MapViewerUITests`, `DataViewerUITests`,
`PresentationUITests`, `ExecPaneUITests`, `PaneTreeUITests`.

### Best guesses

- **`open` works only on a pane that shows no file, for now.** M1 said `open` adds a tab and selects it. Each
  viewer holds one tab until its own milestone, so a literal build would replace the document. On an empty pane
  `open` swaps the placeholder for a tab the opener owns. On an occupied pane it is refused, with a message that
  says so. M3 to M5 each carry a check that `open` adds a tab beside a file. The user kept the `open` command on
  2026-11-26, so that decision carries a `**Pending override:**` line, and its text is unchanged. If the guess is
  wrong, `open` replaces the document on an occupied pane until the viewer gains tabs.
- **This departs from ADR-15 for the same span.** A program's `open` is refused where the user's Open replaces. The
  proposal's new "ADR Deviations" section reads `open` as the user's add-a-tab, which has no counterpart on a
  one-tab viewer. ADR-15 is `proposed`, so the conflict is advisory.
- **Viewers get their own owner contract**, as the addendum said.
- **"Has tabs" means the applet addresses tabs**, not that it opens them.
- **A capture draws a blank title for a tab the caller may not read.** No real viewer shows a tab bar yet, so this
  blanks nothing in the app until M2 to M5 each supply their bar.
- **The shared single-tab defaults fail closed.** A viewer with several tabs that forgets to answer per tab gets a
  refusal and a logged fault, not the selected tab's file. This came from a review note, and it was not in the
  plan.

### Review

- The reviewer traced authority and read scope and found no hole. An unknown tab and a tab outside the caller's
  scope get the same refusal.
- Fixed: capture title blanking was built and never called. It is wired into all four viewer captures and tested.
- Fixed: the text viewer's handle-to-tab map grew without bound. A test failed before the fix.
- Fixed: the `open` schema and four refusal messages described adding a tab beside a file.
- Fixed: the Decision Log entry did not quote the prior text of three amended checks.
- Fixed: one wrong sentence in `docs/scripting.md` about reclaiming a group, and two comments.
- Added: tests for find-tabs title blanking, both hand-over sites in the window, and the owner rule on close and
  reopen. Each failed with its guard removed.
- Traced, no bug: the window list's title is a fixed string and never follows a file. A test pins it.
- ADR check: no confirmed conflict. Two ADR candidates the implementer named did not pass the bar.
- `proposals.py check` reports the new pending override as unanswered. Only the user's answer clears it.

### Left open

- `WindowScripting.send` still cancels a viewer's waiting user swap. Each of M2 to M5 removes its viewer's part.
- A pending wait judged by its handle's own tab cannot be reached with one tab. M3 proves it.
- `open` end to end through Janet or an exec driver is proven only at the window layer.

## M2: Data viewer tabs

Commit: "Give the data viewer a tab for each file, and a memory budget for each".

### What was built

- The data viewer holds one tab per file, with the shared tab bar from two tabs up. Open, the Open button, Cmd-T,
  and a drop each add a tab, in order. A drop of several files adds one tab each and selects the last.
- Close, Reopen Closed Tab with sort and filter, and next, previous, numbered, and last-tab selection.
- Each tab has its own notices, owner, and read scope. A `send` names its tab and never selects it.
- A restored pane loads only the selected tab. One tab saves the old form unchanged. Several save the next
  version, with the tab list and the selected index. A change check encodes nothing.
- The memory budget is per file. A shared ceiling at half of physical memory is the backstop. Memory pressure is
  kept as a level. Under pressure, loads stop past a floor and resume when the level returns to normal. A sort
  past its floor is refused with a notice that names pressure.
- At most four files load at once, the selected tab first.

### Checks

`make lint` and `make check` pass on the final tree. The full `make test-package` passed except one test outside
this work, below. `DataViewerUITests`, `LayoutUITests`, and `FileOpenUITests` passed, 43 tests, and
`DataViewerUITests` passed a second time alone. `FileOpenUITests` joined the scope because one of its tests pinned
the data viewer's replace by name. The coordinator viewed the light and dark tab bar captures. Both show three
tabs, the selected one raised, a long name cut with an ellipsis, a close button on each, and a "+" at the end.

### Footprint

`make data-footprint`, on a 36 GiB machine with an optimized build. The charge is the bytes the budget counts.

| File | Rows | Charged | Footprint added | Footprint / charge |
|---|---|---|---|---|
| 8 MiB | 140,000 | 11.6 MB | 12.1 MB | 1.045 |
| 32 MiB | 540,000 | 44.9 MB | 47.4 MB | 1.055 |
| 128 MiB | 2,080,000 | 174.4 MB | 136.8 MB | 0.785 |
| 512 MiB | 8,240,000 | 694.1 MB | 536.3 MB | 0.773 |

The footprint runs 4 to 6 percent over the charge on small files, and about 22 percent under it on large ones.

### Best guesses

Each is a `(run best guess)` entry in the proposal's Decision Log.

- **The backstop is on, at half of physical memory.** A load that reaches it ends with its rows and a notice, and
  does not resume. The user's answer of 2026-12-09 said to build the backstop. Its size and its stop are guesses.
- **A load stopped by pressure resumes by starting over.** It reads the file twice. Parking it would hold a pool
  thread for as long as pressure lasts.
- **Resumes run one at a time, selected tab first.** Many at once could bring the warning straight back.
- **Four loads at once.** Twenty dropped files would otherwise start twenty blocking reads.
- **The saved form holds the selected tab's index beside the tab list.**
- **One unreadable tab entry refuses the whole pane.** The pane's bytes are kept and written back unchanged.
- **Closed tabs are kept 20 deep and ride in the undo state.**
- **A tab the user reopens loads as the user's**, so its warnings show in full. A restored tab first selected later
  loads as restored.
- **A send stopped by pressure before any row** keeps the old table, warns, and does not resume.
- **The app runs the state guard.** The older event rule stays behind an init value, with no setting.

### Review

- Traced clean: read scope per tab, owners, the report drain, and the order of revision and report.
- Fixed: eleven checks had no test that would fail on a regression. Tests were added for capture scope, ordered
  adds, the same file twice, per-tab find and filter, whole-list reports, tab selection, an unselected restored
  tab saving unchanged, a send beside a waiting open, and the other viewers still replacing on open. Two UI tests
  drive the real tab keys and read the saved layout.
- Fixed: one test had moved to the fallback policy to keep passing. The production policy has its test again.
- Fixed: every table session counted as selected in the load gate. A hidden tab's load could start first.
- Fixed: a send started the named tab's record in the selected tab's folder.
- Fixed: the proposal said the charge never falls below the footprint. The table shows otherwise.
- Fixed: a Decision Log entry filed a run choice under the user's answer.
- Not fully done: the implementer removed the guard and saw the test fail for two of the new tests, not for all.
- ADR check: no confirmed conflict. Two advisory notes are in "ADR Deviations", against ADR-18 and ADR-15, both
  `proposed`. Two ADR candidates did not pass the bar.

### Failures not caused by this work

- `DataViewerUITests.testADoubleClickOnALongTextCellShowsItsWholeValue` failed once in the first UI run and has
  passed three times since. It plants one tab, so the fix for the missing tab bar on restore does not explain it.
  No cause was found. The test's failure message now carries tracing, and `spec/flaky-tests.md` has an entry.
- `SessionLeaderSignalTests.testAnOrdinaryProcessCanStopContinueAndEndTheWholeSession` failed once in a full package
  run, at line 194, reading "unreached". It passed alone, 3 of 3. This work touches nothing in that module. It is
  handled as its own change, below the row's milestones.

### Left open

- An untracked scratch directory, `.build-m2/`, of 1.2 GB. The implementer made it and was denied its removal. It
  is not committed.
- Real memory pressure was not observed, by the user's answer. Whether the system reports the return to normal,
  and whether the warning comes before swapping slows the terminals, stay a hand check.

## M3: Text viewer tabs

Commits: "Share the viewers' tab list, container, commands, and saved envelope", then "Give the text viewer a tab
for each file". Two separate commits carry flaky-test tracing: "Name the member and its state when a session kill
reports unreached", and "Say what each window showed when a dock change misses one".

### What was built

- The shared pieces moved out of the data viewer first, with no behavior change: the tab list, the container with
  the tab bar, the tab commands, the kept saved record, the saved tab-list envelope, and the closed-tab list.
- The text viewer is a thin pane over one object per tab. Each tab has its own document, view, web view, file
  watch, loads, notices, find, sidebar, and kept record.
- Handles are per tab, 32 each. A wait is judged by its handle's own tab. Read scope, capture title blanking, and
  owners are judged per tab.
- A program's `open` adds a tab beside the file, owned by the opener, and selects it. The image and map viewers
  keep the empty-pane rule until their milestones.
- One tab saves its own version, 1 or 2. Several save version 3. One bad entry refuses the pane. An unselected
  restored tab builds nothing and saves back unchanged.
- A hidden tab's Markdown page is parked in the window while it renders, so the render finishes.
- At most four decoder helpers run per pane, the selected tab first, for a tab's own decode and a sent file's.

### Checks

`make fmt`, `make lint`, and `make check` pass. The full `make test-package` passed after the last source edit.
The UI scope ran before the fix round: 137 tests over nine classes, with one failure outside this work, below. The
coordinator viewed the light and dark tab bar captures. Both look right. After the fix round the UI runner could
not start twice, with "Authentication canceled". See "UI run after the fix round" below for the last attempt.

### Hidden state flow, for the user's ruling

`CLAUDE.md` says to raise these either way. Each is built as a run best guess.

- **Controller keys are judged per tab.** They were judged per pane. In a text pane with several tabs, a
  controller gets keys only from a shown tab it owns, or from a tab no program owns. A one-tab pane behaves as
  before. If wrong: keys flow from every tab of a pane the controller holds.
- **A new tab's sidebar starts hidden.** It inherits nothing from the tab beside it. If wrong: it copies the
  selected tab's sidebar state.
- **A tab is off screen when it is not selected.** The state follows from the selection, not from a call.

### Other best guesses

All are `(run best guess)` entries in the Decision Log, D1 to D14 of the lookahead plan.

- A wait that names one tab with another tab's handle is refused as not found.
- A hidden tab applies a deleted-file notice at once and holds only content changes.
- `scroll` and `find` on a hidden tab are allowed and never select it.
- Closed tabs are kept 20 deep, with inline text.
- An aside load from the user acts on the selected tab.
- The helper gate is four per pane and covers sent files too.

### Review

- Traced clean: read scope, handles, owners, reports, the saved form, load slots.
- Fixed: a failed send into an unread restored tab left it on "Opening…". The test failed first.
- Fixed: a restored tab nobody had selected was not marked off screen, so its render was not parked. The test
  failed first.
- Fixed: a one-tab group member owned by the group owner gave its anchored driver no keys under the new rule. The
  test failed first. The per-tab key check now applies only to a pane with several tabs.
- Fixed: a sent file's decode bypassed the helper gate. The test failed with the gate off.
- Fixed: the parking test polled with real sleeps. It waits on a hook now.
- Added tests for five checks that had none. Two were seen failing with the guard removed: a send leaving a
  waiting add alone, and a web process end reporting to its own tab. Three pin existing behavior and were not
  seen failing: a helper exit staying in its tab, per-tab scroll and find, and the 32-handle limit.
- Traced, no bug: `scroll` and `find` on a hidden rendered Markdown tab settle. A test pins it.
- Fixed in the proposal: an As built line claimed a test that does not exist, and one "ADR Deviations" entry named
  only the data viewer.
- Two older tests were removed. One pinned "the later drop wins", which is gone by design. The other pinned that
  `show-markdown` cancels a waiting file, which reversed. The reviewer found no contract left untested after the
  new tests.
- ADR check: no conflict. Neither ADR candidate passed the bar. Parking is an implementation detail under
  ADR-08. The key rule applies ADR-14's ownership principle per tab.
- Not done: the text viewer's main file is still named `TextViewerApplet.swift` and now holds only `TextTab`. The
  row review can rename it.

### Failures not caused by this work

- `SourceOpeningTests.testTheChosenFileReplacesInOneSourceViewersAndAddsATabInTheDataViewer` failed once in a full
  package run. It read the tab list before the add finished. Fixed: the open returns the add's task and the test
  awaits it. `spec/flaky-tests.md` has the entry.
- `WindowsUITests.testChangingTheDockPositionMovesEveryWindow` failed once at line 336, "window 1 kept it", and
  passed alone. No cause was found. Its failure message now names what each window showed, and
  `spec/flaky-tests.md` has an entry.

### UI run after the fix round

Not run. Three attempts, two by the implementer and one by the coordinator, ended before any test with "The test
runner failed to initialize for UI testing. Authentication canceled. Canceled by user." The classes owed are
`TextViewerUITests PresentationUITests LayoutUITests MarkerUITests ShortcutOwnershipUITests WindowsUITests`. The
fix round changed the key route, the off-screen rule, the aside gate, and the dock test's failure message. The
package suite covers the first three. The run retries at the next milestone's UI check.

## M4: image viewer tabs

Commit: "Give the image viewer a tab for each image".

### What was built

- The image viewer pane is a thin pane over one object per tab. Each tab keeps its own folder, position, zoom,
  slideshow, handles, and owner.
- One helper process serves the whole pane. A pane queue sends the selected tab's requests first. A request passed
  over eight times goes next, so a hidden tab's work cannot starve.
- One bitmap lease covers the pane. A tab that leaves the screen keeps only its backdrop, and joins a reclaim list
  that another pane's reservation can take from.
- Cmd-9 stays "fit" in the image viewer. Select Last Tab has no key there and stays in the palette.
- The saved form moves to version 2. One tab still saves the old version.

### Checks

- `make fmt`, `make lint`, `make check`: pass.
- `make test-package`, the full suite, after the last edit: pass.
- `make test-helper-sandbox`: pass.
- UI run after the first fix round, `ImageViewerUITests LayoutUITests FileOpenUITests TextViewerUITests
  PresentationUITests MarkerUITests ShortcutOwnershipUITests WindowsUITests`: 126 tests, 1 failure, listed under
  "Failures not caused by this work". This run also covers the classes M3 owed.
- UI run after the second fix round, `ImageViewerUITests`: pass.
- The coordinator viewed the tab bar captures in light and dark after the second fix round. All three tabs show
  their file names, and a long name truncates.

Scope reason: the milestone changes the image viewer, the shared tab commands, and the tab container. The UI
classes are the ones that check those. No shared UI test helper changed, so the full UI suite did not run.

### Best guesses

All are `(run best guess)` entries in the Decision Log.

- A new tab does not inherit the sort order of the tab beside it.
- Zoom and pan live only in the running tab. They are not saved.
- A request passed over eight times goes next.
- A failed program `open` shows its failure in the new tab. No empty tab stays.
- One helper per pane, not one per tab.
- A restored tab nobody has selected takes its title from its saved path. A folder record keeps the viewer's name.
- A load into a hidden tab whose backdrop was reclaimed clears the reclaim mark.

### Review

The first review found the report claimed work the code did not do. Two fix rounds followed, and a second reviewer
traced the fixes in the code.

- Fixed: each tab made its own bitmap lease. The pane makes one now.
- Fixed: a tab that loaded while hidden was not on the reclaim list. Registration follows state. The test failed
  first.
- Fixed: a hidden tab's load could reclaim another hidden tab's backdrop. The test failed with the guard removed.
- Fixed: a tab leaving the screen kept cached neighbors and spare frames. The test failed first.
- Fixed: a tab that loaded hidden decoded at no size. The pane gives each tab its body size. The test failed first.
- Fixed: a request for an evicted source showed an error. It reopens quietly now. The test failed first.
- Fixed: a program's `open` did not load as the tab's own load. It reads through the descriptor the host opened in
  the caller's read scope. The reviewer traced that path and found no read by name. The test was written after the
  fix and was not seen failing.
- Fixed: a helper end that named an aside the aside's own timer had already ended cleared the shown image. The tab
  reopens the shown source in either order. The test forces the timer-first order and failed first. The first fix
  round had claimed a doubled timer fixed this. The doubling predates the milestone, and the proposal says so now.
- Fixed: unselected restored tabs were titled "Image viewer". The coordinator found this in the captures. The test
  failed first, and the UI test asserts all three titles.
- Fixed: a load into a reclaimed hidden tab left the reclaim mark set, so selecting it decoded the file again. The
  test failed first.
- Fixed: tests this milestone added polled with `Harness.eventually`. They wait on `untilQuiet()`, a handle, or
  the add's task. Older tests in those files still poll.
- Added about fourteen tests the first review found missing. Those written after their code were not seen failing.
  The exceptions are named above.
- Removed: a cross-tab `wait` guard that no test could make matter. Each tab's own handle table already refuses
  the handle. A test waits both ways.
- Removed: a test that a program's `show` cancels a waiting file. The behavior reversed by design, and the inverse
  test replaces it.
- Corrected in the proposal: "A hidden tab's running work" is an autonomous decision. It carried a pending
  override by mistake. It is amended in place, with its prior text in the Decision Log.
- Not tested: a tab on a display whose backing scale differs from the main screen's. The tabs share the pane's
  scale source.
- Not tested: both orders of the aside race through real timers. The timer-first order has the new test. The
  helper-first order has the older aside tests.
- `untilQuiet()` has no timeout. A tab that never went quiet would hang a test, not fail it. The helper's time
  bound ends every decode, so no path found leaves a tab busy forever.
- ADR check: no conflict. The implementer named one candidate, one lease per pane with a shared reclaim list. It
  does not pass the bar. It is how the image viewer meets its budget, not a rule across applets.

### Failures not caused by this work

- `WindowsUITests.testCommandWClosesOnlyTheKeyWindow` failed once. Its message says the typed line never reached
  the first window and the frontmost app was another terminal. Another app took focus during the run. It passed
  alone. The test touches only windows and terminals.

## M5: map viewer tabs

Commit: "Give the map viewer a tab for each file".

### What was built

- The map viewer pane is a thin pane over one object per tab. Each tab keeps its own file, pins, undo history,
  style, and region.
- Each dirty tab is its own unsaved work. `Applet.unsavedWork` is a list, and the map is the only applet that
  fills it. A new host call asks save, discard, or cancel for a set of tabs, and answers cancel when the host
  cannot ask.
- Closing several dirty tabs asks once. Save runs in tab order and stops at the first save that fails or is
  cancelled. Earlier tabs stay saved, and nothing closes.
- Don't Save keeps the tab's pins in the closed record, so Reopen Closed Tab brings them back.
- A program's `open` adds a tab beside, owned by the opener. The last "replace or refuse" branch of the shared
  open code is removed, since no viewer uses it now.
- The text viewer's load gate moved to AppletKit as `ViewerLoadGate`. The map viewer reads at most four files at
  once through it, selected tab first.
- One tab saves version 1. Several tabs save version 2.

### Checks

- `make fmt`, `make lint`, `make check`: pass, after the last edit.
- `make test-package`, the full suite, after the last edit: 2 failures, both in
  `BrowserAppletTests.ListConverterJobTests`. See "Failures not caused by this work". Every other test passed.
- UI run before the fix round, `MapViewerUITests LayoutUITests FileOpenUITests PaneInspectorUITests`: every map
  viewer and pane inspector test passed. Two tests in the other classes failed and passed alone.
- UI run after the fix round: not run. See "A UI run crashed two other apps". The fix round changed
  `ViewerOpen`'s schema text, the save origin of a reopened tab, and tests. `UITests/MapViewerUITests.swift` was
  compiled and run before the fix round and not edited after.
- The coordinator viewed the map viewer's tab bar captures in light and dark from the run before the fix round.
  Three tabs show their file names, a long name truncates, and the map draws under the bar.

Scope reason: the milestone changes the map viewer, the applet contract for unsaved work, the window's close
question, and the shared open code. The UI classes are the ones that check those.

### For the user's ruling: hidden state flow

- **The pin list follows the pane, not the tab.** A tab the user adds or selects shows the pin list when the pane
  last showed it. In the text viewer, a new tab's sidebar starts hidden. The flag is not saved. If wrong: each tab
  holds its own state, and a new tab starts with the list hidden.

### Best guesses

All are `(run best guess)` entries in the Decision Log.

- The pane keeps the public name `MapViewerApplet`. Per-file state moved into `MapTab`.
- A drop of several files adds a tab for each.
- Select Tab 1 to 3 have no key in the map viewer, since the map styles hold Cmd-1 to Cmd-3.
- A new tab inherits only the style and region of an empty placeholder it replaces.
- A save during a close reads a reopened tab as the user's own load, so a failure gets full attention.
- The Save As panel's message names the tab's file. Nothing selects the tab first.

### Review

- No data-loss path found. The reviewer traced close tab, close other tabs, close pane, close window, quit, pop
  out, and reopen. Each asks or keeps the pins, and Cancel closes nothing.
- Added tests for seven M5 checks that had none: Save partway through a close, Save for two tabs, a program's
  `open` adding a tab and its failed form, the Save As panel naming its file, a hidden tab's alert naming its
  file, undo staying in its tab, the host's save, discard, cancel mapping with a lifetime that ends, and a hidden
  tab's place name waiting for selection. Each was seen failing with its guard removed. Two paths were not mutated
  alone: the first tab's save in the partway test, and the dialog's button mapping.
- Fixed: a save during a close read a reopened tab with the restore origin. The test failed first.
- Fixed: the restored-tab test could not show unknown fields kept. It now adds a field and asserts it survives.
- Removed: the dead `addsBeside: false` branch, `occupiedRefusal`, and the assertions that pinned their text.
- Moved: one test owns the load gate's selected-first rule, beside the gate. The two copies are gone.
- Fixed in the proposal: the ADR-18 deviation names every tabbed viewer.
- ADR check: no conflict. Three candidates were named: the `askUnsaved` call, the shared load gate, and per-tab
  unsaved work. None passes the bar. Each is in-process API or one component family's internals.
- The reviewer found no path from this change to either UI failure below.

### Failures not caused by this work

- `ListConverterJobTests.testAHelperOfAnotherVersionIsRefusedBeforeAnyListMoves` and
  `testGarbageFromTheHelperIsRefusedAsMisbehavior` failed in the full run and three times alone. Both got
  `unresponsive`. They passed in the full run 30 minutes earlier, on the same base. The change touches neither the
  browser nor the helper host. The test's run helper ticks an injected clock every 5 ms of real time, one second
  per tick, while a shell script helper starts in real time. A script that starts slower than about six ticks is
  ended as unresponsive before it writes. This diagnosis is from reading the code. It is not confirmed. Whether
  they fail on the base commit was not checked. A separate fix follows this commit.
- `LayoutUITests.testAProgramModePaneRestoresWithoutRunningItsCommand` failed once in a group run with "the Run
  prompt never showed", and passed alone.
- `FileOpenUITests.testTheFileMenuAndPaletteNameTheOpensAndCommandOStaysTheWindows` failed once in a group run
  with "the palette does not list Open File or Folder". It failed once alone with "Lost connection to the
  application", 20 seconds after the crash below, and then passed.

## A UI run crashed two other apps

The M5 implementer's UI run of `MapViewerUITests LayoutUITests FileOpenUITests PaneInspectorUITests` ended at
22:50 local on 2026-12-09. WezTerm and Finder crashed in the second its last test finished. Both died in Apple's
`XCTAutomationSupport`, which XCUITest loads into apps it reads. An earlier run of the same four classes ended with
a `testmanagerd` crash. The bug file is
`spec/bugs/20261209-ui-test-run-crashed-finder-and-the-frontmost-app.md`, committed as "File the UI run that
crashed Finder and the frontmost app".

The run started no UI test after that. Every later check in this row is a package check, and the UI classes are
listed as not run.

## Two test fixes outside the row

- "Hold the list converter's test clock until its helper speaks". The two `ListConverterJobTests` failures above
  were confirmed as a test clock that ran ahead of a shell script's start. The tests now tick only after the
  helper's first event. Two new tests delay the script by half a second, and both failed before the fix. The full
  package suite passed after it. `spec/flaky-tests.md` has the entry.
- "Bring Calculator forward in the tests that brought Finder". Three UI tests no longer drive Finder. The app left
  in front when a run starts is still exposed, and the bug stays open.

## Row review

Commit: "Stop a closed map tab's queued read, and tighten the tab tests".

A fresh reviewer and an ADR check read M1 to M5 as one change. Neither found a wrong result, a data-loss path, or
an ADR conflict. The ADR check named no decision that earns an ADR.

Fixed:

- A map tab closed, or replaced, while it waited for a read slot still read its whole file and held a slot. The
  file load and the aside load now check after the wait, as the text viewer does. Each has a test that failed with
  its check removed.
- M5's check that each map tab keeps its own style and region had no test. It has one now. It asserts the stored
  record, not the live map view's region.
- Four waits for a sheet had no bound, so a regression would hang the suite. They now fail after a bound with a
  message. Two real sleeps in the tab list tests became gates.
- The proposal's M1 As built described the code as M1 left it. A Decision Log claim that the load order rule has
  one owner was false for the data viewer, and is amended with its prior text logged.
- `docs/scripting.md` read as if the data viewer held one tab.

Checks: `make fmt`, `make lint`, `make check`, and the full `make test-package` passed after the last edit.

### Left for the user

- **Dead code.** Every viewer now adds a tab on a user's open, so the replace-the-file path and the load-failure
  banner have no production caller. That covers most of `AppletKit/SourceReplacing.swift`, `SourceSwap.swift`,
  `LoadFailureNotice.swift`, the host's `applet(_:loadFailure:)`, and the banner strip in the pane frame. Tests
  still exercise it. Removing it changes the host contract.
- **Copied logic.** Close, reopen, select, and step are near-identical in the four `+Tabs.swift` files, as are the
  owner forwards. A fix to close order must be made four times.
- **Two load gates.** `ViewerLoadGate` serves text and map. The data viewer keeps `TableLoadGate`, with the same
  rule.
- **File names.** In the text, image, and map viewers, `<X>ViewerApplet.swift` holds the tab class and
  `<X>ViewerPane.swift` holds the applet class. The data viewer names them the usual way.
- **Polling tests.** The data viewer's tab tests poll in 22 places. The other three viewers wait on a signal.
- **A pushed flag.** The data viewer stores whether a tab is selected. The other three derive it.
- **The pending override on "What a program's open does".** Its stated end condition is met. Only the user
  clears it.

## The UI check after the row review crashed Chrome

`make test-app-select UI_TESTS='MapViewerUITests PaneInspectorUITests PendingRequestsUITests QuestionsWireUITests'`
ran at 00:16 on 2026-12-10, on the row review's commit. All 56 tests passed. That is the first compile and run of
the Calculator change, and the first UI run of the map viewer since M5's fix round.

Google Chrome crashed 0.4 seconds after the last test, with the same `XCTAutomationSupport` stack as before.
Finder did not crash. The bug file has the detail. The run started no UI test after that.

## Final review

A fresh reviewer read everything since `upstream/main`, and an ADR check read the commits after the row review.
The range adds or edits no ADR. No conflict, and no decision that earns an ADR.

The reviewer traced the map's gated read after the row fix, the list converter's test hook, the Calculator
helper and its callers, and the two tracing commits. It found no defect in any of them.

Fixed, as "Bring the crash notes up to date with the third crash":

- `CLAUDE.md` and the bug file's Cause still described tests that drive Finder, and counted two crashing runs.
- The proposal's M1 As built rewrite and its merged UTERM-042 entry lacked their "Amended" markers. The rewrite
  also said the send path's cancel was removed. It is still in the code, unreached.

Three commit bodies opened by describing the old behavior. They were reworded, with trees, authors, and dates
kept.

Notes left as they are:

- Two new map tests and the list converter's `afterFirstEvent` tests wait on a stream with no bound. A broken
  gate or a silent helper would hang the test, not pass it.
- One mid-test assertion in the tab list's ordering test is weak. The final assertion carries the proof.
