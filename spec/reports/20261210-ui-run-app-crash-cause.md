# Why local UI runs crashed other apps

<!-- session-report owner: crash investigation session, 2026-12-10 -->

Three local UI runs on 2026-12-09 and 2026-12-10 crashed apps that are not uniterm: WezTerm, Finder, and Chrome.
The bug is `spec/bugs/20261209-ui-test-run-crashed-finder-and-the-frontmost-app.md`. This report records how the
cause was found, and the proof for each step.

## Result

An app crashes when a UI run ends if, during that run, the app gained a second XCUITest automation session in its
lifetime. A second session comes when a new `testmanagerd` reaches an app that an earlier `testmanagerd` already
reached. So the crash needs three things:

1. A long-lived app that UI runs reach, such as Finder or the app left in front.
2. A `testmanagerd` restart between two runs that both reach that app.
3. The second of those runs ending, which turns automation mode off.

The crashing code is Apple's, in `XCTAutomationSupport`. Each session registers a handler for automation mode
changes, holds itself weakly in it, and never unregisters it. A second session frees the first. When automation mode
turns off, the first session's handler reads its freed session through a nil pointer.

A CI repro confirmed this. Restarting `testmanagerd` between two runs crashed both long-lived apps with the local
stack, in 2 of 2 jobs. Keeping the daemon crashed nothing, in 2 of 2 jobs.

The `PaneInspectorUITests` lead was a confound. Every crash run was also the first run under a new daemon.

## Step 1: preserve the evidence

The unified log rolls over, so the three crash runs' windows were dumped first. The dumps, the four crash reports,
the disassembly, and the scripts below sit in `.build/crash-evidence-20261209/` on the machine that crashed. That
folder is not committed, since the log holds the whole machine's activity. `make clean` leaves it alone.

```sh
/usr/bin/log show --start "2026-12-09 22:40:30" --end "2026-12-09 22:51:00" --style ndjson --info | gzip > run2.ndjson.gz
```

The windows were 22:12:30 to 22:22:30 and 22:40:30 to 22:51:00 on Dec 9, and 00:15:30 to 00:24:30 on Dec 10.

## Step 2: read the crash reports in full

Each `.ips` file is a JSON header line, then a JSON body. `ips.py` prints the crashed thread's registers and
frames, and the other threads' top frames.

| Report | Process launched | Crashed | Fault | `x19` | Frame offset |
|---|---|---|---|---|---|
| `wezterm-gui-2026-12-09-225007.ips` | 2026-11-24 09:17 | 2026-12-09 22:50:02.848 | byte read at `0x20` | `0x0` | `0x31064` |
| `Finder-2026-12-09-225007.000.ips` | 2026-11-24 09:17 | 2026-12-09 22:50:02.867 | byte read at `0x20` | `0x0` | `0x31064` |
| `Google Chrome-2026-12-10-002325.ips` | 2026-12-09 02:00 | 2026-12-10 00:23:23.769 | byte read at `0x20` | `0x0` | `0x31064` |

All three show `EXC_BAD_ACCESS (SIGSEGV)` with ESR "Data Abort, byte read, Translation fault". The crashed thread
runs on `com.apple.root.user-initiated-qos`, and its only non-system frame is
`__66-[XCTAutomationSession initWithAccessibilityFramework:dataSource:]_block_invoke + 200`. Every other thread is
idle in the app's own code. So the app did nothing to bring this on.

All three report `XCTAutomationSupport` UUID `44EAE960-12D9-340D-B5A1-496B8296F788`, on macOS 26.7.3 (25G342). The
copy on disk has the same UUID:

```sh
xcrun dyld_info -uuid /System/Library/PrivateFrameworks/XCTAutomationSupport.framework/Versions/A/XCTAutomationSupport
```

Every app that crashed had been running a long time. Finder relaunched after its 22:50 crash, and the 00:16 run did
not crash it.

## Step 3: read the crashing code

The framework lives in the dyld shared cache, so `otool` and `lldb` could not open it by path. `dyld_info`
disassembles it from the cache:

```sh
xcrun dyld_info -disassemble /System/Library/PrivateFrameworks/XCTAutomationSupport.framework/Versions/A/XCTAutomationSupport
```

`dyld_info` names every call stub with one wrong symbol. So `stubs.c` loads the framework into a scratch process
with `dlopen`, and walks a range of the image. For each `bl` it follows the stub's `adrp` and `ldr` to its GOT slot,
strips the pointer's signature, and names the target with `dladdr`. It ran over the initializer and its blocks:

