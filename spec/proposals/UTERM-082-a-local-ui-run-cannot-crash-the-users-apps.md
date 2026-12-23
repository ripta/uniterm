# UTERM-082: A Local UI Run Cannot Crash the User's Apps

**Status:** implemented
**Created:** 2026-12-12
**Updated:** 2026-12-21

## Dependencies

None.

## Impacts

- UTERM-060 — the kept `testmanagerd` log and the frontmost-app lines are read from the machine that runs the tests. A
  run in another login session or in a virtual machine writes them there.

## ADR Deviations

None.

## Summary

A UI test run on the user's machine can crash apps that are not uniterm, as the run ends. Partial fixes landed. This
proposal settles whether to close the exposure that is left, and how.

## Motivation

On 2026-12-09 a local UI run crashed WezTerm and Finder as it ended. A later run crashed Chrome. None of the three is
part of uniterm, and two were never driven by a test. The bug is filed as
`spec/bugs/20261209-ui-test-run-crashed-finder-and-the-frontmost-app.md`. The cause and its proof are in
`spec/reports/20261210-ui-run-app-crash-cause.md`.

The crashing code is Apple's. `XCTAutomationSupport` gives an app one automation session for each `testmanagerd` that
reaches it. A second session frees the first and leaves its handler registered. When automation mode turns off at the
end of the run, that handler reads through a nil session and the app dies. So a run crashes an app when both of these
hold:

1. The run reaches the app. A test drives it, or XCUITest reads it by itself as the frontmost app.
2. The app already holds a session from an earlier `testmanagerd`.

A CI repro confirmed it in 2 of 2 jobs, with 2 of 2 control jobs clean.

What has landed:

- No UI test drives Finder. The tests that did bring Calculator forward, through `UITests/OtherAppForeground.swift`.
- `CLAUDE.md` forbids ending `testmanagerd`. Two of the three daemon restarts behind the crashes were a kill typed by
  hand.
- `CLAUDE.md` has each session read the crash reports folder after a local UI run, and stop its UI runs when a report
  counts.
- Each CI shard reports the crash reports it left.

What is still exposed:

- The daemon can crash by itself. It did once in 17 days, at 22:21 on 2026-12-09. That crash has its own bug,
  `spec/bugs/20261209-testmanagerd-crashed-as-a-ui-run-ended.md`. After it, every long-lived app stays at risk for as
  long as it outlives the restart. It crashes at the end of the first run that opens a session into it under the new
  daemon. That run need not be the first one after the restart. The fourth crash, WezTerm at 23:02 on 2026-12-12,
  came under a daemon that had served two runs before.
- Local runs reached apps that no test names. WezTerm, Chrome, Preview, and CharacterPalette each held a session. How
  a run reached them is unknown. A CI repro on 2026-12-15 found that being in front when XCUITest sends an event is not
  enough. See "Facts checked on 2026-12-15". The fourth crash's kept log gives one lead. The run's only request for a
  session into WezTerm came during `PaneInspectorUITests.testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem`.
  It came after the test's clicks on the Window menu, and before its next scroll. `testmanagerd` had just found no
  interrupting elements over a 69 by 34 element. It looked up WezTerm 63 ms later, on the same thread. WezTerm was
  in front at the test's start, and behind uniterm at the reach. The log is kept in
  `.build/crash-evidence-20261212/`.
- A Calculator the user had open before the run is driven by six tests. Four call the helper, which leaves it
  running. `TextViewerUITests` and `MenuBarUITests` carry their own copies of the helper's code.
- `MenuBarUITests.testTheDropDownRendersLikeASystemMenu` names Control Center and opens its battery drop-down, as a
  reference capture. Control Center outlives every daemon.

Two things were tried or decided already, and this proposal does not reopen them:

- A guard that stopped a local run after a daemon restart landed as "Stop a UI run that would crash apps an earlier
  run reached". It was removed the same week by "Remove the guard that stopped local UI runs". It blocked every local
  run until other apps were reopened, for a case seen once in 17 days. Narrowed 2026-12-15; see Decision Log. That
  guard's set, every app that had loaded `XCTAutomationSupport`, stays retired. "Does a local run say when it starts
  under a new daemon?" brings back a stop for the apps a run opened a session into, and no others.
- A report to Apple. The bug file records that the user decided against it on 2026-12-10. It is out of scope here.

Fixing the daemon's own crash is also out of scope. It belongs to its bug.

### Facts checked on 2026-12-15

A throwaway CI repro ran as draft PR #256, closed unmerged. One job ran one UI class twice and ended `testmanagerd`
between the runs, as the cause report's repro did. An app that both runs reached holds a session from each daemon, so it
crashes as the second run ends. The second round's results:

| App | What the run did to it | After the restart |
|---|---|---|
| Calculator | In front when each run started, the way a helper app would be | survived |
| Stickies | Came forward mid-run from uniterm's shell, then went behind before XCUITest's next event | survived |
| Chess | Came forward from uniterm's shell, and was in front when XCUITest sent an event, in both runs | survived |
| Finder | Stayed behind | survived |
| TextEdit | Named by the test through `XCUIApplication(bundleIdentifier:)` | crashed, `EXC_BAD_ACCESS` at `0x20` |

- The TextEdit crash is the positive control. It shows the mechanism fired in this job.
- Each app that holds a session logs "Automation Mode has been disabled" once for each session as a run ends. Only
  TextEdit logged it: once after the first run, and twice after the second. No other app logged it.
- So on this runner, only the app the test named got a session. An app in front at an event got none.
- That leaves the local reach unexplained. Something in a local full-suite run reached WezTerm, Chrome, Preview, and
  CharacterPalette, and this repro did not reproduce it.
- `vmmap` cannot tell reached apps apart on the runner. Nearly every process listed `XCTAutomationSupport` before
  any run, including loginwindow, the Dock, Finder, and TextEdit. The cause report's `vmmap` check does not hold there.
- The first round's test failed early, so it sent no event while another app was in front. Nothing crashed after
  its restart, and it named no app, so it showed nothing. Its poll slept the main thread, so the runner never saw Chess
  come forward.

The CI runner is itself a macOS guest:

- `kern.hv_vmm_present` is 1. The model is `VirtualMac2,1`, an "Apple M1 (Virtual)" with 3 CPUs and 7 GB of memory, on
  macOS 26.7.3 with SIP disabled. Its host name is `Ankas-Virtual-Machine`, an Anka guest. Anka, Tart, and UTM all run
  macOS guests through Apple's Virtualization framework.
- CI runs every UI class in this guest on each pull request, so the display, WebKit, and MapKit classes run in a guest
  of this kind today.
- A scoped run's time in a guest on this Mac was not measured. CI's guest runs on other hardware, so its times do not
  compare.
- Tart's quick start says its macOS Tahoe base image is a 25 GB download. No source states the size of an image with
  Xcode. The disk a guest takes on this Mac was not measured.

The second login session:

- `com.apple.testmanagerd` is a LaunchAgent limited to the `Aqua` and `LoginWindow` session types. So each GUI login
  session gets its own daemon. A second account's run needs that account logged in to the GUI.
- Whether a UI run can start in a session that is not in front was not checked. Web search was not available to the
  session that checked.

The user decided on 2026-12-15 not to create virtual machines or more user accounts on this Mac. So the guest and
second-session facts above that need one stay unmeasured.

## Design Decisions (Settled)

### Does uniterm close the exposure that is left?

Candidates were: no change; close it fully, through a guest, a second login session, or sending local runs to CI;
close the known reaches and find the unknown one at its next sighting; and close the known reaches only.

Decision: close every reach the code or the evidence names, and find the unknown reach after every run, while it is
still harmless.

- Every test that names an app of the user's stops naming it. Six call sites name Calculator: the four through
  `bringCalculatorForward`, plus `TextViewerUITests` and `MenuBarUITests`, which have their own copies. One test
  names Control Center. See "What replaces the reaches into Calculator?" and "What happens to the reach into Control
  Center?".
- After every local UI run, passing or failing, the UI targets list each process outside the build that the run
  opened a session into. `testmanagerd` logs each such request at default level, as "requested endpoint for process
  with pid N", so a run can read its own window. A reach under one daemon is harmless. So the list names a reach on
  its first, harmless occurrence, before a restart makes it fatal.
- The 2026-12-12 reach into WezTerm is chased now, not at its next sighting. The kept log ties it to one test,
  `PaneInspectorUITests.testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem`, between a click on a Window menu
  item and the scroll that follows it. The test can be rerun with another long-lived app open, and its list read. No
  daemon restart is needed. A local rerun puts an app outside the build in front, one the user is not running, and
  quits it after the run, since a reach under one daemon is harmless. A CI rerun is the cross-check. The cause found
  is removed in the same milestone.

The full close is out of reach. A guest or a second login session on this Mac contradicts the user's decision of
2026-12-15. Sending local runs to CI would need a push the user approves for each scoped check. It would also amend
`CLAUDE.md` "Test Scope", and compete for CI's cap of five macOS jobs. Unattended runs would lose their UI checks.

Leaves undone: a reach that happens only on a local machine, and meets a daemon crash before its fix lands, still
crashes the app. The after-run list tells the session which test caused it.

The after-run list is its own record. It does not change what UTERM-060 keeps after a failed run.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### What replaces the reaches into Calculator?

Original question: which mechanism keeps the user's apps out of reach? Its candidates are kept at the end of this
entry. The decision above settled the direction, so the question became what replaces the six reaches into
Calculator.

Candidates this review weighed: a test-owned helper app; Calculator, skipping the test when the user's Calculator
runs; Calculator, quit and relaunched before the test; and also bringing the helper forward from the Makefile before
the first test.

