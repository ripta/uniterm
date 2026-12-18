# A UI test run crashed Finder and the user's frontmost app when it ended

**Status:** proposed 2026-12-12. See [UTERM-082](../proposals/UTERM-082-a-local-ui-run-cannot-crash-the-users-apps.md).
**Estimate:** large; three non-trivial decisions. The cause is in Apple's code. The decisions are whether to close the
exposure that is left, which mechanism keeps the user's apps out of reach, and whether a run says when it starts
under a new daemon. UTERM-082 carries them. The proof of the cause is in
`spec/reports/20261210-ui-run-app-crash-cause.md`.
**Found:** 2026-12-09, in the work for UTERM-062 M5

## Observed

`make test-app-select UI_TESTS='MapViewerUITests LayoutUITests FileOpenUITests PaneInspectorUITests'` ran from
22:41:10 to 22:50:13 local time. Its last test finished at 22:50:02. At 22:50:02 WezTerm died with a segfault, and
Finder died 19 ms later with the same exception, address, and stack. WezTerm was the user's terminal, in front of
the screen when the run started. Neither app is part of uniterm.

Both crash reports show the same thread, on a global dispatch queue, with no code of the app's own on it:

```
EXC_BAD_ACCESS (SIGSEGV), KERN_INVALID_ADDRESS at 0x0000000000000020
XCTAutomationSupport  __66-[XCTAutomationSession initWithAccessibilityFramework:dataSource:]_block_invoke + 200
libdispatch.dylib     _dispatch_call_block_and_release
```

`XCTAutomationSupport` is the private framework XCUITest loads into an app when a test reads or drives it. The
frame is a block that the session's initializer made. It ran when the run ended, in both apps at once. That fits a
handler for the test runner going away. This reading is a guess from the stack. Nothing confirms it.

The same four classes ran once before, from 22:13:09 to 22:21:40. `testmanagerd`, Apple's test daemon, crashed at
22:21:29, as automation mode turned off at that run's end. Its report was written at 22:21:41. Its main thread died posting an accessibility notification
(`HIServices _XXMIGPostNotification`), with a possible pointer authentication failure.

Three UI runs earlier the same evening left no crash report for another app. None of them held
`PaneInspectorUITests`. Their classes were `ImageViewerUITests`, `LayoutUITests`, `FileOpenUITests`,
`TextViewerUITests`, `PresentationUITests`, `MarkerUITests`, `ShortcutOwnershipUITests`, and `WindowsUITests`.
WezTerm was in front during those runs too.

A rerun of two tests started 20 seconds after the crash. One failed with "Lost connection to the application ...
Failed to check-in, peer may have been unloaded". It passed on the next run. That failure is most likely fallout
from the crash, not a fault in the test.

The reports are `wezterm-gui-2026-12-09-225007.ips`, `Finder-2026-12-09-225007.000.ips`, and
`testmanagerd-2026-12-09-222141.ips`, under `~/Library/Logs/DiagnosticReports/Retired`. The machine ran macOS
26.7.3 and Xcode 26.6.

### A third crash, 2026-12-10 00:23

A run of `MapViewerUITests PaneInspectorUITests PendingRequestsUITests QuestionsWireUITests` started at 00:16 and
passed all 56 tests. Google Chrome crashed at 00:23:23.77, 0.4 seconds after the last test ended. The report is
`Google Chrome-2026-12-10-002325.ips`. The crashed thread has the same stack as WezTerm's and Finder's:
`-[XCTAutomationSession initWithAccessibilityFramework:dataSource:]` block in `XCTAutomationSupport`, with
`EXC_BAD_ACCESS` at address 0x20.

- Finder did not crash. The run held the three tests that now bring Calculator forward, so that change did what it
  was for.
- No `testmanagerd` report was written this time.
- Chrome was not driven by any test. Which app was in front when the run started was not recorded.
- Three runs holding `PaneInspectorUITests` have now ended this way. No run without it has been tried since.

So the crash of an app the user left running repeats, at the end of the run, and passing tests do not prevent it.

### A run without `PaneInspectorUITests`, 2026-12-10 01:22

A run of 21 tests started at 01:22 and passed. It held `BrowserBlockingUITests` and single tests of
`DataViewerUITests`, `TextViewerUITests`, `ImageViewerUITests`, `BrowserRemoteUITests`, and `DirectoryWaitUITests`.
It held no `PaneInspectorUITests` test. No crash report of any kind was written in the minutes after it. That
makes four runs without the class that ended clean, and three with it that did not.

### Runs on 2026-12-10 15:17 and 15:19

