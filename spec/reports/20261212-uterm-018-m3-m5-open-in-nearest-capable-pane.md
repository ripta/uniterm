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

## M4: terminal clicks

Commit: "Open web addresses and paths clicked in the terminal through the nearest pane".

A Cmd-click in the terminal on an `http` or `https` address now opens it in the nearest browser pane. The address may
be printed or an OSC 8 link's target. A clicked path walks to the nearest pane that takes the file as a tab. On output
marked remote, a web address opens after the hover showed it, and a path or any other scheme opens nothing. A hover
there on a local-looking host adds a second line: "This address resolves on this Mac, not on the other host."

The host is read by the rules WebKit follows, in plain Swift, in the browser's model module. It leans toward showing
the notice: a host it cannot read counts as local. The terminal surface needed no change.

### Checks

- `make fmt`, `make lint`, `make check`, and the UI test build: pass, after the last edits.
- `caffeinate -dimsu make test-package`: pass, 7,140 tests, 0 failures, 48 skipped, 1,041 seconds. It ran three
  times, once per round of edits.
- `TerminalLinkUITests`: not run. The UI runner could not start, twice for this milestone. Each time it reported
  "Timed out while enabling automation mode" after 61 seconds. The test daemon's log shows the runner asked for
  automation mode and got no answer. The same daemon process was still running, so nothing restarted. Two of the
  class's four tests are new, and neither has run.
- The M3 classes, tried again in the same two runs: not run, for the same reason.
- Crash folder after each attempt: no report newer than the attempt's start.
- The coordinator has viewed no screenshot for this milestone.

Scope: the plan's list. The changed files matched the lookahead plan's list, which added `Package.swift`,
`BrowserModel`, and `TerminalSurfaceTests` to the run plan's. The full package suite covers them. No shared UI test
helper changed.

### Tests

- A classifier table of every form WebKit reads as local: short and numeric IPv4 forms, hex and octal parts, a
  trailing dot, percent-encoding, full-width digits and dots, `localhost` names, credentials, backslashes, bracketed
  IPv6, IPv4-mapped and IPv4-compatible forms, and the private ranges. Public hosts and lookalike names are not local.
- The scheme filter as a table. Web addresses with credentials or unshowable characters are refused.
- Clicks: one user link request per web click with the tab's lifetime, an OSC 8 target that must match the hover, the
  remote cases under both remote signals, and the notice cases.
- A row in the real libghostty: an OSC 8 link reports its target, not its text, on hover and on click.
- Flipped: a terminal click on a path now adds a tab to the nearest viewer. It was seen failing on the old route.
- Two new UI tests, built and not run.

### Review findings

- Reviewer: no correctness bug, and no input WebKit reads as local that the classifier misses.
- Reviewer, plausible, security: the overlay cut long text in the middle, so a long web address in a narrow pane
  could hide its real host. Traced and confirmed, with a test seen failing first. Fixed: the scheme and host always
  show whole, only what follows is cut, and the overlay wraps when even the host does not fit. Paths keep their middle
  cut.
- Reviewer note, traced: Foundation never leaves a web address in non-ASCII form. Pinned with a test. No refusal was
  added.
- Reviewer: a chained doc sentence, a test of Foundation and not of uniterm, and a missing blank line. Fixed.
- Reviewer notes left as they are: `[::2]` reads as unspecified, which shows a notice it need not. M4's check lists
  three kinds of local host where the amended decision lists four.
- `adr-impact`: no conflict. Consistent with ADR-01, ADR-05, ADR-08, and ADR-14. Advisory on ADR-15 and ADR-17, which
  are proposed: no clash.

### Best guesses

All are in UTERM-018's Decision Log.

- The classifier lives in the browser's model module, and the terminal applet now imports that module. If wrong, it
  moves to the applet kit.
- On local output, `http` and `https` open as web links and `file` as a path. No other scheme opens. `mailto` is left
  out.
- The overlay shows the address in the form that opens. The click stays bound to the text the terminal reported.
- A web address with a user name is refused, with its own message.
- Private ranges include 100.64/10 and fec0::/10. NAT64 is left out.
- A web click has no in-flight bound.
- The notice appears only on tabs marked remote.
- A host the classifier cannot read counts as local.
- The overlay wraps to keep a host whole. The other choice was to refuse the address.