Decision: a test-owned helper app. It is its own target, built with the UI test bundle and kept outside the app
bundle. Every one of the six sites goes through one helper function, which launches the helper fresh and quits it in
teardown. No test names the user's Calculator.

- It is the only candidate that owns the other app's whole lifecycle, whatever the reach mechanism turns out to be.
  Folding the six sites into one function also removes the two copies.
- Skipping when Calculator runs would silently drop six tests' local coverage whenever the user has Calculator open.
  An unattended run would still pass.
- Quitting and relaunching loses the user's Calculator state, and still names a user's app.
- Bringing the helper forward from the Makefile is left out. The local log shows WezTerm in front at all 44 test
  starts of the fourth crash's run, and it got no session from them. The CI repro shows the same for an app in front
  at an event. No failure mode names this step. If the WezTerm chase finds that the reach lands on whatever app is in
  front, the step comes back as a new decision.

ADR-10 governs the helpers the app ships, so it does not cover this fixture. That holds only while the fixture stays
outside the app bundle.

The original question's candidates, as the proposal held them before this review:

- **Run local UI tests in a macOS virtual machine.** This is the complete option. The guest holds none of the user's
  apps, so no run can reach one, whatever the daemon does. It also frees the user's screen and keyboard during a run.
  It costs 60 to 100 GB of disk and a setup step. Unchecked: which tool runs the guest, how much slower the suite
  gets, and whether the display, WebKit, and MapKit tests behave the same inside it. Some terminal tests already fail on
  the host when its display is off, so a guest's display is a real question. Checked 2026-12-15: CI already runs every
  UI class in an Anka guest on Apple's Virtualization framework. The disk estimate and the slowdown on this Mac stay
  unchecked, and the user decided not to create a guest on this Mac.
- **Run local UI tests in a second login session.** A second user account holds none of the user's apps either. It
  needs no disk for a guest. Unchecked: whether a UI run can start in a session that is not in front, and whether each
  login session gets its own `testmanagerd`. Checked 2026-12-15: the LaunchAgent plist gives each GUI session its own
  daemon. Whether a run starts in a session not in front stays unchecked, and the user decided not to create another
  account on this Mac.
- **A test-owned app in both exposed places.** The Makefile's UI targets bring a small helper app forward before the
  first test, so XCUITest's own reads land on it. The four tests that bring Calculator forward bring the helper
  instead, so a Calculator the user left open is never driven. This changes nothing about how a run starts. Unchecked:
  whether XCUITest reads only the frontmost app, or every app that comes forward during a run. If it reads more, this
  option leaves the user's apps exposed whenever one comes forward. Checked 2026-12-15: in the CI repro, neither the
  app in front at the start nor the app in front at an event got a session. So a helper in front draws nothing that the
  repro shows a need for. The four tests' half covers a reach the repro did show, since a named app gets a session.
- **The helper app for the four tests only.** It covers an open Calculator and nothing else. The frontmost app stays
  exposed.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### What happens to the reach into Control Center?

`MenuBarUITests.testTheDropDownRendersLikeASystemMenu` names `com.apple.controlcenter`, and opens the battery
drop-down when Control Center lists one. A person reads that capture beside uniterm's drop-down. The `exists` query
opens a session even on a Mac with no battery item. Control Center outlives every daemon. launchd relaunches it after
a crash, but its crash report would count under `CLAUDE.md` and stop the session's UI runs.

Candidates were: drop the battery capture everywhere; capture it through the raw Accessibility API from the test
runner; open it on CI only; end Control Center when the test finishes; and keep it.

Decision: drop the battery capture everywhere. The test keeps its structural checks and its capture of uniterm's own
drop-down. Its doc comment loses the battery capture.

- The capture's consumer is finished. UTERM-076 M3 is `DONE`, and the user's check on 2026-12-07 found that the
  drop-down matches the system's.
- A raw Accessibility capture would reach Control Center outside the after-run list, by design. It would also need
  the runner to be trusted for Accessibility, and a prompt on CI has nobody to answer it.
- A capture on CI only would need an exemption in the CI failure below. CI keeps test results only when a job fails,
  so a passing run's capture is lost. The CI guest likely shows no battery item at all.
- Ending Control Center from a test ends a system process on the user's Mac. Its relaunch re-lays out the menu bar
  while other `MenuBarUITests` run.
- Keeping it contradicts "Does uniterm close the exposure that is left?", which lists this reach as one to close.

Leaves undone: a person judging the drop-down's look opens the battery menu by hand, with one click on the same bar.

**Decided by:** proposal-reviewer (autonomous), 2026-12-15

### What does a run do when its after-run list names a process outside the build?

Candidates were: print and pass everywhere; fail on CI only for an outside process still running at the run's end;
fail on CI for any outside process; fail everywhere; and a source check that fails when `UITests` names a bundle ID
outside the build.

Decision: CI fails for any entry the build does not own, whether or not that process still runs. Every entry is
printed, locally and on CI, in the run's closing summary, with its bundle ID, pid, and the test that was running. A
local run passes on the list alone. Before the failure turns on, the list is read on every CI shard, and each entry
it finds is removed or shown to be the build's own. The failure turns on only after the Control Center removal and
the WezTerm chase have landed, since an entry the chase owns cannot be removed before it. An entry that can be
neither removed nor shown to be the build's own becomes a new decision, and the failure stays off until it is
settled. No allowlist is built here. A process on an allowlist would pass CI and still crash on the user's Mac after
a restart.

- On CI nothing can crash, since each runner starts with a new daemon. A CI failure stands in for the local danger.
  It stops a reach from landing.
- A filter on whether the process still runs answers the wrong question. A test that launches TextEdit and ends it
  passes CI with TextEdit gone. On the user's Mac, `XCUIApplication.launch()` first ends the user's running TextEdit,
  and loses its unsaved work.
- Failing a local run would make a passing run exit nonzero for a reach that is harmless under one daemon. The printed
  entry is enough there, since the session reads it.
- The build owns a process when its path sits under this run's build products. A
  `/Users/` prefix is not that test, since a user's app in `~/Applications` would pass it.
- The source check is left out. It guards the same contract as the CI failure, which already catches a named app
  before it lands, and it would miss a reach that comes from anything but a name.

This brings a new failure into every pull request's CI. It is tagged as an addition.

Amended 2026-12-17; see Decision Log.

**Decided by:** user, 2026-12-17

### Does a local run say when it starts under a new daemon?

Original question, with its candidates before this review: "No", as today, where the session learns of a crash from
the reports folder after the run. Or "A line, and no stop", where the UI targets record the daemon each run ended
under, and a run that starts under another daemon prints one line that names the apps at risk.

Candidates this review weighed:

- No.
- A line compared only with the last run's daemon. It fails the fourth crash's pattern. A run under the new daemon
  that does not reach the app records the new daemon, and the next run warns about nothing.
- A line carried forward, with no stop. It repeats at every run's start and in its closing summary until the app
  exits.
- A stop for the reached apps, with no instruction to reopen them early.
- A reopen-now instruction, the carried record, and a stop for the reached apps.

Decision: the reopen-now instruction, the carried record, and a stop for the reached apps.

- The closing summary of a run whose list names an app outside the build tells the user to reopen that app now,
  while its session is harmless. `CLAUDE.md` "UI Runs and Other Apps" has the session tell the user at once.
  Reopening clears the session, since the session lives in the process.
- After each run, the UI targets add each reached app to a record kept per user, shared by every worktree as the run
  lock is. Each entry keeps
  the app's pid, start time, and bundle ID, or its executable path when it has no bundle ID, and the daemon pid that
  reached it, with that daemon's start time. That pid comes from the run's own `testmanagerd` log lines. The record is
  merged across runs, and written inside the lock.
- The record lives in a per-user folder outside `/tmp`, one the system does not purge. macOS's `tmp_cleaner` runs
  every night and deletes old files in `/tmp`, so a record there could vanish before the restart it guards against.
  The pid and start time make an entry from before a reboot harmless, since it matches no running app. Each write
  prunes the entries whose app no longer runs. The lock stays in `/tmp`.
- Superseded 2026-12-18 by the user: a local run warns and goes on. It no longer refuses because an app is open. The
  rest of this decision is kept as the record of the stop. See Decision Log.
- A local run refuses to start while a recorded app still runs with the same pid, start time, and bundle ID, and a
  daemon other than the current one reached it. The refusal names each such app, and says to reopen it. Finding no
  daemon at the start counts as a new daemon.
- The stop has no override. An override would be a knob that an agent could set to get past the stop. A session
  whose run refuses records the refused classes as not run.
- The stop follows the app, not the terminal that starts the run. When the app at risk is the terminal the user works
  in, the only way out is to reopen it. That closes its shells, at a moment the user picks. The crash the stop
  prevents would close them at a moment nobody picks, as the run ends.

Why the stop, and not only a line. Agents start most local runs, and read output only when the run ends. A line at
the start reaches an agent only after that run may have crashed the app. A crashed terminal takes its shells with it,
which is data loss. The stop prevents that crash. The line does not.

The removed guard's reason does not carry to this stop. That guard counted every app that had loaded
`XCTAutomationSupport`, which is nearly every process, so it blocked every run after a restart. This stop counts only
the apps a run opened a session into. In the fourth crash's run, two of 46 endpoint requests went outside the build:
one into Calculator, which a test names, and one into WezTerm. After the reaches the tests name are gone, the record
is normally empty.

This narrows Motivation's statement that the proposal does not reopen the removed guard. Motivation now says what this
decision brings back. It is tagged as an addition.