Two runs of `make test-app-select UI_TESTS=LayoutUITests` never started a test. The runner failed with "Timed out
while enabling automation mode". No crash report newer than 15:17:30 existed for an app other than uniterm's own
helpers and `xctest`. The newest `Retired` reports were the Dec 9 22:50 ones for Finder and wezterm-gui. These runs
held no `PaneInspectorUITests`. They are no evidence either way, since no test ran. The timeout was the Touch ID
prompt for automation mode going unanswered, as the user was away.

Runs of `LayoutUITests` at 18:04 and `ImageViewerUITests` at 18:05 passed, 16 and 22 tests. No crash report of any
kind was written after either. That makes six runs without `PaneInspectorUITests` that ended clean.

### Triage, 2026-12-10

Traced from the code and this file, not run. A UI run was not made, on purpose. The repo no longer drives Finder:
a search of `UITests` finds no `com.apple.finder` bundle ID. `PaneInspectorUITests.swift:824`,
`PendingRequestsUITests.swift:459` and `:497`, and `QuestionsWireUITests.swift:375` call `bringCalculatorForward()` from
`UITests/OtherAppForeground.swift`. `MenuBarUITests.swift:641` launches Calculator by its own inline code, not the
helper. The frontmost-app exposure is untouched. The bug stays open.

### 2026-12-10, evening: a report that does not fit the pattern

Two more UI runs, then a report that is not uniterm's. The session stopped its UI runs on it. That stop was wrong.
The rule in `CLAUDE.md` counted any report that was not uniterm's. It now counts only `testmanagerd` and a process
that holds `XCTAutomationSupport`. The session went on to two more runs of the probe test at 19:05 and 19:07, and the
folder showed no new report after either.

- `CommandPaletteUITests` ran from 18:13 to 18:15 and passed, 22 tests. The folder was clean right after it.
- `BrowserPageUITests/testDownloadImageSavesThroughTheBrowsersDownloads`, a probe test that is not in the tree, ran
  from 18:21 to 18:23. It ran out its one minute and the runner restarted. No uniterm process was left behind.
- `loader-2026-12-10-181855.ips` was found after the second run. Its process is `/private/tmp/*/loader`. It started
  at 18:15:53, half a minute after the first run ended, and trapped at 18:18:54, before the second run began. The
  crashed thread is `loader main`, then `dyld start`, with `EXC_BREAKPOINT` and `SIGTRAP`. It has one thread. Its
  images are itself, dyld, and two system libraries. `XCTAutomationSupport` is not among them. Its coalition is
  WezTerm's, and its parent had exited.

This is unlike the three reports above. Those were apps that a run read, and each crashed inside
`XCTAutomationSupport` as the run ended. Where `loader` came from is unknown. Nothing the session ran is known to
start it. It is recorded here so the next session does not count 2026-12-10 as a day with no report.

### Triage, 2026-12-12

Traced from the code, the report, and `git log` since 2026-12-09. No command that runs a test or the app was used.
The bug is not fixed, and it cannot be fixed in full from this repo.

- Landed: no UI test drives Finder. `UITests/OtherAppForeground.swift` brings Calculator forward, and four tests call
  it (`PaneInspectorUITests.swift:824`, `PendingRequestsUITests.swift:459` and `:497`,
  `QuestionsWireUITests.swift:375`). `grep` finds no `com.apple.finder` in `UITests`, `Makefile`, or
  `scripts/run-ui-tests.sh`.
- Landed: the "Never end `testmanagerd`" rule sits in `CLAUDE.md` ("UI Runs and Other Apps"). The commits "Record why
  the test daemon restarted, and warn against ending it" and "Name only the apps that loaded Apple's automation
  framework" put it there. "Remove the guard that stopped local UI runs" removed the run guard. `scripts/` and the
  `Makefile` hold no signal to the daemon.
- Still open, as "Fix" says: a Calculator the user left open stays exposed. XCUITest's own reads of the frontmost app
  and of apps like Preview still reach the user's apps. Nothing keeps a long-lived app from a second session when
  the daemon restarts. The daemon's own crash is not covered.
- The remaining options are a helper app in front, a separate login session or a virtual machine, and a report to
  Apple, which the user declined. Each changes how local UI runs start or costs disk and setup time. Choosing one is
  the user's call.

So the status stays open. The cause is Apple's, and the only mitigations left are non-trivial ones.

### Triage, 2026-12-12, second run

Still a bug, by the recorded CI repro and a trace. This run reproduced nothing and ran no UI class, since the repro
needs `testmanagerd` ended. `grep` still finds no `com.apple.finder` in `UITests`, the `Makefile`, or
`scripts/run-ui-tests.sh`. Nothing was built. Each fix left is a design call, or rests on a fact nobody has checked.
UTERM-082 is the draft that carries them, with the checks as its first milestone.