### Bugs found

None open. One was in the uncommitted work and fixed before handback: on a remote tab, a web address with a user
name got the path notice and the remote refusal.

### ADR candidates

Two were weighed and not recorded. One applet module importing another applet's model module is a first here, and no
ADR says which module may depend on which. The proposal records it with its fallback. The terminal's scheme allowlist
is recorded in both proposals.

### Left to the user

- How the notice reads in the overlay on a real remote session, in both themes.

### Lookahead

A read-only plan for M5 was written during this review. It changed no file.

## M5: scripts and controllers

Commits: "Refuse a program's file that several applets open equally", then "Let a script or controller open a file
in a pane it names".

Scripts and controllers get one new call, `open-file`. Janet calls it as `(uniterm/open-file path &named pane)`. It
takes ScriptWire tag 28 at ScriptWire 0. No version constant moved, and `spec/declared-stable-versions.md` was not
touched.

- With a pane named, the file lands there as a tab. The pane must be one the program may address.
- With no pane named, the call makes a pane beside the program's own pane. It does so only for an applet that never
  takes a file in place.
- It never walks, never lands at the focus, and never asks the user anything.
- The reply is `{outcome "opened", window-id, pane-id, tab-id}`, plus `new-pane true` when it made a pane. `cancelled`
  is an ok record that nothing produces yet. UTERM-049 M3 will produce it.

The order of checks, all before any tab, pane, or spend: the path's form, the named pane, path-read, the opening
budget, the scoped open, the route. For a new pane only: pane control, browser navigation for a page-loading applet,
the anchor pane, and room beside it. The caller, the scope, and the pane are checked again after every wait.

### Checks

- `make fmt`, `make lint`, `make check`, and the UI test build: pass, after the last edits.
  `scripts/check-external-versions.sh` passes inside `make check`.
- `caffeinate -dimsu make test-package`: pass, 7,171 tests, 0 failures, 48 skipped, 1,012 seconds. It ran three
  times, once per round of edits.
- `ScriptRunUITests` and `ScriptOpenUITests`: not run. The UI runner could not start, with the same "Timed out while
  enabling automation mode" after 61 seconds. `ScriptRunUITests` has one new test, which has never run.
- The M3 and M4 classes, tried again in the same run: not run, for the same reason.
- Crash folder after the attempt: no report newer than its start.
- The coordinator has viewed no screenshot for this milestone.

Scope: the plan's list. The changed files went past the run plan's list into `ScriptWire/ScriptProtocol.swift`,
`CJanet`, `AppletCatalog`, `SourceAccess`, `AppletKit/ControlDispatcher.swift`, `App/AppDelegate.swift`, and
`docs/scripting.md`. The full package suite covers them. No shared UI test helper changed.

### Tests

`ScriptFileOpenTests` runs real windows, a real router over fixture applets, real files, and a counting scoped
opener. It holds one or more tests per M5 check:

- A file under path-read opens as a tab in the named pane, as its real path, owned by the program.
- Two opens naming one pane land there, never in a nearer pane.
- A pane the user made answers not-found with the text an unknown identity gets, and reads no path.
- A folder opens in a new pane inside the source pane's old frame, never at the focus.
- No capable pane, several winners, and a named pane that cannot take the file each answer not-found and ask nothing.
- Without path-read, the scoped open never runs and no budget is spent. A path outside the scope gets one answer.
- A source pane that closes in flight fails the open. Nothing lands at the focus.
- A new pane needs pane control, and a page-loading pane needs browser navigation. No room fails before the factory
  runs.
- A spent opening budget answers `rate-limited` and reads nothing.
- A scope that changes before delivery adds nothing. A file swapped for a link before delivery adds nothing.
- An external program's pane goes beside its own newest pane, or splits the largest pane, never the focus.

Wire, shim, and lint tests cover the codec, the table row, the refusals by name, a call before admission, and the
lint's power findings. One new UI test is built and not run.

### Review findings

- Reviewer, confirmed, security: the check before delivery confirmed only that the opened file was still in scope.
  A program could rename the file and put a link in its place during the open. The viewer would then follow the link
  out of the scope. Traced with a test seen failing first. Fixed: the opened file's path must still equal the
  delivered one.