Leaves undone: a run outside the Makefile targets, such as a raw `xcodebuild` or Xcode's own test button, meets no
stop of its own. Its reaches are recorded at the next Makefile run's start, which reads the log since the last read.
If the system log keeps too little for that, a run outside the Makefile targets writes no record. A daemon that
restarts mid-run is caught only at the next run's start. An app reached before this lands is never recorded, so the
first restart after it lands is unguarded for that app. Amended 2026-12-16; see Decision Log.

Held at the review gate: the whole-proposal review found four more cases this stop would need. They are the record's
format across worktrees at different commits, a run interrupted before it writes the record, a record that cannot be
read, and what the refusal says for a system process that cannot be reopened by hand. Each one exists only because of
the stop. They are not built into the design until the user decides whether the stop stays. The user kept the stop
with these four cases on 2026-12-16. "How the record survives worktrees, interruptions, and faults" settles them.

Dissent left standing: none at the ruling. The design judge ruled on it after three critic passes. The coordinator's
last pick was the carried line with no stop. The judge found that the line reaches an agent-driven run too late, and
that correctness outranks the stop's cost to local runs.

**Decided by:** user, 2026-12-16

### How the record survives worktrees, interruptions, and faults

The user kept the stop with four cases on 2026-12-16. This settles each one.

Checkouts at different commits share the record. Candidates were: fields only added, and unknown ones ignored; a
format number that a newer record bumps; and both. Decision: both, with three rules.

- Fields are only added, and the format number goes up only for a change an older reader would misread.
- A writer keeps every field it does not know, on each entry it keeps. Every run merges and prunes, so every reader is
  also a writer. Without this rule an older worktree's run would strip a newer field for everyone.
- A field missing from an entry reads as the value that stops the run.
- A reader meeting a lower format number reads it with that number's meaning. A reader meeting a higher one refuses to
  start, names the file, and says to run from an up-to-date checkout.
- The record is internal to uniterm's own scripts, so `CLAUDE.md` "External Versions" does not bind its number.

A run interrupted before it writes the record. Candidates were: write it from the exit trap; leave a start marker that
the next run reads; and both. Decision: both, with the record behind its own lock.

- One after-run function runs on every exit path, the exit trap included, so Ctrl-C and SIGTERM still write.
- Each run leaves a start marker with its log window's start. The next run's start finds a marker with no finished
  record, reads that window from the log, and records its reaches before it checks the stop. The marker is cleared
  only after a read and merge that succeeded. A run ended by SIGKILL is covered this way.
- The record has a lock of its own, and each write goes to a temporary file that is then renamed into place. The
  screen lock cannot serve, since `lockf` releases it on SIGTERM to the process group while the child's exit trap
  still runs. A waiting run could then start and write over the trap's write.

A record that cannot be read. Candidates were: refuse; warn and start as if empty; and move it aside and start.
Decision: refuse.

- The refusal names the file and what could not be read. It lists every bundle ID and path a plain scan of the file
  finds.
- It says that after a logout or a restart every entry is harmless, since none matches a running pid and start time,
  so the file is safe to delete then. Only the user deletes it.
- Warning and starting would run unguarded, and that run's own write would replace the file and lose its entries.

The refusal for a process the user cannot reopen by hand. Candidates were: say to log out; print the command that ends
it; and say "reopen it", as for an app. Decision: say it by kind, with logging out as the fallback.

- A named launchd job that launchd starts again: the command that restarts it, such as
  `launchctl kickstart -k gui/<uid>/<label>`. The kind comes from `launchctl print gui/<uid>`. An app that Launch
  Services opened also shows there, under an `application.<bundle>.<n>.<n>` label. Restarting that job does not reopen
  the app, so such a label goes by the app's activation policy instead.
- A regular app: quit it and reopen it. The activation policy comes from `testmanagerd`'s session line, which names
  it only when it is not regular. When the log gave none, an app Launch Services opened takes the policy its
  `Info.plist` declares. Amended 2026-12-18; see Decision Log.
- A process that is not managed, or whose kind is unknown: log out and back in. Ending such a process by hand, such as
  `loginwindow`, would end the login session without save prompts. Amended 2026-12-17; see Decision Log.
- "Reopen it" fails for a process such as CharacterPalette, which has no way to quit in the interface. The stop has no
  override, so that would leave the user stuck.

`CLAUDE.md` "UI Runs and Other Apps" says a session never deletes or edits the record, and never quits, ends, or
reopens an app a refusal names. It tells the user. An agent that ran the printed command would close a terminal's
shells at a moment the user did not pick.

Leaves undone: a checkout from before the stop lands writes no record and checks none.

**Decided by:** proposal-reviewer (autonomous), 2026-12-16

### What happens when the guard itself fails, and to runs outside the Makefile?

Three more cases turned up while settling the four above. The user decided all three at the review gate.

Decision: both failures fail closed, and each run's start reads the log since the last read.

- A run whose write to the record fails exits nonzero, even when its tests passed.
- A start that cannot read a leftover marker's log window, because the window has aged out of the system log,
  refuses. It says why.
- The record keeps the time through which the log was last read. Each Makefile run's start reads the endpoint lines of
  this user's daemons from that time to now, for every test session. So a run from Xcode or a raw `xcodebuild` gets
  recorded at the next Makefile run's start, before that run checks the stop. This subsumes the start marker's read.
- That read rests on a fact nobody has measured. The system log must keep a few days of these lines, and reading them
  at the start must be quick. M5 measures it first, with `log show` over a 3-day window on this Mac. If it fails, the
  read is not built, and the refusal decision's Leaves undone line says what stays unguarded.
- Reading every test session means another worktree's uniterm shows up in the lines. A process counts as the build's
  own when it sits under any checkout's build products.

Amended 2026-12-17; see Decision Log.

**Decided by:** user, 2026-12-17

## Design Decisions (Open)

### Does a run guard against an app that comes in front of uniterm mid-test?

On 2026-12-17 WezTerm came in front of uniterm about 250 ms after a test activated it, and the next click's check for
interrupting elements opened a session into it. See M3's As built block. What brought WezTerm forward is not
confirmed. M3's last bullet raises this case as a new decision. Candidates:

- **No guard.** The after-run list names the reach, the reopen-now line asks the user to reopen the app, and the stop
  refuses a run that could crash it. This is no addition. It leaves the reach itself possible whenever an app comes
  forward during a run.
- **Re-activate uniterm before each pointer event.** A check in the shared test helpers reads the frontmost app
  without accessibility, and activates uniterm when another app is in front. It narrows the window, but cannot close
  it, since an app can come forward between the check and XCUI's own. It adds scope: a wrapper every click must use.
- **Bring the test-owned helper forward before the first test.** Settled earlier as a step that comes back only for
  this case. It would not have covered this reach, since WezTerm came forward after uniterm was active.

Unchecked: what brought WezTerm forward. The run's window, from 23:54:40, may still be in the system log.

## Risks

- **The WezTerm chase does not find what reached the user's apps** — likelihood: medium, impact: high. Chrome,
  Preview, and CharacterPalette were reached too, with no test tied to them. A cause found for WezTerm may not explain
  them. Mitigation: the after-run list names every reach on its first, harmless occurrence, with the test that was
  running. The closing summary asks the user to reopen the app then. The stop covers an app the user has not yet
  reopened when the daemon restarts.
- **Apple changes the log line the reach list reads** — likelihood: medium, impact: high. "requested endpoint for
  process with pid N" is not a published interface. A new macOS or Xcode could reword it. The list would then come up
  empty, so the CI failure, the reopen-now instruction, and the stop would all go quiet with nothing to show it. The
  line that gives each pid its bundle ID and path is unpublished too. Mitigation: a run in which a test launched
  uniterm always opens a session into it. Such a run whose log holds no endpoint line fails its after-run step,
  locally and on CI. A run that only lists the classes, or whose tests all skip, opens none and is not held to this.
  An endpoint whose path cannot be resolved counts as outside the build, so a reworded path line fails loudly.
- **The CI failure fires on system processes outside the build** — likelihood: medium, impact: medium. No one has read
  a full suite's list. WebKit's processes and AppKit's XPC services live outside the build products. Mitigation: M6
  read the list on every CI shard before it turned the failure on. It found no entry outside the build in 27 shards, so
  none was left to decide. An entry that can be neither removed nor shown to be the build's own would have become a
  new decision, with the failure staying off until it was settled. Amended 2026-12-19; see Decision Log.
- **The stop refuses local runs while the user keeps a reached app open** — Happened 2026-12-18, and the user had the
  stop replaced with a warning. See Decision Log. As first written: likelihood: low, impact: medium. The
  terminal the user works in is the likeliest case. Starting the run from another terminal does not help, since the
  stop follows the app. Accepted: the refusal names the app, and reopening it clears the stop. For a terminal, that
  closes its shells at a moment the user picks, instead of a crash at a moment nobody picks. The case needs a reach
  the tests no longer name, and a daemon restart before the user reopens the app. CI still runs every class on each
  pull request.
- **Another worktree's uniterm is reached by this run** — likelihood: low, impact: medium. A debug uniterm that another
  session keeps open from another worktree's build has the same bundle ID. Whether XCUITest attaches to it, or ends it
  at `launch()`, is unchecked. Mitigation: its path sits outside this run's build products, so the list names it if it
  is reached. No run has checked this yet. Amended 2026-12-17; see Decision Log.
- **The helper app trips the project's sandbox check** — likelihood: high, impact: low. `scripts/check-sandbox-off.sh`
  fails unless every target in the project turns the App Sandbox off. Mitigation: M1 builds the helper with the
  sandbox off and outside the app bundle, so ADR-10, which covers shipped helpers, does not reach it.