### A fourth crash, 2026-12-12 23:02

A UI run started at 22:57:04 and ran 44 tests: `PaneInspectorUITests`, `ReplUITests`, `TerminalLinkUITests`, and
`InputRecordingProofTest`. Its last test ended at 23:02:40.273, and the runner exited at 23:02:40.307. WezTerm logged
"Automation Mode has been disabled, existing connections will be invalidated" at 23:02:40.312. It died at
23:02:40.363. The report is `wezterm-gui-2026-12-12-230243.ips`. `XCTAutomationSupport` is among its images. The
crashed thread has the stack of the three reports above, with `EXC_BAD_ACCESS` at address 0x20 on
`com.apple.root.user-initiated-qos`.

- WezTerm was the frontmost app at the start of the tests. No test drives it. The run's frontmost tracing logged
  "At test start: WezTerm" for pid 77209.
- The run asked `testmanagerd` for an endpoint into WezTerm once, at 22:58:10.743. That was during
  `PaneInspectorUITests.testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem`. WezTerm was the only app of the
  user's that the run opened a session into. The others were uniterm's own processes and their helpers.
- This WezTerm process launched at 22:50:18 on 2026-12-09, right after the first crash. The daemon was pid 95534,
  started at 04:02:12 on 2026-12-11, after the `kill -9` named in "Still unknown". So WezTerm had lived under the
  daemon before it, pid 14956.
- No other app crashed. No `testmanagerd` report was written.

This run was not the first under its daemon, which the three crash runs above all were. Pid 95534 was nearly two
days old. It had served a run at 04:02 on 2026-12-11 and one at 15:21 on 2026-12-12. The 15:21 run watched WezTerm's
state, and the log shows no endpoint request into it. So the sighting fits "one session for each daemon that reaches
the app" only if 22:58:10 was the first time pid 95534 opened a session into WezTerm. That is unconfirmed. The
unified log keeps these entries back to 15:21 on 2026-12-12 only. It cannot show the session pid 14956 would have
made, or what the run at 04:02 on 2026-12-11 reached.

So an app stays exposed for as long as it outlives a daemon restart, not only for the first run after one. The crash
comes at the end of the first run that opens a session into it under the new daemon.

Which session started the run is unknown. The crash report and the unified log from 22:56:30 to 23:02:45 are kept in
`.build/crash-evidence-20261212/`, uncommitted.

## Cause

The crashing code is Apple's. The trigger was inferred from the logs, then reproduced on CI runners. The full
method and proof are in `spec/reports/20261210-ui-run-app-crash-cause.md`. Each claim below is marked confirmed,
inferred, or unknown.

### The crashing code, confirmed

This was read from `XCTAutomationSupport` on macOS 26.7.3 (25G342). The framework's UUID is
`44EAE960-12D9-340D-B5A1-496B8296F788`, the same one all three app crash reports load. Offsets hold for that build
only.

- `-[XCTAutomationSession initWithAccessibilityFramework:dataSource:]` passes a block to
  `XAMRegisterAutomationModeChangeHandler`, on the global user-initiated queue. The block holds the session weakly.
- The initializer drops the handler's registration result. Nothing ever unregisters the block.
- The block takes a flag. When automation mode turns off, the block loads its weak session and reads a field at
  offset `0x20`, with no nil check. That read is the crashing instruction, `block_invoke + 200`.
- In every crash report, the register holding the session is 0 and the fault address is `0x20`. The crashed thread
  runs on `com.apple.root.user-initiated-qos`, the queue the registration names.

So a process crashes this way when automation mode turns off while it holds a registered handler whose session is
gone.

### How a session goes away, inferred

The disassembler's annotations show the initializer storing the new session in a global, `_automationSession`, and
releasing the one stored before. No other code in the framework writes that global. So a session is freed only when
a second one is made in the same process. Its handler stays registered.

A process therefore crashes at the first mode change to off after it made its second session. Its first session
alone is harmless.

### What makes a second session, confirmed by the repro

The unified log still held the three crash runs. It shows two things:

- Automation mode turns on at each run's start and off at its end. Apps hear the change: CharacterPalette logged
  `com.apple.dt.automationmode.state-changed` at 00:23:23.357, 0.4 s before Chrome crashed.
- Every run that crashed an app was the first run under a new `testmanagerd`. Every clean run reused the daemon of
  the run before it.