- Reviewer, proposal: the reworded passages on an external program carried a new choice. It refused an open when the
  program had no pane left. UTERM-069 says such an open splits the window's largest pane. Fixed to follow UTERM-069,
  in code and in text. The pane pick is now shared with `open-pane`.
- Reviewer: the As built notes overclaimed twice, on the swap residual and on "a refused open reads no path". Fixed.
  Five refusals come after the file is opened, because the route needs the kind the open found.
- Reviewer: no version-skew line for the new call. Added as a settled decision.
- Reviewer: four dense doc comments. Split.
- Reviewer note: the control check now runs before the factory in the new-pane path. It cannot fail today, so it has
  no test.
- Reviewer notes left as they are: `addProgramTab` adds outside the ordering of the user's pending adds, which can
  only change tab order.
- `adr-impact`: one plausible conflict, below. Consistent with ADR-13 and with ADR-14 P1 to P4, P10, P11, P12, and
  P15. Advisory on ADR-15 and ADR-16, which are proposed: no clash.
- Freeze check: clean for this row. It still reports hunks of origin `other` in UTERM-003, UTERM-017, and UTERM-042.
  This run did not make them.

### Left to the user: ADR-14 P8

A named pane takes a tab under path-read alone. `open-tab` needs pane control for the same effect. ADR-14 P8 says
"Ownership or one granted power never silently grants another." UTERM-018's "Scripts and controllers" says "The
path-reading power governs the read, not the target." The run kept the proposal's rule and changed no behavior. The
proposal has no ADR deviation entry for it. If the ruling goes the other way, pane control joins the checks for a
named pane. Best guess 3 in the Decision Log records both readings.

### Left to the user: reworded passages

Three passages named "the source pane the user granted an unbound caller". UTERM-069 removed that grant on
2026-11-26. The run replaced the stale phrase with UTERM-069's rule in "An open with no origin pane", in "Scripts and
controllers", and in M5's fourth check. The Decision Log traces all three passages to reviews where the user kept
them. The proposal has no `**Decided by:**` lines, and the run added none.

### Best guesses

All are in UTERM-018's Decision Log.

- `uniterm open` and a Launch Services sender keep one new pane per file. M3's "until M5" is now the outcome. If
  wrong, a program's batch groups into tabs and its approval text changes.
- The call's table power is path-read, so the lint flags a missing declaration.
- Not-found covers several winners, a named pane that cannot take the file, and a type no applet opens.
- The made pane starts disconnected, as `open-pane` defaults. The added tab is owned by the caller.
- Page-loading applets are a catalog set that holds the browser. A catalog test holds the set to the applets.
- Cancelled is an ok record, not a failure kind.
- A declared power that does not stand is refused, never asked about.
- The budget is checked before the read and spent at the effect.

### Left open

- The swap residual: after delivery, the viewer and the factory read by path. A native controller or an external
  program that can write inside its scope could still swap the file then. A sandboxed Janet script cannot.
- The host-level refusal of the two aliases as a pane has no test of its wording. The shim and the window layer each
  refuse them, and both are tested.

### Bugs found

- Fixed, in its own commit: routing a file two applets own equally asked the type chooser for a program caller. The
  regression test was seen failing first. The app builds its router with no chooser, so nothing shipped could ask.

### ADR candidates

Three were weighed and not recorded. The power for a named pane is the P8 question above, which is the user's. The
external program's anchor is UTERM-069's rule. The real-path delivery is recorded in the proposal.

## Row review

Commit: "Drop the file branch of the link route". The review covered the row's four commits together.

### Findings