```sh
xcrun clang -o stubs stubs.c
./stubs 30d28 31440
```

Offsets are from the image header. The initializer starts at `0x30d28`, and the crashing block at `0x30f9c`. The
crash frame's offset, `0x31064`, is the block's start plus 200, which matches the report's `block_invoke + 200`.

The initializer, `-[XCTAutomationSession initWithAccessibilityFramework:dataSource:]`:

| Offset | Instruction or call | Meaning |
|---|---|---|
| `0x30e9c` | `objc_initWeak` | makes a weak reference to the new session |
| `0x30ea0`, `0x30ea8` | `mov w0, #0x19`, `dispatch_get_global_queue` | the user-initiated queue, QoS class `0x19` |
| `0x30f04` | `objc_copyWeak` | copies the weak reference into the block |
| `0x30f10` | `XAMRegisterAutomationModeChangeHandler` | registers the block for automation mode changes |
| `0x30f18` | `objc_unsafeClaimAutoreleasedReturnValue` | drops the registration's result, so nothing can unregister it |
| `0x30f40`, `0x30f44` | `ldr x0, [_automationSession]`, `str x21, [_automationSession]` | stores the new session in a global |
| `0x30f48` | `objc_release` | releases the session the global held before |

The block's type signature is `v12@?0B8`, a block taking one `BOOL`. The block:

| Offset | Instruction or call | Meaning |
|---|---|---|
| `0x30fd0` | `tbnz w1, #0, ...` | when the flag is set, mode turned on, skip to the end |
| `0x30fe0` to `0x31048` | `_XCTASLog`, `os_log_type_enabled`, `_os_log_impl` | logs the change |
| `0x31050` | `objc_loadWeakRetained` | loads the session, into `x19`. It is nil once the session is freed |
| `0x31058`, `0x31060` | `objc_retain`, `objc_sync_enter` | both accept nil without faulting |
| `0x31064` | `ldr x0, [x19, #0x20]` | reads an instance variable with no nil check. This is the crash |

Every crash report has `x19 = 0` and a fault address of `0x20`. That is this load through a nil session.

The global `_automationSession` is written only at `0x30f44`. Its other two references, in
`_runtime_issue_os_log_fault_callback` and `__XCTMainThreadCheckerReportCallback`, only read it. The global holds
each session strongly, so a session is freed only when the next one replaces it. This rests on `dyld_info`'s
annotations of those references, and the CI repro below confirms its consequence.

So the condition for the crash, from the code alone: automation mode turns off in a process that has made at least
two sessions. The first session's handler is still registered, its weak reference is nil, and it faults.

## Step 4: find what made a second session

The code says when the crash fires. It does not say why a long-lived app would make a second session. The saved log
windows answered that.

Automation mode turns on at each run's start and off at its end. The file event on
`/private/var/db/com.apple.dt.automationmode/automation-enabled` marks both. Apps hear the change: in the 00:16
run, CharacterPalette logged `com.apple.dt.automationmode.state-changed` at 00:23:23.357, and Chrome crashed 0.4 s
later.

`testmanagerd`'s pid in each window came from the dumps' `processID` field, and its start time from `ps -o lstart`
and the daemon's own crash report. A new daemon logs a burst of Launch Services lines as it starts, so a window with
no daemon lines at default level reused the earlier daemon.

| Run | `testmanagerd` | Other apps |
|---|---|---|
| Three runs before 22:13 on Dec 9 | the one started Nov 24 22:59 | clean |
| 22:13 | the one started Nov 24, which crashed at 22:21:29 as the run ended | clean |
| 22:41 | new, pid 71910 | WezTerm and Finder crashed |
| 00:16 | new, pid 14956 | Chrome crashed |
| 01:22 | 14956 again | clean |
| 15:17 and 15:19, no test ran | 14956 again | clean |

Every crash run was the first under a new daemon. Every clean run reused the daemon before it. That is the
hypothesis the repro tested. Before the repro, all seven runs fit it, and the `PaneInspectorUITests` lead was
confounded with it.

The daemon crash at 22:21:29 is a separate bug in Apple's code:
`spec/bugs/20261209-testmanagerd-crashed-as-a-ui-run-ended.md`.

## Step 5: the CI repro

A CI runner is disposable, so it can crash apps on purpose. The repro ran as draft PR #241, which was closed
unmerged. Its branch replaced `ci.yml` with one job and two arms. The exact workflow and test are in the appendix.