## Milestones

### M1: Tests stop naming the user's apps

**Status:** DONE

- A test-owned helper app builds as its own target with the UI test bundle, outside the app bundle, with the App
  Sandbox off, and `scripts/check-sandbox-off.sh` passes.
- The six sites that named Calculator go through one helper function. It launches the helper from this build's
  products by URL, never by bundle ID, and quits it in teardown. `grep` finds no `com.apple.calculator` in `UITests`.
- The helper shows one small window at a fixed frame clear of the window frames the tests plant, so it covers no
  uniterm element the tests click.
- `MenuBarUITests.testTheDropDownRendersLikeASystemMenu` no longer names Control Center, and its doc comment no longer
  names the battery capture. `grep` finds no bundle ID outside the build in an `XCUIApplication(bundleIdentifier:)`
  call in `UITests`.
- The UI classes these sites live in pass: `PaneInspectorUITests`, `PendingRequestsUITests`, `QuestionsWireUITests`,
  `TextViewerUITests`, and `MenuBarUITests`.

**As built:**

The helper's window sits at x 0 to 96 and y 0 to 64. The lowest frame any test plants starts at y 80,
in `ScreenshotReviewUITests`, not the y 100 most layouts use. The helper function tells this build's app from another
checkout's copy by bundle path, not bundle ID, and a missing app fails the test. The full suite passed, 485 tests.
`TextViewerUITests.testAnEditedFileReloadsInPlaceAndByRename`, which does not use the helper, failed twice in scoped
runs before that. The helper was not running either time. See its entry under Potential in `spec/flaky-tests.md`.

### M2: Each run lists the processes it reached

**Status:** DONE

- After every local UI run, passing or failing, the UI targets print each process outside the build that the run
  opened a session into, with its bundle ID, pid, and the test that was running. They read it from the run's own
  `testmanagerd` lines, and take only the lines whose test session is this run's runner.
- A process counts as the build's own when its path sits under this run's build products. An app in
  `~/Applications` counts as outside. The path comes from the run's own log, since most reached processes have exited
  by the run's end. It is read from the session lines of the form `<bundle>@<path> processName: X pid: N`, and from
  the lines `Got bundle ID <bundle> and path <path> for pid N`. The fixtures use both. Neither line is a reach by
  itself, since `testmanagerd` logs a session line for every app whose state changes. An endpoint with no live line
  naming its pid before it counts as outside. Amended 2026-12-17; see Decision Log.
- `scripts/report-crash-reports.py` classifies a crash the same way. Today its `/Users/` prefix marks a crash of an
  app in `~/Applications` as the build's own, so that crash gets no warning.
- A run in which a test launched uniterm, and whose log holds no endpoint line, fails its after-run step, locally and
  on CI. A run that only lists the classes, or whose tests all skip, passes it. Whether a test launched uniterm comes
  from the runner's own marks, not from Apple's lines, so a reworded log cannot turn this check off. A window whose
  endpoint lines name a test session that logged no runner mark fails it too, so a lost mark cannot pass an empty list.
- Fixture logs prove the parser. An outside endpoint with its path line yields that entry and the running test's name.
  A log with only the build's own endpoints yields nothing. An unresolvable pid counts as outside. A crash-report
  fixture whose process sits under `/Users/<name>/Applications` is flagged outside the build.

**As built:**

The runner logs two marks of its own: its bundle path at each test's start, and "Launched uniterm" after each launch.
The list reads only runners whose bundle sits under this run's build products, so another checkout's runner in the
same window is left out. Endpoint lines from a session that logged no runner mark fail the list. Both real logs read
here predate the mark, and the parser fails each one that way, naming its runner pid.

The responsible process never appears in `testmanagerd`'s lines, so ownership rests on the path alone. See Decision
Log. A reach takes its identity only from a live line at or before it. In both real logs, every reach had one: all 27 on 2026-12-17 and all
46 on 2026-12-12.

The crash summary treats a process as the build's own when its path sits under the build products. Crash reports on
this Mac redact every path under a home folder or the per-user temporary folder to `/Users/USER/*/<executable>`, but
keep the main image's UUID. For a redacted process, the summary matches that UUID against the LC_UUID of each
executable in the products, read from the Mach-O header. It also counts a process that `xctest` started, as the
package tests' helpers are. A user's app that only shares a name with one of the build's counts as outside. A redacted
`xctest` copy whose parent has exited counts as outside. No CI report was read, so CI's redaction is unchecked.

The Control Center reach of 2026-12-17 logged a "requested endpoint" line at 20:07:22.150, 8 ms after its
interrupting-element line. So the endpoint line names it, and no reach showed up as a session line alone. The same
run reached two more processes outside the build. Chrome, pid 4023, was reached at 20:07:21.054 in the same test.
WezTerm, pid 69378, was reached at 20:07:56.016 in `testExpandingACollapsedTerminalTabShowsItsProcess`. Pids wrapped
within that run. The fixtures copy these lines' shapes. `log show` with the list's predicate over that run's
3-minute window took 2.6 s and gave 555 lines. A full suite's read is not measured.

A CI kept log from an Anka runner, shard 0 on 2026-12-12, holds 152 test starts and 162 endpoint lines. The parser's
endpoint pattern matches all 162. Its session pattern matches all 2,736 session lines, and its other path pattern all
700 "Got bundle ID" lines. The launch check would not fail a CI shard on these line shapes. That log was kept with the
kept-log predicate, not the list's own, so the list's predicate is unchecked on CI.

The first real UI run is the first time the runner marks are logged, since the UI test bundle was not compiled here.
That run should print "N endpoint request(s)" with N above zero, or a list of entries. An error naming a session with
no runner mark means the mark did not match the products folder.

Not run: the UI test bundle's build, since no target the run may use builds it, and a UI run crashed Control Center
earlier this session. The CI read moved to M6, and the check with another worktree's uniterm open moved to M3; see
Decision Log.

### M3: The reach into WezTerm is found and removed

**Status:** DONE

Amended 2026-12-17; see Decision Log.

- `PaneInspectorUITests.testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem` is rerun locally, with no app
  opened by the run. The list shows whether the test opened a session into an app outside the build, and the As built
  block records the result. M6 holds the CI rerun with a long-lived app open that cross-checks it.
- The check with another worktree's uniterm open is not run here. The risk "Another worktree's uniterm is reached by
  this run" stays as written, and the after-run list names that uniterm if a run reaches it.
- The As built block names the `XCUIElement` call in flight at the reach, read from the gesture records.
- When a rerun reproduces it, the cause is named, and the test no longer reaches the app. The rerun shows no endpoint
  into it.
- When neither rerun reproduces it, the As built block says so, with what was tried. The first risk then stays as
  written, and the after-run list names the reach at its next sighting.
- When the cause is that the reach lands on whatever app is in front, bringing the helper forward before the first
  test is raised as a new decision, not built here.

**As built:**

The test was run once with `make test-app-select` at 23:19 on 2026-12-17. The run opened no app of its own, and
WezTerm, pid 69378, was frontmost at the test's start. The after-run list named one reach: WezTerm, at 23:19:18.755,
during this test. The test failed at its header click, with no element labeled "Tab 2". WezTerm crashed at
23:19:22.9 as the run ended. The crash was `EXC_BAD_ACCESS` at 0x20 in `XCTAutomationSupport`, in
`-[XCTAutomationSession initWithAccessibilityFramework:dataSource:]_block_invoke`. Its report is
`wezterm-gui-2026-12-17-231925.ips`. That is the mechanism this proposal describes: an app that holds a session from an
earlier daemon is reached under a new one.

The call in flight was the header's `click()`. The gesture records show the click, its check for interrupting elements,
then "Synthesize event", then "Scroll element to visible" with a scroll by 192.5 and -368.

The kept log confirms these facts:

- The header's frame was `{{1255, 751}, {69, 34}}`, in top-left screen points. The panel's scroll view was
  `{{1244, 98}, {476, 604}}`, so its visible part ended at y 702. The header lay 49 points below it, outside the panel.
- The header's interrupting-element check named only uniterm, pid 65504, and found nothing. So did the scroll view's
  check, which came later.
- Between those two checks, `testmanagerd` looked up WezTerm's bundle and path, and the run requested an endpoint into
  pid 69378 at 18.755. WezTerm was still in the background then.
- The scroll was synthesized at 18.884, at the point 382, 289. That is where the test's last click landed: the Pane
  Inspector item of the Window menu. The menu had closed, and the main window spans y 417 to 1017, so the point lay
  over no uniterm window.
- WezTerm became frontmost at 18.853, before the scroll. The panel hides when uniterm deactivates, which explains the
  missing "Tab 2".

These are inferred:

- Why the endpoint was requested. The lines between the checks are private. The likely cause is XCUI resolving what
  sits at a point outside uniterm's windows, either the header's own hit point or the pointer's spot. WezTerm's window
  sat behind uniterm there, since it was frontmost at the test's start.
- Why WezTerm came forward. A Command key went down at 18.635 and up at 18.852, from no test process: source pid 0, not
  `testmanagerd`. WezTerm became frontmost 1 ms after it went up. That fits a Command-Tab from outside the run. It came
  after the endpoint request, so it did not cause the reach.

The cause is the test's own click on an element outside the visible part of a scroll view, which hands XCUI a point
outside uniterm. M2's list of 2026-12-17 also named a WezTerm reach in
`testExpandingACollapsedTerminalTabShowsItsProcess`, which clicks a collapsed tab's header the same way.

