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

## Cause

Unknown. The crash is inside Apple's framework, loaded into other apps. Two things on uniterm's side put that
framework into those apps:

- A test drives Finder. `PaneInspectorUITests.swift:824` calls
  `XCUIApplication(bundleIdentifier: "com.apple.finder").activate()`. So do `PendingRequestsUITests.swift:142` and
  `QuestionsWireUITests.swift:375`. That test ran at 22:49:11, 51 seconds before the crash.
- XCUITest reads the frontmost app on its own. It checks for "interrupting elements" before each event. Whatever
  app the user left in front gets an automation session. `UnitermUITestCase`'s own frontmost tracing reads
  `NSWorkspace` only, and starts no session.

Both runs that ended in a crash held `PaneInspectorUITests`. The three that did not, did not. That is a lead, from
five runs, and not a proof.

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

- **Drive a test-owned app in place of Finder.** The three tests need some other app to come forward. A small
  helper app built with the UI test bundle could do it. `TextViewerUITests.swift:1506` and
  `MenuBarUITests.swift:642` already launch Calculator for the same purpose, and quit it afterward. A crash would
  then take down an app the test started. This does not cover the user's frontmost app.
- **Put a test-owned app in front before the run.** The Makefile's UI targets could bring a helper app forward
  before the first test, so XCUITest's own reads land on it. The user's frontmost app would then hold no session.
  Whether XCUITest reads only the frontmost app is unchecked.
- **Run UI tests in their own login session.** A second user account, or a virtual machine, holds none of the
  user's apps. It is the only option that keeps every app of the user's out of reach. It changes how every local
  UI run starts.
- **Report it to Apple** with the three crash reports. This publishes them, so the user decides.

## Workarounds

The work-queue run that saw this stopped running UI tests for the rest of the run, and recorded the classes as
not run. Quitting other apps before a local UI run limits what a crash can take down. Finder cannot be quit that
way, and it relaunches by itself.
