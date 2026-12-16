# UTERM-082: A Local UI Run Cannot Crash the User's Apps

**Status:** draft
**Created:** 2026-12-12
**Updated:** 2026-12-15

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
  `spec/bugs/20261209-testmanagerd-crashed-as-a-ui-run-ended.md`. After it, the next run puts every long-lived app it
  reaches at risk.
- Local runs reached apps that no test names. WezTerm, Chrome, Preview, and CharacterPalette each held a session. How
  a run reached them is unknown. A CI repro on 2026-12-15 found that being in front when XCUITest sends an event is not
  enough. See "Facts checked on 2026-12-15".
- A Calculator the user had open before the run is driven by four tests, since the helper leaves it running.

Two things were tried or decided already, and this proposal does not reopen them:

- A guard that stopped a local run after a daemon restart landed as "Stop a UI run that would crash apps an earlier
  run reached". It was removed the same week by "Remove the guard that stopped local UI runs". It blocked every local
  run until other apps were reopened, for a case seen once in 17 days.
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

None yet.

## Design Decisions (Open)

### Does uniterm close the exposure that is left?

Candidates, with "no change" first:

- **No change.** The rules in `CLAUDE.md` stay the whole answer. The exposure left needs the daemon to crash by
  itself, which was seen once in 17 days. When it happens, the next local run may crash the app in front and any open
  Calculator. Unsaved work in those apps is lost. The session's check after the run reports it, and does not prevent
  it. The bug would close as won't fix, which only the user decides.
- **Keep the user's apps out of reach**, by one of the mechanisms in the next question.

### Which mechanism keeps the user's apps out of reach?

No candidate is ranked yet. Each rested on a fact the 2026-12-15 checks looked at. What they found is under "Facts
checked on 2026-12-15", and each candidate below names what stays unchecked.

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

### Does a local run say when it starts under a new daemon?

This is separate from the mechanism, and only matters when the user's apps stay in reach.

- **No.** As today. The session learns of a crash from the reports folder after the run.
- **A line, and no stop.** The UI targets record the daemon each run ended under. A run that starts under another
  daemon prints one line that names the apps at risk, and goes on. This is the removed guard's record without its
  stop. It prevents nothing by itself. It tells the user which apps to reopen before the run ends.

## Risks

- **A virtual machine or a second session changes what the UI tests prove** — likelihood: medium, impact: medium.
  Tests that need a real display, WebKit's GPU process, or MapKit may pass or fail differently there. Mitigation: M1
  runs the classes that reach each of the three in the candidate setup, and compares them with a run on the host,
  before any decision rests on it.
- **The helper app does not draw XCUITest's reads** — likelihood: high, impact: high. The 2026-12-15 CI repro gave no
  session to the app in front, so there was no read for a helper to draw. The local reach of WezTerm and Chrome stays
  unexplained, so a helper may leave it in place. Mitigation: none yet. Choosing a mechanism waits on that cause, or on
  a mechanism that keeps every app out of reach whatever the cause.
- **Local UI runs get slower or harder to start** — likelihood: medium, impact: medium. A guest adds boot and sync
  time to every scoped run, and scoped runs are how most fixes are checked. Mitigation: none measured. The slowdown on
  this Mac stays unchecked, since the user decided not to create a guest on it.

## Milestones

Milestones wait for the open questions above.

### M1: Build the chosen mechanism

**Status:** NOT STARTED

- A local UI run that starts under a new `testmanagerd` leaves every app of the user's running.
- `CLAUDE.md` "UI Runs and Other Apps" says what a session still checks after a run.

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

## References

- `spec/bugs/20261209-ui-test-run-crashed-finder-and-the-frontmost-app.md`
- `spec/bugs/20261209-testmanagerd-crashed-as-a-ui-run-ended.md`
- `spec/reports/20261210-ui-run-app-crash-cause.md`
- `CLAUDE.md` "UI Runs and Other Apps"
- space-armada/uniterm PR #256, the 2026-12-15 reach repro, closed unmerged. Its branch is
  `agent/discovery/uterm-082-reach` on the fork
- Tart's quick start, https://tart.run/quick-start/, for the 25 GB base image