The fix is a call beside `sendWheel`, `clickInScrollView`. It wheels the scroll view until the element lies inside its
visible part, then clicks the element's middle through a coordinate built from the window. A coordinate click never
scrolls. An element that never comes into view fails the test and gets no click. The first wheel that moves the
element sets the wheel's direction, since that follows the machine's scroll setting. The pane inspector's clicks on its
scrolling content all go through it: both tab headers, the title label, the node's Copy, and the terminal mode's Copy.
`TextViewerUITests.testTheContentsSidebarListsMarkdownHeadings` clicks "Section 28" in a sidebar of over 40 headings,
and goes through it too. A search of the other UI tests' clicks on rows, cells, texts, and headers found no other
element that can sit outside a scroll view's visible part. `UnitermUITestCase` is unchanged.

The reach lands on whatever window sits under the point, so the last bullet's case holds in part. The fix keeps the
point inside uniterm's own windows, so no helper needs to come forward for this reach. No new decision is raised.

The fix was checked with two narrowed runs on 2026-12-17, which the user authorized. Neither run opened an app, and
neither left a new crash report:

- At 23:30, the two header tests and `testTheContentsSidebarListsMarkdownHeadings` ran: 3 tests, 0 failures. The list
  said "The UI run opened no session outside the build, in 3 endpoint request(s)."
- From 23:31 to 23:34, all of `PaneInspectorUITests` ran: 23 tests, 1 failure. The list said "The UI run opened no
  session outside the build, in 24 endpoint request(s)."

So the rerun shows no endpoint into WezTerm, and the bullet on a reproduced reach is met.

The failure was `testAPickClickOnAWindowThatIsNotKeyLeavesItUnkeyedAndBehind`, in `openFromWindowMenu`. It failed with
"Invalid parameter not satisfying: point.x != INFINITY && point.y != INFINITY". WezTerm, pid 68607, became frontmost
at 23:31:28.88 during that test, and uniterm came back at 23:31:31.76. So the Window menu item had no point on screen.
M1's run also failed this test, at a different line and for a different reason: it had waited on the screen lock behind
another session's run. This change does not touch `openFromWindowMenu`, so the failure is not caused by this change.
What brought WezTerm forward is not confirmed.

Not run: the rerun with an app outside the build in front, and the run with another worktree's uniterm open. The user
forbade the run from opening any other app on 2026-12-17. See Decision Log.

A later reach, on 2026-12-17, is not this cause. The reach is recorded here because it is the case this milestone's
last bullet names. `make test-app-select UI_TESTS=CanvasUITests` passed at 23:54 to 23:57, and its list named one reach:
WezTerm, pid 68607, at 23:55:02.479, during `CanvasUITests.testADragSendsNoClickToTheDriver`. The result bundle's
activity log confirms these facts:

- The call in flight was the canvas driver's Run button click in `launchCanvasDrawing`, before the test's drag. Its
  check for interrupting elements began at 02.459. At 02.514 it reported one interrupting element: WezTerm's window,
  `{{28, 270}, {1612, 695}}`. XCUI then ran its interruption monitors over that window, activated uniterm again, and
  clicked. The endpoint request at 02.479 falls inside that check.
- uniterm had been activated at 02.198, and the test's wait for the Run button began at 02.207.
- The drag began at 07.259, and its check, like the click on the dot after it, found nothing. Both points lie inside the
  canvas. No other endpoint in the run went outside the build.

So the point was inside uniterm's window, and WezTerm's window lay over it. `clickInScrollView` cannot help: a
coordinate click runs the same check. The UI tests' other `press(forDuration:thenDragTo:)` and
`click(forDuration:thenDragTo:)` calls were read for the M3 cause too. Each starts inside uniterm's window, on the
element its check runs over. Each ends inside the window, or drags the window's corner or title bar, which the window
follows. Where a resize stops at the window's minimum or the screen's edge, the pointer can end outside. Whether the
end of a drag opens a session was not checked, and no run has shown one. None was changed.

What put WezTerm in front between 02.207 and 02.459 is not confirmed. The test's frontmost record is dropped on a
passing test, and a passing run keeps no log. The run's start was 23:54:40, and the system log held about 5 hours at
22:45, so its window can still be read with `scripts/collect-ui-test-log.sh`. That read was not run here. M3's own run
saw WezTerm come forward at 23:19:18.853 and 23:31:28.88 too, the first after a Command key from outside the run.

This is the case the last bullet raises as a new decision. Bringing the helper forward before the first test would not
have covered it, since WezTerm came forward after uniterm was active. The decision is under Design Decisions (Open),
for the user, and nothing is built for it. See Decision Log.

### M4: CI fails on a reach outside the build

**Status:** DONE

- The failure turned on after M1 and M3 landed, and after M6's read left no entry undecided. Until then the CI step
  reported each entry as a warning and did not fail the shard. M6 made the one-word change that turns it on.
- With the failure on, a CI shard fails when its list names a process outside the build, whether or not that process
  still runs. Fixtures prove it. A local run passes on the list alone. Amended 2026-12-19; see Decision Log.

**As built:**

The check is a mode of the list's own script. It reads the JSON the test step wrote, and never asks whether a process
still runs. The app job runs it right after the test step, with a 1-minute limit, so the job's limit rose to 70
minutes. Turning the failure on is one word on the step's run line, `warn` to `fail`. A fixture runs the step's own
command from `ci.yml` both ways.

A list that is missing or cannot be read fails the shard with the failure on, and is a warning with it off. An entry
counts as the build's own only when its owned flag is exactly true. The check step makes the only annotations, and the
list itself makes none. See Decision Log.

The step first ran on CI in the runs M6 read. The local-run fixture that passes with an entry outside the build is
M2's, and is unchanged.

### M6: CI reads the list and the failure turns on

**Status:** DONE

- The list is read on every CI shard of the landed M2 to M4, and the As built block records each entry and whether
  it was removed or shown to be the build's own. An entry that can be neither becomes a new decision in this
  proposal.
- A CI rerun of `PaneInspectorUITests.testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem` with a long-lived app
  open cross-checks M3's local rerun. The As built block records whether its list names that app.
- The CI step that reads the list fails a shard on an entry outside the build, once M1 and M3 have landed and the read
  above left no entry undecided.

The check on a throwaway branch is now M7. Amended 2026-12-19; see Decision Log.

**As built:**

Nothing needed removing. The list was read on the app shards of 9 pull request runs that finished after the list
landed, which is 27 shards. Every shard's list said "The UI run opened no session outside the build". Each run made 527
endpoint requests, 173 on shard 0, 182 on shard 1, and 172 on shard 2. The first two of the 9 runs predate the check
step. The other 7 runs, 21 shards, also ran it, and it agreed with the list each time. No entry was left to decide, so
no new decision came out of the read.

The cross-check ran as a side effect of those runs.
`PaneInspectorUITests.testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem` ran on shard 1 in all 9 and passed.
Finder was a visible process at the start of each shard, and no list names it. The 7 runs that had the check step also
carry M3's fix. The limit: no log shows whether Finder had a window behind uniterm at the click, which is how WezTerm
was reached. So the check is met by its own words, since Finder is a long-lived app that stayed open. It does not show
that the test would leave a window-bearing app alone.

The failure is on. The check step's run line says `--on-outside fail`, and a shard whose list names a process outside
the build, or cannot be read, fails. The step has an id. The step that collects a kept log now also runs when that
check failed, since a shard whose tests passed and whose check failed keeps no log, and its gesture records name the
cause of a reach. The step that keeps the UI test results uploads `ui-run-reaches.json` too. A failed check step
leaves the crash report steps and the upload running, as they run on `always()` and `failure()`. `make test-ci` runs
the shipped step both ways and checks the collection condition and the upload. The throwaway branch that proves a
failing shard on CI is M7, since it needs a push.

One shard, shard 1 of run 50560596816, warned of a crash outside the build. It was Apple's `/bin/zsh`,
`EXC_BREAKPOINT`, "Trying to recursively lock an os_unfair_lock", in a signal handler that interrupted a print.
`XCTAutomationSupport` was not among its images, so it does not count.

### M5: A run warns and stops for an app a past daemon reached

**Status:** DONE

- A run whose list names an app outside the build says, in its closing summary, to reopen that app now.
- The UI targets keep the per-user record in `~/.local/state/uniterm/ui-run-record/`, outside `/tmp`, where the
  system does not purge it. It is merged across runs, written inside its own lock, and pruned of apps that no longer
  run. Each entry keeps the daemon's pid and start time. Amended 2026-12-17; see Decision Log.
- A local run refuses to start while a recorded app still runs with the same pid, start time, and bundle ID, and a
  daemon other than the current one reached it. An entry with no bundle ID matches on its executable path. The
  refusal names each such app. A test proves the fourth crash's pattern: an app reached under one daemon is still
  named after two runs under the next.
- Finding no daemon at a run's start counts as a new daemon.
- No app that a Makefile run reached and recorded can crash after a daemon restart, since a run that would reach it
  again refuses first. This replaces the check that a run under a new daemon "leaves every app of the user's
  running", which no design passes for a reach that no run has recorded.
- `CLAUDE.md` "UI Runs and Other Apps" says what a session does with the list and with a refusal. It tells the user at
  once, and records the refused classes as not run. It never deletes or edits the record, and never quits, ends, or
  reopens an app a refusal names.
- A record written by a newer format with an unknown field keeps that field after an older checkout's run merges it.
  An entry missing a field stops the run. A record with a higher format number refuses and names the file.
- A run ended by SIGTERM writes its reaches from the exit trap. A run ended by SIGKILL leaves a marker, and the next
  run's start records that window's reaches before it checks the stop. The marker stays when that read fails.
- A run queued behind one that SIGTERM ended cannot write over the first run's record write. The record has its own
  lock, and each write is a rename of a finished file.