Each arm opened TextEdit, then ran one UI test twice with `make test-app-select`. The test activated TextEdit and
Finder by bundle ID, and read their windows, so each run reached both. It never launched or quit either app, so both
lived across the two runs. Between the runs, the restart arm ended `testmanagerd` with `sudo killall`. The control
arm left it alone. Each step logged both apps' pids and the daemon's pid, and `scripts/report-crash-reports.py` read
any crash report.

| Run, arm | Daemon, first run | Daemon, second run | TextEdit | Finder | Crash reports |
|---|---|---|---|---|---|
| 48703356593, restart | 9480 | 11377 | 2291, then gone | 361, then 11389 | none within 15 s |
| 48703356593, control | 9350 | 9350 | 2276 throughout | 361 throughout | none |
| 48704972199, restart | 9240 | 10702 | 2099, then gone | 369, then 10716 | TextEdit and Finder |
| 48704972199, control | 8768 | 8768 | 1946 throughout | 361 throughout | none |

In the second run, both restart-arm reports name the local stack: `EXC_BAD_ACCESS (SIGSEGV)` at `0x20`, on
`com.apple.root.user-initiated-qos`, in `XCTAutomationSession ... block_invoke + 200`. Both reports were written
about 38 s after the crash. That is why the first run's 15 s wait found none. Its apps died all the same.

The log shows the two handlers directly. As the restart arm's second run ended, Finder and TextEdit each logged
"Automation Mode has been disabled, existing connections will be invalidated" twice, from two threads at once. In
the control arm, each logged it once.

This is the proof:

- The restart arm crashed both apps, in 2 of 2 jobs, with the local stack where reports were kept.
- The control arm, with the same test and the same apps, crashed nothing, in 2 of 2 jobs.
- Two handlers fired where the daemon changed, and one fired where it did not.

## What stays unknown

- Why the daemon crashed at 22:21 on 2026-12-09. That crash is the only restart nobody asked for. See "Why the
  daemon restarted".
- Which of the user's apps a run reaches. WezTerm and Chrome were never driven by a test, yet each held a session.
  The 00:16 run's log adds two more: Preview and CharacterPalette each logged "Automation Mode has been disabled"
  once as the run ended, so each held one session, and no test drives either. XCUITest reaches apps beyond the ones
  a test names. The 22:13 and 22:41 windows hold no such line, perhaps because the log dropped it.
- Added on 2026-12-15: a second CI repro, draft PR #256, narrowed this. Around a restart, only the app the test named
  through `XCUIApplication(bundleIdentifier:)` got a session and crashed. The app in front when the run started, an
  app that came forward mid-run, and an app in front when XCUITest sent an event got none. So being in front is not
  what gave WezTerm and Chrome their sessions. What did is still unknown. On that runner `vmmap` listed the framework
  in nearly every process before any run, so the `vmmap` check under "What follows" did not tell reached apps apart
  there. UTERM-082 holds the details.

## Why the daemon restarted

Added on 2026-12-11. launchd's record for `com.apple.testmanagerd` says `runs = 4` since the login on 2026-11-24.
That is one start and three restarts. The first daemon ran for 15 days, from 2026-11-24 22:59. All three restarts
are accounted for, and two of them were asked for by hand.

| Daemon ended | How | Next daemon | Apps that crashed under the next daemon |
|---|---|---|---|
| 2026-12-09 22:21:29 | It crashed, one second after uniterm quit at a run's end | 22:41:26 | WezTerm and Finder, 22:50 |
| 2026-12-09 22:56:34 | `killall testmanagerd`, typed in a terminal | 2026-12-10 00:16:24 | Chrome, 00:23 |
| 2026-12-11 03:58:34 | `kill -9 14956`, typed in a terminal | 04:02:15 | none on record |

The proof for each row:

- `loginwindow` logs an `appDeath` line for `/usr/libexec/testmanagerd` at each of the three times, and a
  "Checked in app" line at each start. Read them with
  `log show --predicate 'process == "loginwindow" AND eventMessage CONTAINS "testmanagerd"'`.
- The first death left `testmanagerd-2026-12-09-222141.ips`. The other two left no crash report, and `ReportCrash`
  logged nothing after them.
- The shell history holds `killall testmanagerd` stamped 1796885794, which is 22:56:34 on 2026-12-09. It holds
  `kill -9 14956` stamped 1796990314, which is 03:58:34 on 2026-12-11. Pid 14956 was the daemon.
