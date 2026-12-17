# UTERM-082: A Local UI Run Cannot Crash the User's Apps

**Status:** draft
**Created:** 2026-12-12
**Updated:** 2026-12-12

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
- XCUITest reads the frontmost app before each event. Whatever the user left in front gets a session.
- A Calculator the user had open before the run is driven by four tests, since the helper leaves it running.

Two things were tried or decided already, and this proposal does not reopen them:

- A guard that stopped a local run after a daemon restart landed as "Stop a UI run that would crash apps an earlier
  run reached". It was removed the same week by "Remove the guard that stopped local UI runs". It blocked every local
  run until other apps were reopened, for a case seen once in 17 days.
- A report to Apple. The bug file records that the user decided against it on 2026-12-10. It is out of scope here.

Fixing the daemon's own crash is also out of scope. It belongs to its bug.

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

No candidate is ranked yet. Each rests on a fact that M1 checks.

- **Run local UI tests in a macOS virtual machine.** This is the complete option. The guest holds none of the user's
  apps, so no run can reach one, whatever the daemon does. It also frees the user's screen and keyboard during a run.
  It costs 60 to 100 GB of disk and a setup step. Unchecked: which tool runs the guest, how much slower the suite
  gets, and whether the display, WebKit, and MapKit tests behave the same inside it. Some terminal tests already fail on
  the host when its display is off, so a guest's display is a real question.
- **Run local UI tests in a second login session.** A second user account holds none of the user's apps either. It
  needs no disk for a guest. Unchecked: whether a UI run can start in a session that is not in front, and whether each
  login session gets its own `testmanagerd`.
- **A test-owned app in both exposed places.** The Makefile's UI targets bring a small helper app forward before the
  first test, so XCUITest's own reads land on it. The four tests that bring Calculator forward bring the helper
  instead, so a Calculator the user left open is never driven. This changes nothing about how a run starts. Unchecked:
  whether XCUITest reads only the frontmost app, or every app that comes forward during a run. If it reads more, this
  option leaves the user's apps exposed whenever one comes forward.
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
- **The helper app does not draw XCUITest's reads** — likelihood: unknown until M1, impact: high. If XCUITest reads
  apps other than the one in front, the helper leaves the user's apps exposed and the bug stays. Mitigation: M1's CI
  repro settles it before the mechanism is chosen.
- **Local UI runs get slower or harder to start** — likelihood: medium, impact: medium. A guest adds boot and sync
  time to every scoped run, and scoped runs are how most fixes are checked. Mitigation: M1 measures one scoped class
  both ways.

## Milestones

### M1: Check the facts the mechanisms rest on

**Status:** NOT STARTED

Milestones after this one wait for the open questions above. This one runs before they are settled, since it is what
settles them. Its CI repro needs a pushed branch, so it needs the user's approval to push.

- A CI repro like the one in the cause report shows which apps hold `XCTAutomationSupport` after a run with a helper
  app in front and a second app that comes forward mid-run. It never runs on the user's machine.
- A note names a tool that runs a macOS guest on this machine, with the disk it took.
- One scoped UI class is timed on the host and in the guest.
- The classes that reach the display, WebKit, and MapKit run in the guest, and each difference from the host is
  listed.
- A note says whether a UI run starts in a second login session, and whether that session has its own daemon.

### M2: Build the chosen mechanism

**Status:** NOT STARTED

- A local UI run that starts under a new `testmanagerd` leaves every app of the user's running.
- `CLAUDE.md` "UI Runs and Other Apps" says what a session still checks after a run.

## Decision Log

- 2026-12-12: Drafted from the bug file by a triage run. (bug triage) The run built nothing, since each fix left is a
  design call or rests on an unchecked fact. The removed guard and the declined report to Apple are recorded in
  Motivation as closed.

## References

- `spec/bugs/20261209-ui-test-run-crashed-finder-and-the-frontmost-app.md`
- `spec/bugs/20261209-testmanagerd-crashed-as-a-ui-run-ended.md`
- `spec/reports/20261210-ui-run-app-crash-cause.md`
- `CLAUDE.md` "UI Runs and Other Apps"