- An unreadable record refuses the run, names the file, lists the bundle IDs and paths a plain scan finds, and says
  it is safe to delete after a logout or restart.
- The refusal gives the step for each kind of process: quit and reopen for an app, the restart command for a launchd
  job, and logging out for a process that is not managed or whose kind is unknown.
- `make test-ci` points its run at a scratch record, so a real record on the machine neither refuses it nor fails it.
- A run whose write to the record fails exits nonzero, even when its tests passed. A start that cannot read a leftover
  marker's window refuses, and says why.
- First in this milestone: `log show` over a 3-day window on this Mac is timed, and the As built block records whether
  the 2026-12-12 endpoint lines would still be found at that age. When the log keeps enough, each start reads the
  endpoint lines since the record's last read, for every test session. A UI test started from Xcode is then named at
  the next Makefile run's start. When it does not, the As built block says so, and the read is not built.

**As built:**

The log does not keep enough, so the read since the last read is not built. `log show` with the list's predicate
over 3 days from 2026-12-14 22:05 took 48.0 s and returned 17,869 lines. Of those, 799 were endpoint lines, the
earliest at 2026-12-17 17:49:20. A `testmanagerd` read from 2026-12-12 to 2026-12-17 12:00 found 5,142 lines and no
endpoint, session, or test-mark line. So the 2026-12-12 endpoint lines were gone at 5 days. A run outside the
Makefile targets writes no record, as the refusal decision's Leaves undone line says. The start marker's read stays,
since its window is short and recent.

`scripts/ui-run-record.py` keeps the record, and `scripts/run-ui-tests.sh` calls it. Its start step runs once the run
holds the screen. It reads each leftover marker's window, prunes, checks the stop, and then leaves this run's marker.
Its finish step runs from the exit trap. It reads the run's own window from the log, with the list's parser, rather
than the list's JSON. So the shard's class-list run, which keeps no JSON, is recorded too, and a run whose list
failed still records what it can. That is a second `log show` over the run's window.

- An entry keeps the app's pid and start time from `ps`, its bundle ID and path from the log, its executable, and its
  activation policy from the session line. A live session line with no policy reads as regular. In the 23:31 kept log,
  every accessory process's line names its policy, and no line of a regular app does. No third policy was seen, so
  that `testmanagerd` names every policy but regular is inferred. A pid that only a "Got bundle ID" line named has no policy. It keeps the
  reaching daemon's pid, and that daemon's start time only while that daemon still runs and started before the reach.
  A process that started after its reach is the pid's next owner, and is not recorded. Amended 2026-12-18; see
  Decision Log.
- The stop asks whether the daemon that reached the app still runs, with the same pid and start time. No daemon at
  the start, or several, needs no rule of its own. An app matches on pid, start time, and the bundle ID in its
  bundle's `Info.plist`, or on its path when it has no bundle ID. A bundle that cannot be read cannot rule it out.
- The kind comes from `launchctl print gui/<uid>`. A job whose label does not start with `application.` gets the
  `kickstart -k` command. launchd gives an app that Launch Services opened such a label, and restarting it does not
  reopen the app. A regular app gets quit and reopen. An entry with no policy whose pid has an `application.` label
  takes the policy its bundle's `Info.plist` declares: regular unless `LSUIElement` or `LSBackgroundOnly` is set.
  Anything else gets logging out. Amended 2026-12-18; see Decision Log.
- The finish step prints the reopen-now lines, with the same step by kind, for each app it recorded.
- Each run logs a line with its marker's token through `logger`, at the default level of the endpoint lines, before
  it writes the marker. A leftover marker whose line the log no longer holds has aged out, and the start refuses. A
  finish whose own line is missing prints a warning and passes. A finish whose marker another run already read says
  so instead. `logger -t uniterm-ui-run` lands as a `Df logger[...]` line, which the record's predicate matches.
- The log store held about 5 hours at 22:45 on 2026-12-17. Its oldest kernel and launchd line was at 17:52, and its
  oldest `testmanagerd` line at 18:30. So a run ended by SIGKILL, followed by a gap of a few hours, makes every later
  start refuse. That lasts until the user logs out and deletes the marker.
- A leftover window whose runner launched uniterm with no endpoint line refuses too, since its reaches are unknown.
  Endpoint lines from a session with no runner mark are recorded, as outside the build. The refusal for a marker names
  it and says it is safe to delete after a logout or a restart.
- `make test-ci` exports `UNITERM_UI_RECORD_DIR` to a scratch folder, and fakes `ps`, `launchctl`, `logger`, and
  `log`. Its fixtures call the runner directly. Every Makefile UI recipe clears the variable in its own text, so no
  value in the environment or on the command line moves a make run off the user's record. A fixture reads each
  recipe with `make -n` to prove it. The record runs on CI too. A CI runner starts with no record, so it never refuses
  there.

`CLAUDE.md` "UI Runs and Other Apps" now says what a session does with the reopen-now lines and with a refusal. It
also corrects "The daemon does not restart by itself between runs." launchd logged "service inactive" for it at
21:09:24 on 2026-12-17, about 55 minutes after its last run, with no crash report. So the stop fires after any idle
gap while a reached app still runs.

Not run: a real UI run. Chrome, WezTerm, and Finder still hold sessions from a daemon that exited, and no record
names them, since they were reached before the record existed. So no UI run starts until the user reopens them. The
review read that `ps -o comm` gives full paths on this Mac. The first real run's start should pass, and its finish
should write the record with no warning about the window's log line.

A real run did write the record, on 2026-12-17: `CanvasUITests` at 23:54. Its finish
recorded WezTerm, pid 68607, with its executable, and told the user to log out for it. The list's JSON gave every
reach, uniterm's own included, an activation policy of null. The kept log of 23:31 shows why: of its session lines,
only accessory processes carry "activation policy:", and none of the 86 for WezTerm or the 122 live ones for uniterm
do. The fixtures had written "activation policy: regular", a line `testmanagerd` never logs. The fix and its fixtures
are in the Decision Log. The WezTerm entry already in the record has no policy. WezTerm's `Info.plist` sets neither
`LSUIElement` nor `LSBackgroundOnly`, so the entry gets quit and reopen once launchd lists the pid under an
`application.` label. That label was not read here.

### M7: A throwaway branch proves the failing shard on CI

**Status:** DONE

- A throwaway branch whose test names an app outside the build fails its shard, and the As built block records it.
  The branch needs a push the user approves. Until it runs, the proof is the fixture in `make test-ci` that runs
  `ci.yml`'s own check command on a list that names an outside process.

**As built:**

The user approved the push on 2026-12-19. Draft PR #283 held main, the CI half of M6's change, and one test added to
`WindowChromeUITests` that launches TextEdit by its bundle ID. It was closed unmerged, and its branch is deleted. Its CI
run was 50575840236, attempt 1:

| Shard | Tests | Reach check | Result |
|---|---|---|---|
| 0 | 159 passed | nothing outside the build, in 173 reaches | pass |
| 1 | 165 ran, 1 skipped, 0 failed | nothing outside the build, in 182 reaches | pass |
| 2 | 164 passed, the TextEdit test among them | TextEdit, pid 45059, with the test's name | fail |

So the check alone failed shard 2. The required `ci` check failed with it. The shard then collected its kept log and
uploaded it with `ui-run-reaches.json`. Both were downloaded and read. The list holds TextEdit as its one entry outside
the build, and the kept log holds the endpoint request for the same pid at the same time.

One package shard of the same run failed too, on a hang the branch did not cause. See "Package tests past the 120 s
limit, with every dispatch thread blocked under PDFKit and Vision" in `spec/flaky-tests.md`.

## Decision Log

- 2026-12-12: Drafted from the bug file by a triage run. (bug triage) The run built nothing, since each fix left is a
  design call or rests on an unchecked fact. The removed guard and the declined report to Apple are recorded in
  Motivation as closed.
- 2026-12-15 (discovery run): A CI repro, draft PR #256, closed unmerged, and a research pass checked the facts M1
  named. The results are under "Facts checked on 2026-12-15". M1 was a design spike, which is not a milestone. It is
  removed, and M2 is now M1. No queue row names either. The user decided on 2026-12-15 not to create virtual machines
  or more user accounts on this Mac, so the guest timing, the guest's disk, and the second-session start stay
  unchecked. Correction of fact: Motivation said "XCUITest reads the frontmost app before each event. Whatever the
  user left in front gets a session." The repro gave no session to the app in front at an event. No decision was
  made.
- 2026-12-15: Review start: 1 milestone, 0 settled decisions, 3 risks, no `**Live after:**` lines or row gates, no
  queue rows. Out of scope: the removed run guard, a report to Apple, and the daemon's own crash. The user asked for
  an autonomous review of the three open questions. Baseline commit: "Record what discovery found for the six draft
  proposals".
- 2026-12-15: Correction of fact. Motivation said "After it, the next run puts every long-lived app it reaches at
  risk." The bug file's fourth crash, on 2026-12-12 at 23:02, came under a daemon nearly two days old, which had
  served two runs before. So an app stays exposed for as long as it outlives a restart, until the first run that
  opens a session into it under the new daemon. Motivation now says so, and names that crash.
- 2026-12-15: Correction of fact. Motivation said "A Calculator the user had open before the run is driven by four
  tests, since the helper leaves it running." Six tests drive it, and one test names Control Center. Motivation now
  lists them, and names the fourth crash's lead on how the run reached WezTerm.
- 2026-12-15 (autonomous): Close every reach the tests name, list each run's reaches into other processes after every
  run, and chase the 2026-12-12 reach into WezTerm now. A full close needs a guest or a second account on this Mac,
  which the user decided against, or local runs sent to CI. Converged in 1 pass.