- Reviewer: no security or behavior bug across the three milestones. The user's opens reach only the walk. `uniterm
  open` and an allowed sender reach only the placement. `open-file` reaches only its own route. No program reaches the
  user's walk.
- Reviewer, confirmed: the link route's file branch was dead. After M3 and M4 no source sends a file as a link. The
  terminal sends `http` and `https`. The text viewer adds `mailto`. The browser's hand-off excludes `file`. The
  implementer traced the same three sites. Removed, with the tests that covered only it. Three of those tests proved
  contracts the walk still has, and they moved to `NearestOpenTests`.
- The earlier commit "Refuse a program's file that several applets open equally" had patched only that dead branch.
  Its change is gone with the branch. `ScriptFileOpenTests.testSeveralWinnersFailAndAskNothing` owns that contract on
  the live path.
- A `file:` address that reaches the link route is now refused before any path is read, with one message. Before, it
  read the path and refused with one of three. A test for this was seen failing first.
- Reviewer: four duplications. The router's setup, the ambiguous-file text, the applet factory lookup, and the sheet
  wait each have one owner now. The three resolution switches stay apart, because their outcomes differ.
- Reviewer: two stale doc comments, M3's As built contradicting M4's, a wrong line in `docs/scripting.md`, and a
  process line in M5's As built. Fixed.
- `adr-impact`: no conflict with an accepted ADR. One advisory on ADR-15, which is proposed. When two applets open a
  file equally, the user's open asks which and a program's open is refused. ADR-15 says an action asks the same
  whoever starts it. M5's check asks for the refusal, so the run kept it. Left to the user.
- Freeze check, run with the row's four commits: clean for this row.

### Checks

- `make fmt`, `make lint`, `make check`, and the UI test build: pass.
- `caffeinate -dimsu make test-package`: pass, 7,168 tests, 0 failures, 48 skipped. It ran before the last three
  edits, which changed only comments and docs. After them, `make lint` passed, and so did `OpenWalkTests`,
  `NearestOpenTests`, `LinkDeliveryTests`, and `RoutedOpenerTests`, 76 tests.
- UI classes: not run. The fixes reach `FileOpenUITests`, `LaunchServicesOpenUITests`, `OpenPanelUITests`,
  `ScriptOpenUITests`, `ScriptRunUITests`, and `TerminalLinkUITests`. The UI runner still cannot start.

Scope: the fixes changed only `WindowKit` sources and tests, `docs/scripting.md`, and the proposal. The full package
suite covers them.

### Best guesses

- A `file:` address at the link route is refused for every caller. The other choice was to turn it into a file and
  send it through the walk. No source sends one, so that would open a path nothing uses.
- "The capability contract" says a `file:` URL becomes a file target before it is matched. It stays as written. Every
  source that opens one converts it first.

### Left open

- The type chooser has no production caller. The app builds its router without one. So the chooser arms in the walk
  and in the placement run only in tests, and so does M3's check "A batch asks the type chooser once for each
  ambiguous type". Wiring the chooser or removing the arms is a design call for the user.
- No UI class has run on the row's final tree. The classes are listed above.

## UI classes, run after the row

The UI runner started again once the user re-authorized it. Two runs on 2026-12-12 cover every class this report
lists as not run. Both ran on a tree that also held the next row's first milestone, uncommitted. That milestone adds
a browser save command and changes no file-open or link code.

- 11:39, seven classes, 45 tests, 1 failure. `FileOpenUITests` (13), `LaunchServicesOpenUITests` (2),
  `OpenPanelUITests`, `ScriptOpenUITests` (2), `TerminalLinkUITests` (4), and `BrowserUITests` (17) passed.
- The failure was `ScriptRunUITests.testAScriptOpensAFolderInANewPaneAndAFileAsATabInThePaneItNames`, the M5 test on
  its first real run: "the panes never opened".
- The defect was in the test. The script exited 0 and printed `folder opened true` and `file opened true`. The test
  waited on `pane-3`. A pane's identifier carries its tree node ID, and the group the first open makes takes an ID of
  its own, so no pane is numbered 3.
- The fix waits on the text viewer, which opens last, and asserts exactly three panes. It is the commit "Count the
  panes a script's opens leave, not a pane by number". No product code changed.
- 11:48, `ScriptRunUITests` alone, 6 tests, all passed.
- No crash report is newer than either run, in `DiagnosticReports` or its `Retired` folder.
- Screenshots viewed: `routed-images-as-tabs` shows four tabs in one image pane with the last selected.
  `web-link-overlay` shows the whole address. `remote-local-notice` shows the address and "This address resolves on
  this Mac, not on the other host." Only the light theme was captured for the notice.

This replaces "No UI class has run on the row's final tree" under "Left open" above.