| Run | `testmanagerd` | Other apps |
|---|---|---|
| Three runs before 22:13 on Dec 9 | the one started Nov 24 | clean |
| 22:13 | the one started Nov 24, which crashed at 22:21:29 as the run ended | clean |
| 22:41 | new, pid 71910 | WezTerm and Finder crashed |
| 00:16 | new, pid 14956 | Chrome crashed |
| 01:22 | 14956 again | clean |
| 15:17 and 15:19 | 14956 again, no test ran | clean |

Each crashed app had been running across daemons. Finder and WezTerm had run since Nov 24, and Chrome since Dec 9
02:00. Finder relaunched after its crash at 22:50, and the 00:16 run did not crash it.

The reading that fits every run is that an app gets one session for each `testmanagerd` that reaches it. The CI
repro in "Repro" confirmed it. When the
daemon restarts, the next run makes a second session in each long-lived app it reaches again. The first session is
freed, and the run's end crashes the app. In CI, every runner starts with a new daemon and new apps, so no app gets a
second session. That fits the five clean CI runs.

The lead on `PaneInspectorUITests` does not separate from this. All three crash runs held the class, and all three
were the first under a new daemon. The clean run at 01:22 lacked the class, and also reused the daemon.

### Still unknown

- What reaches the user's apps. WezTerm and Chrome were never driven by a test. Whether XCUITest reaches only the
  frontmost app, or every app that becomes frontmost during a run, is unchecked.
- Why `testmanagerd` crashed at 22:21 on 2026-12-09. That is a separate bug:
  `spec/bugs/20261209-testmanagerd-crashed-as-a-ui-run-ended.md`. The other two restarts are known. Pid 71910 was
  ended at 22:56:34 by a `killall testmanagerd` typed in a terminal. Pid 14956 was ended at 03:58:34 on 2026-12-11 by
  a `kill -9` typed in a terminal. See "Why the daemon restarted" in
  `spec/reports/20261210-ui-run-app-crash-cause.md`.

### What uniterm's side did

Two things on uniterm's side put that framework into other apps:

- A test drove Finder. `PaneInspectorUITests.swift:824` called
  `XCUIApplication(bundleIdentifier: "com.apple.finder").activate()`. So did `PendingRequestsUITests.swift:142` and
  `QuestionsWireUITests.swift:375`. That test ran at 22:49:11, 51 seconds before the crash. These tests now bring
  Calculator forward. See "Fix".
- XCUITest reads the frontmost app on its own. It checks for "interrupting elements" before each event. Whatever
  app the user left in front gets an automation session. `UnitermUITestCase`'s own frontmost tracing reads
  `NSWorkspace` only, and starts no session.

All three runs that ended in a crash held `PaneInspectorUITests`. The four that did not, did not. That lead is
confounded with the daemon restarts above.

### Where the evidence is kept

The crash reports, the unified log of the three crash runs, the disassembly, and the scripts that read them sit in
`.build/crash-evidence-20261209/` on the machine that crashed. `make clean` leaves that folder alone. It is not
committed, since the log holds the whole machine's activity.

## Evidence from CI

Each CI UI shard now reports the crash reports it left, after a passing shard too.
`scripts/report-crash-reports.py` prints each report's process, path, exception, and crashed thread. A process
outside the build, such as Finder or testmanagerd, also gets a warning annotation on the run. The shard does not
fail on it. The step logs the frontmost app and the visible apps before and after the tests. The reports
themselves are kept as the `ui-crash-reports-shard-N-attempt-M` artifact for 7 days.

Read a sighting from the run's annotations first, then from the shard's "Report crash reports from this shard"
step. A CI shard that shows the `XCTAutomationSession` stack outside the build says the crash does not need a
user's machine. One that runs `PaneInspectorUITests` and shows nothing weakens that lead.

The same script reads a local run's reports:
`scripts/report-crash-reports.py <a file touched before the run> <folder to copy them to> --products
.build/DerivedData-test/Build/Products`.

### The first CI run, 2026-12-10 10:32

Run 48525739449 tested PR #235, which brings Calculator forward instead of Finder. All three UI shards passed. No
shard left a crash report from a process outside the build.

- Shard 1 held `PaneInspectorUITests`, `PendingRequestsUITests`, and `MapViewerUITests`. It ended clean. Shard 2
  held `QuestionsWireUITests`, and ended clean too. Those four classes made up the local runs that crashed.
- The runners ran macOS 26.7.3 on shards 0 and 1, and 26.7.2 on shard 2. All three ran Xcode 26.6. The local
  machine that crashed ran macOS 26.7.3 and Xcode 26.6.
- Finder was the frontmost app before and after every shard. Shard 1 started with an app named "Accessibility" in
  front, and ended with Finder. XCUITest's own reads of the frontmost app reached Finder for the whole run, and it
  did not crash.