- 2026-12-15 (autonomous): The six Calculator call sites move to one helper function that drives a test-owned helper
  app, built outside the app bundle. The Makefile does not bring the helper forward, since being in front gave no
  app a session. Converged in 1 pass.
- 2026-12-15 (autonomous): Drop the battery drop-down capture from `MenuBarUITests`, so no test names Control
  Center. UTERM-076's check against it is done. Converged in 2 passes.
- 2026-12-15 (autonomous, addition): CI fails for any process outside the build that a run opened a session into,
  once every shard's list has been read. Every entry is printed locally and on CI, and a local run passes on the list
  alone. Brings in a new CI failure on every pull request. Converged in 2 passes.
- 2026-12-15 (autonomous, judge, addition): A run tells the user to reopen each reached app now. A carried per-user
  record keeps each reach with the daemon that made it. A local run refuses to start while a recorded app that
  another daemon reached still runs, with no override. The judge ruled after three passes, on the budget trigger. The
  line alone reaches an agent-driven run only after that run may have crashed the app. This narrows Motivation's
  statement that the removed guard is not reopened. Motivation said "Two things were tried or decided already, and
  this proposal does not reopen them". It now says that guard's set stays retired, and that a stop for the reached
  apps comes back.
- 2026-12-15 (autonomous): Risks rewritten for the settled design. The three risks before named a guest or a second
  session, and a helper in front. No decision builds those, so they are withdrawn. Five risks replace them, each
  mitigated or accepted. The one accepted is that the stop refuses local runs while the user keeps a reached app open.
- 2026-12-15 (autonomous): Milestones rewritten for the settled design. M1 "Build the chosen mechanism" had no queue
  row, so its number was free. It is now four milestones: tests stop naming the user's apps, each run lists the
  processes it reached, the reach into WezTerm is found and removed, and a run warns and stops for an app a past
  daemon reached.
- 2026-12-15 (autonomous): Coherence review, first pass. Fixes:
  1. The stop follows the app, so starting a run from another terminal does not clear it. The decision and the
     accepted risk said it did. Both now give the real way out, which is reopening the app.
  2. Correction of fact: "one of 46 endpoint requests went outside the build" is two of 46, Calculator and WezTerm.
  3. Correction of fact: the lead said the WezTerm reach came "about 60 ms after its click on a context menu item". It
     came after a click on a Window menu item, during a check for interrupting elements, before the panel scrolled.
  4. The record moves out of `/tmp`, since `tmp_cleaner` purges it nightly. Each entry keeps the daemon's start time
     too, since pids wrap within days.
  5. The CI failure moves to its own milestone, M4, after M1 and M3. An entry the WezTerm chase owns cannot be
     removed before the chase lands. An entry that can be neither removed nor owned becomes a new decision, and no
     allowlist is built. The stop is now M5.
  6. M3 reruns the test locally too, and records a result when neither rerun reproduces the reach.
  7. Risk 2's premise is narrowed to runs that launch uniterm. Another worktree's uniterm is a new risk.
  8. M1 and M2 gain checks that can fail: a fixed frame for the helper's window, and fixture logs for the parser.
- 2026-12-15 (autonomous): Growth stop on the stop for reached apps. The coherence review found four more cases that
  exist only because of it: the record's format across worktrees at different commits, a run interrupted before it
  writes the record, an unreadable record, and the refusal's wording for a system process. They are held, not built,
  and the question of whether the stop stays goes to the review gate.
- 2026-12-15 (autonomous): Coherence review re-check converged. Correction of fact: the lead said "`testmanagerd` was
  checking for interrupting elements over a 69 by 34 element when it looked up WezTerm." The check had ended 63 ms
  before the lookup, on the same thread. Four checks are routed: M3 names the call in flight at the reach and places
  its rerun app as WezTerm was. M2 reads paths from the session lines, and decides that a test launched uniterm from
  the runner's own marks. M5 matches an entry with no bundle ID on its path.
- 2026-12-16: Review gate, first call. The user kept the stop for reached apps, with its four held cases, as the
  growth question's keep answer. The four cases resume under autonomous mode. The user kept CI failing on a reach
  outside the build. The user narrowed the old milestone check "leaves every app of the user's running" to recorded
  apps, now an M5 check. The user answered the question on the 2026-12-15 decision about virtual machines and user
  accounts with a question of their own, so nothing rests on a new reading of it yet.
- 2026-12-16: The user said a VM needs a stated reason. The settled design needs none. The one reason a VM was listed
  was to keep every app out of reach from a reach nobody has explained. The after-run list, the reopen-now
  instruction, and the stop cover that case on this Mac. So the reading the review used stands: no guest and no
  second account is part of the design.
- 2026-12-16 (autonomous): The four held cases are settled, after the user's keep. The record keeps unknown fields,
  reads a missing field as a stop, and refuses a newer format. An interrupted run writes from its exit trap, and
  leaves a marker the next run reads. The record has its own lock and atomic writes, since `lockf` releases the
  screen lock on SIGTERM while the exit trap runs. An unreadable record refuses and lists what it can. The refusal
  gives a step for each kind of process, with logging out as the fallback. `CLAUDE.md` forbids a session from deleting
  the record or acting on a refusal. Converged in 1 pass.
- 2026-12-16 (autonomous): Growth stop again on the stop for reached apps. The same pass found three more cases the
  keep did not name: a run whose record write fails, a marker whose log window has aged out of retention, and reading
  the log at each start for runs the Makefile did not start. The last one would also change the user's decision's
  Leaves undone line. All three are held for the review gate.
- 2026-12-16 (addition): Review gate, second call. The user chose to fail closed on a failed record write and on a
  marker window that aged out of the log. The user chose to read the log since the last read at each start, so runs
  outside the Makefile get recorded, if a 3-day log read proves workable first. Changed by the user: the refusal
  decision's Leaves undone line said "a run outside the Makefile targets, such as a raw `xcodebuild` or Xcode's own
  test button, writes no record and meets no stop." It now says such a run meets no stop of its own, and is recorded
  at the next Makefile run's start.
- 2026-12-16: Accepted. No decision earns an ADR. Each governs how this project runs its own tests, and `CLAUDE.md`
  "UI Runs and Other Apps" is their home.
- 2026-12-17: Scheduled as UTERM-082 M1-M5 in queue.md.
- 2026-12-17 (work-queue, best guess): Split M6 from M2 to M4, since the run never pushes, and reading CI's list
  needs CI shard runs of the landed work. Queue row `UTERM-082 M6` added. M4 still builds the shard check, fixture
  tested, with the CI step warning instead of failing. The text moved:
  1. M2 said "The list is read on every CI shard, and the As built block records each entry and whether it was
     removed or shown to be the build's own. An entry that can be neither becomes a new decision in this proposal."
     It is now M6's first check.
  2. M3 said "A CI rerun with a long-lived app open is the cross-check. Each list shows whether the test opened a
     session into that app, and the As built block records both results." The CI rerun is now M6's second check.
  3. M4 said "The failure turns on only after M1 and M3 have landed, and after M2's read left no entry undecided." It
     now names M6's read, and says the CI step warns until M6 turns the failure on.
  4. M4 said "A CI shard fails when its list names a process outside the build, whether or not that process still
     runs." It now says so of the failure once on, proved by fixtures.
  5. M4's check "A throwaway branch whose test names an app outside the build fails its shard, and the As built block
     records it." is now M6's last check.
  6. The third risk's mitigation said "M2 reads the list on every CI shard before the failure turns on in M4." It now
     names M6.
- 2026-12-17 (work-queue, best guess): Correction of fact in M2. It said "It is read from the session lines of the
  form `<bundle>@<path> processName: X pid: N`, which the fixtures use too." The run of 2026-12-17 resolved Control
  Center and Chrome through "Got bundle ID ... and path ... for pid N" lines as well. It also logged session lines for
  Chrome while no endpoint reached it. So both lines give a path, and neither is a reach.
- 2026-12-17 (work-queue, best guess): M2 built. The user decided none of these.
  1. The runner marks its bundle path and each launch of uniterm in its own test-marks log category.
  2. A reach is listed once for each pid, path, and test. A pid takes the process its last live line named at or
     before the reach. A line that says the process is not running ends that identity. A pid with no such line is
     unresolved, which counts as outside. No real reach in either kept log needed a line after it.
  3. The list's own failure exits 1, and the UI targets then fail the run. A failed list prints no summary line that
     reads as clean. A window with no endpoint lines and no runner of this build lists nothing and passes. Endpoint
     lines from a session with no runner mark fail the list.
  4. Every reach, the build's own included, goes to `ui-run-reaches.json` beside the kept log, with its daemon and
     session pids, for M4 and M5 to read. The file is written only for a list that was read whole.
  5. A crash report's redacted process is the build's own when its main image's UUID is the LC_UUID of an executable
     in the products, or when `xctest` started it. A redacted `xctest` copy whose parent has exited counts as outside.
- 2026-12-17 (work-queue, best guess): M2's check "One test runs with another worktree's uniterm open, and the As
  built block records what the list shows." moved to M3, the next milestone with a local UI rerun. UI runs stopped
  this session, so M2 could not run it. The risk "Another worktree's uniterm is reached by this run" said "Mitigation:
  M2 runs one test with another worktree's uniterm open". It now names M3.
- 2026-12-17 (work-queue, override pending): The user's decision on what a run does with an outside entry says the
  build owns a process when "its path sits under this run's build products, or its responsible process does." The
  second half is not built. `testmanagerd`'s lines never name a responsible process, and most reached processes have
  exited by the run's end. A process uniterm starts outside the products, such as a WebKit content process, counts as
  outside. The decision's text stands, with a Pending override under it, until the user answers.
