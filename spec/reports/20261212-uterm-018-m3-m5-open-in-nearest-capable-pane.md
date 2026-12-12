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
