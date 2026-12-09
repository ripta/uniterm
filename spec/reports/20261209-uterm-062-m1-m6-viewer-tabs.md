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