- 2026-12-17 (work-queue, best guess): M2's ownership check amended to match what is built. It said "A process counts
  as the build's own when its path sits under this run's build products, or its responsible process does." and "An
  endpoint whose path or owner cannot be resolved counts as outside." It now names the path alone, and an endpoint
  with no live line naming its pid before it. M2's launch check also says that endpoint lines from a session with no
  runner mark fail the list.
- 2026-12-17: Correction of fact. Two decisions named a responsible process, which nothing can read:
  `testmanagerd`'s lines never name one, and most reached processes have exited by the run's end. "What does a run do
  when its after-run list names a process outside the build?" said "The build owns a process when its path sits under
  this run's build products, or its responsible process does." "What happens when the guard itself fails, and to runs
  outside the Makefile?" said "A process counts as the build's own when it sits under any checkout's build products,
  or the runner is its responsible process." Both now name the path alone. The Pending override that recommended this
  is removed. A process uniterm starts outside the products, such as a WebKit content process, counts as outside.
  The user approved this fix on 2026-12-17. Both decisions were the user's of 2026-12-16, with the responsible-process
  half. They are now the user's of 2026-12-17, by path alone.
- 2026-12-17 (work-queue, best guess): M4 built. The user decided none of these.
  1. A shard's list that is missing or cannot be read fails the shard once the failure is on, and is a warning while it
     is off. Its reaches are unknown, and a missing list must not pass for an empty one.
  2. The check step owns the GitHub annotations. M2's list made a warning annotation for each entry outside the build
     during the test step. It no longer does, since the check step would repeat each one. The list's plain lines stay
     in the test step's log.
  3. The failure is switched by a required option on the step's run line, with no default, so the shipped state is
     visible in `ci.yml` and the flip is one word.
- 2026-12-17 (work-queue, best guess): M5's record check amended. It said "The UI targets keep the per-user record in
  a folder outside `/tmp` that the system does not purge, and that a sandboxed session in this project can read and
  write. `~/.config` is denied to those sessions." `log show` refuses to run in the sandbox, with "Cannot run while
  sandboxed", so every UI run already runs outside it, and the sandbox clause guards nothing. The record now lives in
  `~/.local/state/uniterm/ui-run-record/`, and the check names it. The check also says the record's lock is its own,
  as the record decision already says.
- 2026-12-17 (work-queue, best guess): The read since the last read is not built. The 3-day `log show` held endpoint
  lines only from that day, and the 2026-12-12 ones were gone at 5 days. The decision made the read conditional on
  that measurement, so this applies it.
- 2026-12-17 (work-queue, best guess): M5 built. The user decided none of these.
  1. The exit trap's write reads the run's window from the log itself, not the list's JSON, so a run with no JSON is
     recorded too.
  2. A marker's window counts as aged out when the log no longer holds a line the run logged through `logger` at its
     start. That line's retention matching the endpoint lines' is unmeasured.
  3. A leftover window whose runner launched uniterm with no endpoint line refuses, as a window that cannot be read.
     A refusal for a marker says the marker is safe to delete after a logout or a restart, as the unreadable record's
     does.
  4. Endpoint lines from a session with no runner mark are recorded as outside the build, not dropped.
  5. The stop asks whether the reaching daemon still runs with the same pid and start time. A launchd job gets
     `kickstart -k` only when its label is not Launch Services' `application.` label.
  6. The record runs on CI too, with no switch. A fresh runner has no record, so it never refuses there.
- 2026-12-17 (work-queue, best guess): The refusal decision narrowed to what M5 builds. Its kickstart bullet said "A
  background app job, or a named launchd job that launchd starts again: the command that restarts it, such as
  `launchctl kickstart -k gui/<uid>/<label>`. The kind comes from `launchctl print gui/<uid>` and the app's activation
  policy." launchd lists every app Launch Services opened under an `application.` label, and restarting that job does
  not reopen the app. So only a job with another label gets the command. An `application.` job goes by its activation
  policy: quit and reopen for a regular app, and logging out otherwise.
- 2026-12-17 (work-queue, best guess): Correction of fact in `CLAUDE.md` "UI Runs and Other Apps". It said "The daemon does not restart by
  itself between runs." launchd logged "service inactive: com.apple.testmanagerd" at 21:09:24 on 2026-12-17, about 55
  minutes after its last run, with no crash report. It now says the daemon exits after about an hour idle, and the next
  run starts a new one.
- 2026-12-17 (work-queue, best guess): M3's two checks that need another app amended to what ran. The user forbade
  the run from opening any other app on 2026-12-17. The first bullet said "`PaneInspectorUITests.testATabsMarkersShow
  InItsSectionAndGoWhenTheTabDropsThem` is rerun locally, with an app outside the build in front that the user is not
  running. That app is quit after the run. The list shows whether the test opened a session into that app, and the As
  built block records the result. M6 holds the CI rerun that cross-checks it." The second said "One test runs with
  another worktree's uniterm open, and the As built block records what the list shows." The third said "The rerun app
  is in front at the test's start and behind uniterm at the point of the reach, as WezTerm was." The rerun now opens
  no app, the worktree check is not run, and the third bullet is gone. The risk "Another worktree's uniterm is reached
  by this run" said "Mitigation: M3 runs one test with another worktree's uniterm open, and records what the list
  shows." It now says no run has checked it.
- 2026-12-18 (work-queue, best guess): The reach into WezTerm during
  `CanvasUITests.testADragSendsNoClickToTheDriver` is not a point outside uniterm's window. The Run button's check for
  interrupting elements found WezTerm's window over the button, so no test was changed. M3's last bullet raises this
  case as a new decision: whether anything should stop another app from coming in front during a run. It goes to the
  user, and nothing is built for it. Bringing the helper forward before the first test would not have covered this
  reach. M3's As built block records the facts.
- 2026-12-18 (work-queue, best guess): Correction of fact in M5. The refusal and the reopen-now lines said to log out
  for WezTerm, a regular app. `testmanagerd` names a session's activation policy only when it is not regular, and the
  list read a line with none as no policy. The fixtures had written "activation policy: regular", which the real log
  never holds. A live session line with no policy now reads as regular. An entry with no policy whose pid launchd lists
  under an `application.` label takes the policy its bundle's `Info.plist` declares. That covers an entry recorded
  before this fix, and a reach the log named only through a "Got bundle ID" line. Launch Services opened such an app,
  and a quit costs the user far less than a logout. An app whose `Info.plist` sets `LSUIElement` or `LSBackgroundOnly`
  still gets logging out. The refusal decision's bullet "A regular app: quit it and reopen it. The activation policy
  comes from `testmanagerd`'s session line." and M5's As built block now say so. `make test-ci` fixtures write the
  real line's shape, and two of them failed before the fix.
- 2026-12-18 (user): The stop for an open app is replaced with a warning, and the run goes on. This supersedes the
  stop the user kept on 2026-12-16. The stop blocked a run because WezTerm was open, and clearing it meant quitting
  the app the stop was there to protect. M5's exit criteria that name a refusal for an open app now mean the warning.
  A record or a leftover window that cannot be read, and a record that cannot be written, now warn too. A crash of
  another app no longer stops a session's UI runs. Correction of fact: the user works in a terminal multiplexer, so a
  crash of the terminal app does not end its shells.
- 2026-12-19 (work-queue, best guess): M6 built, and its last check split into M7, since the run never pushes. The user
  decided none of these.
  1. M6's last bullet said "A throwaway branch whose test names an app outside the build fails its shard, and the As
     built block records it." It is now M7. M6's text names where the check went. Queue row `UTERM-082 M7` added. Until
     M7 runs, the proof is the fixture that runs `ci.yml`'s own command.
  2. M4's first bullet said "The failure turns on only after M1 and M3 have landed, and after M6's read left no entry
     undecided. Until then the CI step reports each entry as a warning and does not fail the shard. M6 makes the
     one-line change that turns it on." It now says M6 turned it on. M4's As built block said "The step has not run on
     CI, since the run never pushes. M6's read is its first run there." It now says the step first ran in the runs M6
     read.
  3. The third risk's mitigation said "M6 reads the list on every CI shard before it turns the failure on. An entry
     that can be neither removed nor shown to be the build's own becomes a new decision, and the failure stays off until
     it is settled." It now records that M6 read 27 shards and found no entry outside the build.
  4. The collection step's condition and name changed with the failure. It ran only when the test step did not succeed,
     and was named "Collect kept log if test step did not complete". It now also runs when the reach check failed, and
     is named "Collect the kept log if the shard did not keep one". The upload also carries `ui-run-reaches.json`.
  5. The cross-check is met by its own words. Finder stayed open and no list names it. No log shows whether Finder had
     a window behind uniterm at the click, so the check does not show that a window-bearing app is left alone.
  6. The outside-process decision's text is the user's, and is unchanged. Its sentence "Before the failure turns on,
     the list is read on every CI shard" is now done.

## References

- `spec/bugs/20261209-ui-test-run-crashed-finder-and-the-frontmost-app.md`
- `spec/bugs/20261209-testmanagerd-crashed-as-a-ui-run-ended.md`
- `spec/reports/20261210-ui-run-app-crash-cause.md`
- `CLAUDE.md` "UI Runs and Other Apps"
- space-armada/uniterm PR #256, the 2026-12-15 reach repro, closed unmerged. Its branch is
  `agent/discovery/uterm-082-reach` on the fork
- Tart's quick start, https://tart.run/quick-start/, for the 25 GB base image