- Shards 0 and 2 each left a `JetsamEvent` report. That is a record of memory pressure, not a crash.

So the class list, the OS, and Xcode alone did not bring the crash on a fresh runner. A runner holds no apps of a
user's, and runs its tests in one session from the start. Either difference may matter. One run is weak evidence
either way. Later CI runs add to it.

### Two more CI runs, 2026-12-10 19:07 to 22:36

Two more runs reported every shard: run 48618900646 for PR #237, over attempts 2 and 3, and run 48646376229 for
PR #238, over attempts 1 and 2. Some shards needed a second attempt because GitHub found no macOS runner for them.
Those attempts ran no tests. Every shard that ran passed, and none left a crash report from a process outside the
build.

- Shard 1 ran `PaneInspectorUITests` in both runs, and it passed each time. That makes three CI runs of the class
  with no crash outside the build, against three local runs of it that crashed another app.
- Every shard ended with Finder in front. In run 48646376229, every shard started with an app named "Accessibility"
  in front. In run 48618900646, every shard started with Finder.
- Shards 0 and 2 again left one `JetsamEvent` report each, in both runs. Shard 1 left none. Memory pressure on the
  runner is routine, and no crash followed it.

The lead on `PaneInspectorUITests` holds only for a machine with a user's apps open. Three clean runs say a fresh
runner does not crash this way, and they say nothing new about why the local runs did.

The daemon reading in "Cause" explains these runs. Each runner starts its own `testmanagerd` and its own apps, so
no app on it holds a session from an earlier daemon.

## Repro

Reproduced on CI runners, never on the user's machine, since a repro risks the user's open apps. The repro ran as
draft PR #241, closed unmerged. Its exact test and workflow are in the report's appendix.

1. In one job, open TextEdit. Finder already runs.
2. Run a UI test that activates TextEdit and Finder by bundle ID and reads their windows.
3. End `testmanagerd` with `sudo killall testmanagerd`.
4. Run the same test again.
5. Expected: both apps stay up.
6. Actual: both crash as the second run ends, with `XCTAutomationSession ... block_invoke + 200` at `0x20`.

A control job skips step 3, and nothing crashes. Runs 48703356593 and 48704972199 each held both arms. The restart arm
crashed both apps in each. The second run kept the crash reports, and each names the local stack.

## Fix

No fix can reach Apple's framework. The fixes keep a long-lived app from gaining a second session. Each needs a
design call.

A partial fix landed with the subject "Bring Calculator forward in the tests that brought Finder". The three tests
that drove Finder now bring Calculator forward through one helper, `UITests/OtherAppForeground.swift`. It launches
Calculator when it is not running, and quits it only when the test launched it. No UI test drives Finder now. A
Calculator the user had open before the run is still exposed, since the helper leaves it running.

- **Never end `testmanagerd`.** In place. `CLAUDE.md` carries the rule. Two of the three restarts were a kill of the
  daemon typed by hand. The daemon's own crash is the case this does not cover.
- **Make the suspect class opt-in on a local machine.** Done on 2026-12-10, then removed the same day.
  `PaneInspectorUITests` skipped on a local run unless the make target got `UI_CRASH_RISK=1`. The class was never
  the cause. Every run that crashed an app was also the first run under a new `testmanagerd`, and the CI repro
  crashed apps with a test that reaches them under a second daemon, with no `PaneInspectorUITests` at all.
- **Drive a test-owned app in place of Finder.** Done, with Calculator as the app. `TextViewerUITests.swift:1506` and
  `MenuBarUITests.swift:642` already did the same. A small helper app built with the UI test bundle would also cover
  a Calculator the user left open.
- **Put a test-owned app in front before the run.** The Makefile's UI targets could bring a helper app forward
  before the first test, so XCUITest's own reads land on it. Whether XCUITest reads only the frontmost app is
  unchecked.
- **Run UI tests in their own login session.** A second user account, or a virtual machine, holds none of the
  user's apps. It is the only option that keeps every app of the user's out of reach. It changes how every local
  UI run starts. A macOS virtual machine is the complete fix. It costs no money. It costs 60 to 100 GB of disk and
  the time to set it up. Three points are unchecked: which tool runs it, how much slower the UI suite gets, and
  whether the display, WebKit, and MapKit tests behave the same inside it.
- **Report it to Apple.** Not taken. On 2026-12-10 the user decided not to report it.

## Workarounds

Leave `testmanagerd` running. After it crashes, an app that loaded `XCTAutomationSupport` may crash as the next UI
run ends. Quitting and reopening that app first avoids it. Finder reopens
with `killall Finder`.