- A session in another project had suggested the first command 29 seconds earlier, "for a clean start before your
  next test run". The suggestion was wrong. Ending the daemon is step 2 of the crash.

Three other causes were checked and ruled out for the two quiet deaths:

- Memory pressure. The daemon is marked as one the kernel may end while idle. `proc_get_dirty` reports it tracked,
  idle-exit allowed, and clean. But launchd records such a death as `JETSAM_REASON_MEMORY_IDLE_EXIT`, as it does for
  other agents on this machine. For this daemon it records `last terminating signal = Killed: 9`.
- A project script. Nothing under `scripts/`, the `Makefile`, or the tests signals `testmanagerd`.
- A session's own command. No session ran a kill of the daemon on this machine. The only such commands are in the
  CI repro's workflow.

So the daemon does not restart by itself between runs. In 17 days it crashed once. The crash has its own bug file,
`spec/bugs/20261209-testmanagerd-crashed-as-a-ui-run-ended.md`. Its crashed thread is the main thread, inside
`HIServices` `_XXMIGPostNotification`, delivering an accessibility notification through a pointer that fails
authentication.

## What follows

Never end `testmanagerd`. A new daemon is what puts open apps at risk. `CLAUDE.md` carries the rule.

An app can hold a session only when it has loaded `XCTAutomationSupport`. `vmmap` shows it: the framework sits in
the shared cache, so only a process that loaded it lists the framework's `__TEXT` segment.

The user decided on 2026-12-10 not to report either bug to Apple.

## Appendix: the repro

The test, `UITests/AutomationSessionReproUITests.swift`:

```swift
import AppKit
import XCTest

/// A throwaway repro, never merged. It reaches two apps that the CI job keeps running across two
/// UI runs, so each app gets an automation session from each run's testmanagerd.
///
/// The test never launches or quits either app. A launch would make a new process, which holds no
/// earlier session.
final class AutomationSessionReproUITests: XCTestCase {
  @MainActor
  func testReachTheLongLivedApps() throws {
    for bundle in ["com.apple.TextEdit", "com.apple.finder"] {
      let app = XCUIApplication(bundleIdentifier: bundle)

      XCTAssertNotEqual(app.state, .notRunning, "\(bundle) must already run")

      app.activate()

      XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10), "\(bundle) never came forward")

      let pid = NSRunningApplication.runningApplications(withBundleIdentifier: bundle).first?
        .processIdentifier

      print("repro: reached \(bundle) pid=\(pid.map(String.init) ?? "none") windows=\(app.windows.count)")
    }
  }
}
```

The steps of the workflow that made the difference, from the second run's `ci.yml`. Setup steps, the same as the UI
shards', are left out:

```yaml
    strategy:
      fail-fast: false
      matrix:
        arm: [restart, control]
    steps:
      - name: Start the long-lived apps
        run: |
          open -a TextEdit
          sleep 5
          touch "$RUNNER_TEMP/first-run-start"

      - name: First run
        run: make test-app-select UI_TESTS=AutomationSessionReproUITests

      - name: Between the runs
        if: always()
        run: |
          sleep 15
          scripts/report-crash-reports.py "$RUNNER_TEMP/first-run-start" .build/crash-reports/first-run
          if [[ "${{ matrix.arm }}" == restart ]]; then
            sudo killall testmanagerd || true
            for _ in 1 2 3 4 5 6 7 8 9 10; do
              pgrep -x testmanagerd >/dev/null || break
              sleep 1
            done
            pgrep -x testmanagerd >/dev/null && sudo killall -9 testmanagerd || true
          fi
          touch "$RUNNER_TEMP/second-run-start"

      - name: Second run
        if: always()
        run: make test-app-select UI_TESTS=AutomationSessionReproUITests

      - name: After the second run
        if: always()
        run: |
          # Waits up to 2 minutes for a TextEdit or Finder report, then reads them.
          scripts/report-crash-reports.py "$RUNNER_TEMP/second-run-start" .build/crash-reports/second-run
          /usr/bin/log show --start "<second run start>" --style compact \
            --predicate '(process == "TextEdit" OR process == "Finder") AND eventMessage CONTAINS[c] "automation"'
```

Each step also printed `pgrep -x TextEdit`, `pgrep -x Finder`, and `pgrep -lf testmanagerd`. The full files are on
PR #241's last commit, "Wait longer for crash reports in the repro, and search the log".
