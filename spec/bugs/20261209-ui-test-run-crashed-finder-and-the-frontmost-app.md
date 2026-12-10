# A UI test run crashed Finder and the user's frontmost app when it ended

**Status:** open
**Validation:** not confirmed; seen once, and the cause sits in Apple's private test frameworks
**Estimate:** small to medium; one design decision, which apps a UI test may drive.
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
22:21:41, one second after that run ended. Its main thread died posting an accessibility notification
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

## Cause

Unknown. The crash is inside Apple's framework, loaded into other apps. Two things on uniterm's side put that
framework into those apps:

- A test drove Finder. `PaneInspectorUITests.swift:824` called
  `XCUIApplication(bundleIdentifier: "com.apple.finder").activate()`. So did `PendingRequestsUITests.swift:142` and
  `QuestionsWireUITests.swift:375`. That test ran at 22:49:11, 51 seconds before the crash. These tests now bring
  Calculator forward. See "Fix".
- XCUITest reads the frontmost app on its own. It checks for "interrupting elements" before each event. Whatever
  app the user left in front gets an automation session. `UnitermUITestCase`'s own frontmost tracing reads
  `NSWorkspace` only, and starts no session.

All three runs that ended in a crash held `PaneInspectorUITests`. The four that did not, did not. That is a lead,
from seven runs, and not a proof.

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
`scripts/report-crash-reports.py <a file touched before the run> <folder to copy them to>`.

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

## Repro

Not reproduced on purpose. A repro risks the user's open apps, so it belongs on a machine or a login session with
nothing else open.

1. Leave another app in front.
2. Run `make test-app-select UI_TESTS='PaneInspectorUITests'`.
3. Expected: the run ends, and every other app stays up.
4. Actual, once: Finder and the frontmost app crash as the run ends.

## Fix

No fix can reach Apple's framework. The fixes limit which apps hold a session when a run ends. Each needs a design
call.

A partial fix landed with the subject "Bring Calculator forward in the tests that brought Finder". The three tests
that drove Finder now bring Calculator forward through one helper, `UITests/OtherAppForeground.swift`. It launches
Calculator when it is not running, and quits it only when the test launched it. No UI test drives Finder now. The
frontmost app stays exposed. XCUITest still reads it on its own, and this fix does not touch that.

- **Drive a test-owned app in place of Finder.** Done, with Calculator as the app. `TextViewerUITests.swift:1506` and
  `MenuBarUITests.swift:642` already did the same. A crash would take down an app the test started. A small helper
  app built with the UI test bundle is still an option, and does not cover the user's frontmost app either.
- **Put a test-owned app in front before the run.** The Makefile's UI targets could bring a helper app forward
  before the first test, so XCUITest's own reads land on it. The user's frontmost app would then hold no session.
  Whether XCUITest reads only the frontmost app is unchecked.
- **Run UI tests in their own login session.** A second user account, or a virtual machine, holds none of the
  user's apps. It is the only option that keeps every app of the user's out of reach. It changes how every local
  UI run starts. A macOS virtual machine is the complete fix. It costs no money. It costs 60 to 100 GB of disk and
  the time to set it up. Three points are unchecked: which tool runs it, how much slower the UI suite gets, and
  whether the display, WebKit, and MapKit tests behave the same inside it.
- **Report it to Apple** with the three crash reports. This publishes them, so the user decides.

## Workarounds

The work-queue run that saw this stopped running UI tests for the rest of the run, and recorded the classes as
not run. Quitting other apps before a local UI run limits what a crash can take down. Finder cannot be quit that
way, and it relaunches by itself. No test drives Finder any more, so the run no longer puts a session in it on
purpose. The app the user left in front is still exposed. Close it, or leave a throwaway app in front, before a
local UI run.
