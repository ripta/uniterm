# Flaky Tests

This document tracks UI and unit tests that fail without a code change. It lists potential flakes and records the
fixed ones.

## Rule

- A test that fails in a run and then passes when rerun alone is a potential flake. List it under "Potential".
- A test that fails again when run alone is a confirmed flake. Fix its cause in the test or the product.
- An entry moves to Fixed only with a fix commit and clean CI runs. For an entry seen once in N CI attempts, about 3N
  consecutive clean CI runs give a 95% chance of seeing it again if still present.
  - A clean run is one in which the entry's tests started on a head holding the fix and all passed. The entry's tests
    are every test its sightings name. Other failures in the same run do not matter.
  - An attempt in which the entry's test never started, such as a skipped job or one cancelled by a person or newer
    push before the test, neither counts nor breaks the streak.
  - A partial start in which only some of the entry's tests started and each one that started passed neither counts nor
    breaks the streak.
  - A test that started and did not finish, such as one cut off by a job timeout, a crash, or a cancellation mid-run by
    a newer push, is not clean. It breaks the streak.
  - A failure of one of the entry's tests that is logged under another entry, by its failure line and message, neither
    counts nor breaks the streak.
  - Each attempt of a rerun is its own run, ordered by when the attempt finished. A job a rerun carries from an earlier
    attempt counts once, only in the attempt that ran it.
  - N comes from the lowest failure rate among the windows between the fixes the entry records. A window begins at the
    first CI attempt whose head holds that fix. A commit that only adds a report does not split windows. N's
    denominator counts every CI attempt that ran any of the entry's tests, partial starts included. A window with no
    failure sets no N. An entry with no CI failure at all has no N and stays under Potential.
  - N counts CI attempts only. A sighting from a local run is logged and adds nothing to N.
  - An entry seen too rarely to reach its count stays under Potential, naming the change.
  - A run that fails with a settle's report closes nothing. It records a new cause on the entry.
  - A Fixed entry seen again moves back to Potential with the sighting.
  - An entry with a fix and an N carries a Count line: ``- Count: `Class.test` since "subject of the fix", N 4.``
    It names each of the entry's tests by class and method, and the fix by its subject on main.
    `make ci-waiting-evidence` then reports the entry's streak of clean runs, and says FIRED at 3N. It counts only
    runs whose head descends from the fix on main, so a pull request's runs from before the fix landed are left out.
    It lists each failure for a person to read, since a failure logged under another entry should not break the
    streak. `scripts/flaky-clean-runs.py` holds the details.
  - N is counted from GitHub's job records and the jobs' logs. A test counts as run in an attempt when its log has
    the test's class-qualified "started" line. A bare method name can match another class's test of the same name.
- Each CI entry records whether the test ran first in its shard job, and the shard's logged selection. A shard job
  means the matrix job that ran one of the three UI test shards. When a test ran in a full local run, those fields say
  so instead.
- A sighting of a stalled event records which of its numbered events went unconfirmed, and which app was frontmost.
  XCTest sends each key or click as numbered events. It waits up to 5 s for the app to confirm each key event and each
  mouse up. A failed UI run keeps the evidence. A sighting whose run kept none says so.
  - The kept log is `.build/DerivedData-test/ui-test-kept-log.txt.gz` after `make test-app` or
    `make test-app-select`. A shard run keeps `ui-test-kept-log-shard-N.txt.gz` beside it. CI uploads that file with
    a failed shard's test results. The log holds `testmanagerd`'s line for each numbered event. An unconfirmed event
    reads "confirmed implicitly by confirmation delay timeout". The runner's test marks, issue marks, and frontmost
    lines share its clock.
  - A failing test's `.xcresult` carries a `frontmost-record.txt` attachment. It names the frontmost app at the test's
    start and each activation after.
  - A debug build writes an `input-recording` line for each event uniterm takes off its queue. A record matches
    `testmanagerd`'s line by its `source_userdata`, which is the event's number, and by its `type`. Its `source_pid`
    is `testmanagerd`'s pid. "Key 17 down" records as `type=keyDown key_code=17 flags=0x100`. A modifier's down and up
    both record as `type=flagsChanged`, as in `key_code=55` for Command. A `flagsChanged` record carries `key_code` and
    `flags` whoever posted it, since it holds a modifier and never a character. A `keyDown` or `keyUp` carries them only
    when `testmanagerd` posted it. An `app_became_active at=... current_event_type=N` line marks each time uniterm
    becomes active. `N` is the raw `NSEvent.EventType` of the event being handled, or `none`. A click's "Mouse up" records as `type=leftMouseUp`.
  - The log can quarantine uniterm for high logging volume and drop every later line. The kept log then holds a
    `QUARANTINED DUE TO HIGH LOGGING VOLUME` line for uniterm. An iteration with that line has lost its records, so a
    missing record in it is no evidence. Count such an iteration as neither a stall nor a clean run.
  - In an iteration with no quarantine line, no record means AppKit never dequeued the event. Either it never reached
    uniterm, or it never left the queue. A record of an unconfirmed event means uniterm took it and its confirmation never came. A record also names the key
    window and the first responder at the moment uniterm took the event. AppKit merges queued moves, drags, and
    scrolls, so a missing record for one of those proves nothing. A press on the menu bar leaves no record either.
  - The app's `window_resigned_key` and `window_became_key` lines show another app's panel taking the keyboard while
    uniterm stays frontmost.
- A failure that reproduces reliably is a bug. File it under `spec/bugs/`.
- Never fix a flake with retries, longer timeouts, or weaker assertions. A wait may grow only when a measurement
  shows that one observation costs most of the old wait. The entry then records that measurement.
- A local UI run needs the pointer and keyboard left alone.

## Potential

### `TableDriveReadTests.testAClosedTableLeavesTheLine`, a looked-at file still held as the test ended

- Seen: 2026-12-29, once, in CI run 52598425147, attempt 3, job `package (1)`, on PR #341, which did not change this
  test or the code it covers.
- Evidence: `TableDriveReadTests.swift:53`, in the teardown. One looked-at file was still counted as held. Every
  assertion of the test itself held.
- Cause, reproduced: the teardown waited until no read held a place or stood in a line, then read the count of looked-at
  files once. A cancelled read leaves the line at once, but its task holds the file until the task ends. With that end
  held back for 200 ms, the test failed with the same message.
- Fix: "Wait for a cancelled read to let go of its file in the drive read tests". The teardown waits for the count to
  reach zero. It passed with the same hold. `DataDriveReadTests` had the same teardown, and has the same fix.
- N: not counted yet. The CI attempts that ran the test before the fix have not been listed.
- Status: fixed. Stays under Potential until its N is counted and reached.

### `ExecDriverChannelTests`, a driver's log line that arrived after the event the test waited for

- Seen: 2026-12-29, once, in CI run 52492660771, attempt 3, job `package (0)`, on PR #339, which did not change this
  test or the code it covers.
- Evidence: `testABadListIsAnsweredBadArgumentAndTheNextDeclarationStillReachesTheHost` failed at
  `ExecDriverChannelTests.swift:940` and `:941`, with an empty status history. It was the first test of its class to
  run, and it took 3.9 s.
- Cause, reproduced: the test waited until the host was asked about the second list, then read the refusal of the first
  one from the status history. The driver logs the refusal first, but its log goes through stderr and its requests go
  through stdout. A thread of its own reads each pipe, so the request can arrive first. With each stderr line held for
  200 ms, the test failed with the same two messages.
- The same hold failed five more tests of the class. `testABadReadListIsAnsweredBadArgumentAndTheNextRequestStillReachesTheHost`
  had the same race. The other four waited for one line and then read a line the driver writes after it.
- Fix: "Wait for the driver's last log line before reading its log". Each of the six waits for the last line it reads.
  All six passed with the same hold.
- N: not counted yet. The CI attempts that ran the test before the fix have not been listed.
- Status: fixed. Stays under Potential until its N is counted and reached.

### One key press taken twice, in any test that types into a terminal

- Tests: `BrowserPageUITests.testARealClickOnALinkToAnotherAppAsksAndCancelOpensNothing` and
  `ScreenshotReviewUITests.testADarkTerminalsScreenshotBesideItsPaneForReview`.
- Seen: 2026-12-27, in UI shard 0 on GetMac's paid Macs, in attempt 1 of #323, run 52040264186, job 160907897390.
  #323 changes only CI. The test was the 42nd to run in its shard. The shard's selection was
  `BrowserBlockingUITests`, `BrowserFullscreenUITests`, `BrowserPageUITests`, `BrowserRemoteUITests`,
  `BrowserUITests`, `CanvasUITests`, `CommandMarksUITests`, `CommandPaletteUITests`.
- Evidence: "the fixture server never listened". The test typed `sh ${UT_SCRATCH}-fixture/start.sh`, and the terminal
  showed `sh ${UT_SCRAATCH}-fixture/start.sh`, so the script never ran.
- Evidence: the kept log `ui-test-kept-log-shard-0.txt.gz`. `testmanagerd` sent the A's key down once, as event 11155.
  uniterm took it off its queue twice, at 02:27:37.148 and 02:27:37.149, with the same event number and timestamp. The
  key up came once. No event went unconfirmed, and uniterm was frontmost.
- It was the only key down taken twice within 20 ms, among 6,129 in this log and 3,901 in a kept log of shard 1.
- Seen: 2026-12-27, in UI shard 2 on GetMac's paid Macs, in attempt 1 of #332, run 52175387026, job 161341394214. The
  test failed with "the colored lines never printed". It typed `sh ${UT_SCRATCH}-colors.sh`, and `sh` ran with
  `-colors.sh` as its options, as it does when the name has a letter too many.
- Evidence: the kept log `ui-test-kept-log-shard-2.txt.gz`. `testmanagerd` sent the A's key down once, as event 27077.
  uniterm took it twice, both at 22:16:47.913 and 0.4 ms apart, with the same event number and timestamp. The key up
  came once. It was again the only key down taken twice within 20 ms, among 5,399.
- Cause found: XCTest's keys pass through `AutomationModeUI`, a macOS process. macOS ended it for passing its memory
  limit, as the `per-process-limit` in two runs' `JetsamEvent` reports says. It starts again at once. Keys it held when
  it ended reach uniterm a second time. The three kept logs show eight ends. The two that came amid typing are the two
  sightings.
- Reproduced in the test VM by freezing that process for 0.2 s and then ending it, while a test typed. All four ends
  replayed every key it had held, with no post from uniterm's process, and the typed text came out wrong. Ending it
  without the freeze, five times, replayed nothing.
- Fix: "Drop the keys macOS replays during a UI test". A debug build that records input drops a key with the number and
  timestamp of one it already took. A key that AppKit posts back, as a closing menu does, still counts. With the same
  four ends, it dropped 53 replayed key events, and the text came out right. No test can end the process from the
  runner's sandbox, so nothing in the suite covers this. The kept log has a `key_replay_dropped` line for each drop.
- Status: fixed, awaiting clean CI runs.

### `BrowserInputTests.testAScrollReachesThePageAsATrustedWheelAndMovesThePage`

- Seen: 2026-12-27, once, in a local full `make test-package` in the test VM. A UI run used the other VM at the time.
  The tree's changes touch no browser code.
- Evidence: the page's log held no wheel, so all three assertions on the wheel failed, at `BrowserInputTests.swift:223`
  to `:225`. The wait for the page to scroll had passed, and the test ended after 0.19 s. It then passed with the rest
  of its class alone, 26 of 26.
- Cause: the test waited for `window.scrollY` to rise and then read the page's log once. The page's listener is
  passive, so WebKit can scroll before the script hears the wheel. A page changed to note the wheel 500 ms late fails
  the old test with the same three messages. That shows the test's mistake. WebKit's own late delivery was not
  reproduced.
- Fix: "Wait for the wheel in the page's log in the browser scroll test". The test waits for the wheel in the log and
  for the scroll, each within the wait's usual bound. It passes against the late page.
- No other test in the class reads a signal after waiting for one that can come first. The typed and named key tests
  wait for the field's value, and each key is logged before it changes the field.
- No N: one local sighting, so no Count line.

### `LookupHelperSandboxTests.testAFolderWatchSeesAChange`, a change the watch never tells of

- Seen: 2026-12-25, once, in a full local package run in the VM. A full run earlier that day passed. It did not run in
  CI, so it adds nothing to N.
- Evidence: the test threw `io(35)` after 30 s, the read limit of its connection to the helper. The listing's replies
  had all arrived, and the watch's change never did.
- Cause: the test added its file one folder below the watched one, and a folder watch tells only of the folder and of
  its own entries. The test passed only when the events of its own setup reached the new stream late.
- Reproduced in the VM: with 2 s between the setup and the watch, the old test failed. The test of a precomposed name,
  which adds an entry of the watched folder, passed.
- Fix: "Change a file the folder watch test can hear". The test adds its file to the watched folder. With the same 2 s,
  it passed.
- N: none. The one sighting is local.
- Status: fixed. With no CI failure it stays under Potential.

### `FolderListingTests.testAListingMarkedFirstGoesAheadOfThoseWaiting`, a place freed before the listings waited

- Seen: 2026-12-25, once, in a full local package run in the VM. It did not run in CI, so it adds nothing to N.
- Evidence: the hidden tab's listing was read where the selected one's was expected, and the two changed places.
- Cause: a lister starts each listing on a queue of its own. The test freed the drive's one place without waiting for
  that, so the listing marked first could be started too late to go first.
- Reproduced in the VM: with the start of the listing marked first held for 0.5 s, the old test failed, and the fixed
  test passed.
- Fix: "Wait for each listing to start before a test frees a place".
- N: none. The one sighting is local.
- Status: fixed. With no CI failure it stays under Potential.

### `MovingTests.testALinkedFolderKeepsTheLinksPath`, Return before the link's kind arrived

- Seen: 2026-12-25, once, in a local package run of four test targets in the VM. A run of its class alone passed. It did
  not run in CI, so it adds nothing to N.
- Evidence: the pane still showed the folder's two entries where the link's target was expected.
- Cause: a listing follows no link, so a link's row is a folder only once its drive has answered. The test pressed
  Return without waiting for that.
- Reproduced in the VM: with the answer held for 0.5 s, the old test failed, and the fixed test passed.
- Fix: "Wait for a linked folder's kind before a test opens it".
- N: none. The one sighting is local.
- Status: fixed. With no CI failure it stays under Potential.

### `MapSaveRaceTests.testAStopBetweenTwoQuestionsEndsTheSave`, a check by the file watch taken for the save's read

- Seen: 2026-12-28, once, in a full local package run in the VM. It adds nothing to N, since no CI run has failed on it.
- Evidence: `XCTAssertEqual failed: ("0") is not equal to ("1")` for the questions asked, and the file still held the
  first change.
- Cause: the test lets the save's first read through and holds the next, and tells the save's reads by a task-local
  mark. A save first asks the file watch to go ahead. A watch still being set up starts again from there and inherits
  the mark, and so does the check of the file that it leads to. When that check read first, the save's own first read
  was held, and the test stopped the save before any question.
- Reproduced in the VM: with a check started under the mark just before the save, the old test failed with the same
  messages, and the fixed test passed. The watch itself was not seen doing it. That part is read from the code.
- Fix: "Hold a map save's read only after its first question is answered".
- N: none. The one sighting is local.
- Status: fixed. With no CI failure it stays under Potential.

### `BrowserRecoveryTests.testAStopWhileACloseQuestionIsUpStillClosesTheTabWithItsHistory`, a reopen that asked for the download again

- Seen: 2026-12-24, once, in a full local package run in the VM. The change under test only refused names that are not
  valid UTF-8. Two later full runs passed. It did not run in CI, so it adds nothing to N.
- Evidence: the failure was "timed out waiting until the reopened tab loads", after 32.2 s.
- Cause: the test waited only for the download to have a file. The file can appear before WebKit hears that the
  navigation became a download. Until then the view's address is still the download's, and it reads as loading. The test
  crashed the content process a few turns of the main loop later. When the report had not arrived by then, the history
  record the tab kept held the download's address as a load still on its way. The reopened tab asked the server for the
  download again, not for its page. The wait for the page then never held.
- Reproduced in the VM: at the old wait, the view still read `/held` and loading in 34 of 35 probe runs read. With the
  process killed there, the reopened tab asked for `/held` again in each of the 12 runs read after the first. With the
  test's crash moved there and its body looped, each of the four rounds that ended within the time limit failed with
  the same message.
- Fix: "Wait for the tab to leave a download before the recovery test crashes it". The wait also names the tab's page,
  loaded. With the crash still moved to just after the wait, 8 of 8 rounds passed.
- The product keeps what WebKit's record holds, so a process that dies in that gap reopens on the download's address.
  Nothing in the test asserts either way.
- N: none. The one sighting is local.
- Status: fixed. With no CI failure it stays under Potential.

### `TerminalCommandTests.testClosingTheSessionDuringACopyWritesNothing`, a copy that finished before the close

- Seen: 2026-12-24, in a full local package run in the VM. A rerun of its class alone passed. It did not run in CI,
  so it adds nothing to N.
- Evidence: `XCTAssertTrue failed - copied(trimmed: true)`, then
  `XCTAssertEqual failed: ("Optional("y\ny\n...")") is not equal to ("Optional("before")")` for rounds 8 to 11.
- Cause: the flood rounds took every copy to be cut off by the close. On an even round the test yields first, and the
  copy can write before the close, so `.copied` is a right answer. The clipboard was set to "before" only once, so
  each later round read the text that round 8 had left.
- Reproduced in the VM: with round 8 waiting for its copy before the close, the old body failed with the same
  messages.
- Fix: "Fix a flaky test of closing during a copy". Each round sets the clipboard again, and reads it just before
  the close to learn whether the copy had written. A copy that had not must say it was closed or gone, and must leave
  the clipboard alone. A second paused copy, whose one piece holds the whole output, fails without the write's own check.
- N: none. The one sighting is local.
- Status: fixed. With no CI failure it stays under Potential.

### `NetworkBodyTests.testARequestOfAnOldTargetIsExpiredAfterACrossSiteSwap`, a read before the frontend heard of the swap

- Seen: 2026-12-23, in a full local package run in the VM, and again in a rerun of its class alone. Three class runs
  then passed, as did one with that day's change reverted. The change touched only the terminal's copy code. It did not
  run in CI, so it adds nothing to N.
- Evidence: one body command was sent where none was expected. The read still ended as expired.
- Cause: the test read the old request as soon as the navigation finished. The frontend can hear that the page target
  was replaced only after that. In the gap it still holds the old request and the old target, so it sends
  `Network.getResponseBody` to the old target, which answers with an error. Nothing is fetched from the server again.
- Reproduced in the VM: 1 of 40 runs of the old body sent the command. With the frontend's two target notices held for
  1.5 s, the old body sent it, and the fixed body did not.
- Fix: "Wait for the new page target before reading an old request's body". The test waits until the connection has
  validated a target other than the old one, then reads once. In the VM the fixed body sent nothing in 200 of 200 runs.
- N: none. Both sightings are local.
- Status: fixed. With no CI failure it stays under Potential.

### `BrowserPageWaitTests.testAProgramsClickAndScrollOnAWaitingPageArriveAfterTheAnswerAndItsKeysAreRefused`, a held click's mouseup with activation

- Seen: 2026-12-22, once, in a full local `make test-package` run in the VM. It was the local check of a land-branch
  batch that does not touch the browser. The test was not first. It took 3.2 s.
- Evidence: `BrowserPageWaitTests.swift:488`. The page saw `[mousedown, 1, 1, 200], [wheel, 1, 1, 200],
  [mouseup, 1, 1, 200], [click, 1, 1, 200]`, so the mouseup and the click came with activation, where the test
  expects none. The click and the scroll still arrived after the answer, trusted. Alone in the VM it passed 3 of 3,
  at 1.9 to 2.2 s each.
- Seen again: 2026-12-25, once, in a full local `make test-package` run in the VM, on a change that does not touch the
  browser. The test took 1.1 s. It failed at line 495.
- Traces: each row is the event, then its event time, the page's time, and whether the page had activation. The times
  are in milliseconds of the page's clock.

  | Event | Failing run | Passing run |
  | --- | --- | --- |
  | Alert began after | 47 | 42 |
  | Answer came at | 49 | 43 |
  | `mousedown` | 48, 48, active | 43, 43, active |
  | `wheel` | 0, 49, active | 0, 43, active |
  | `mouseup` | 48, 49, active | 43, 44, not active |
  | `click` | 48, 49, active | 43, 44, not active |

- Cause, reproduced: the timing does not differ. The test read the page with `evaluateJavaScript` while the held events
  arrived. WebKit runs an app's script with a user gesture and ends the page's activation when the script ends. The
  passing runs were the ones where a read landed between the mousedown and the mouseup, so the test asserted its own
  effect. In the VM, with 500 ms of no script after the answer, the old assertion failed 9 of 9 times, and clicks on a
  page that does not wait kept activation in 4 of 4. That WebKit ends activation this way is inferred from those runs.
- Fix: "Read a held click only after it arrives". The page says through its title that the click and the scroll
  arrived, and the test runs no script until then. It now requires activation on the mousedown, mouseup, and click. With
  the fix it passed 17 runs in a row, with holds of 0 to 5.5 s.
- N: none. The sightings are local.
- Status: fixed. With no CI failure it stays under Potential.

### `DataViewerUITests.testTheTabKeysAddSelectCloseAndReopenTabs`, keys into the system's open panel past the time allowance

- Seen: 2026-12-21, once, in CI `app (0)` attempt 1 of #288, run 50743356333. #288 does not touch the data viewer. The
  test was not first in its shard. It exceeded XCTest's 1-minute allowance at 60.4 s with no failed assert.
- Evidence: the kept log `ui-test-kept-log-shard-0.txt.gz`. While the system's open panel held the keyboard, its first
  responder was `NSRemoteView`, and the keys typed into it left no input record. Events 26149, 26150, 26156, 26448,
  and 26450 were each confirmed implicitly by the 5 s confirmation timeout. Finder was frontmost at the test's start,
  and uniterm after its launch. The choice of a file in the panel took 56 s. In 7 earlier CI runs the test took 27 to
  41 s.
- Cause: the test launched with `realOpenPanel`, though it is about the tab keys. The panel runs in another process, so
  each key sent into it waits out testmanagerd's confirmation, and the test's time varied with how many did.
  `testTheFileRowNamesTheFileAndItsOpenButtonAddsATab` did the same, at 32 to 48 s in the same runs.
- Fix: "Answer the open panel by file in data viewer tests not about it". Both tests now take the app's answered
  panel, which still checks that the panel hangs from the window. In the VM they took 3.0 s and 2.4 s.
  `testLauncherOpensAnEmptyViewerAndItsOpenButtonLoadsAFile` and `OpenPanelUITests` still drive the system's panel.
- N: 1 failure in about 93 CI attempts that ran every app shard from 2026-12-09 to 2026-12-21, counted from job records
  rather than logs.
- Count: `DataViewerUITests.testTheTabKeysAddSelectCloseAndReopenTabs` since "Answer the open panel by file in data
  viewer tests not about it", N 93.
- Status: fixed. Seen too rarely to reach its count soon, so it stays under Potential.

### `DataAsideLoadTests.testAStopWithNoRowsNeverShowsTheNewTable`, a warning before the new table's lease

- Seen: 2026-12-21, once, in CI `package (1)` attempt 1 of #288, run 50734257993. #288 does not touch the data viewer.
- Evidence: `DataAsideLoadTests.swift:431` to `436`. The title read "b.csv", the tab changed twice, the description
  saved b.csv, and no memory warning was sent.
- Cause: the test sent the warning once the aside showed. The new table's lease is made only after its source resolves
  off the main actor, and a warning under the event fallback ends only the loads whose lease it predates. A warning in
  that gap ended nothing, so b.csv loaded and took the screen. A probe that sent the warning before the read started
  failed the same way on every run in the VM.
- Fix: "Wait for the new table's read before the warning that stops it". The test waits for the read, which starts
  after the lease is made.
- N: 1 failure in about 261 CI attempts that ran both package shards from 2026-11-29 to 2026-12-21, counted from job
  records rather than logs.
- Count: `DataAsideLoadTests.testAStopWithNoRowsNeverShowsTheNewTable` since "Wait for the new table's read before the
  warning that stops it", N 261.
- Status: fixed. Seen too rarely to reach its count soon, so it stays under Potential.

### `LauncherUITests.testAShortPaneKeepsTheFilterBoxAndScrollsToTheLastEntry`, a reach into Finder

- Seen: 2026-12-19, in a full `make test-app` run in the UI test VM. The test passed, and the run's list named the VM's
  Finder, reached during it. On CI that reach fails the shard. No CI shard read so far has listed it.
- Evidence: the reach came as the test asked whether the last entry was hittable, just after the arrow keys.
- Cause: XCUI asks the system what sits at the entry's place on screen. The list was still scrolling, so that place lay
  outside its visible part. Inferred: it lay below uniterm's window, over Finder's desktop. No frame was logged.
- Reproduced: the test alone reached Finder in 2 of 6 runs in the VM.
- Fix: "Ask whether a launcher entry can be clicked only once it shows". The test compares the entry's frame with the
  list's first. With the fix, 18 of 18 runs reached nothing.
- N: none. No CI attempt has failed this way.
- Status: fixed. Stays under Potential, since an entry with no CI failure has no N.

### `MarkerUITests.testAnOverflowedTabBarScrollsByTrackpadAndShiftAndKeepsTheSelectedTabInView`, a reach into Finder

- Seen: 2026-12-26, twice, in UI shard 1 on GetMac's paid Macs, in runs 51876751585 and 51924086909. The test passed, and
  the reach into Finder failed the shard.
- Cause: the test asked whether the last tab was hittable while it was scrolled out of view. Its frame then starts at
  x 1172, and the window ends at x 1000. XCUI asks the system what sits at that place on screen. On a screen wide enough
  to hold it, that is Finder's desktop. On a screen 1024 points wide, the place is off the screen.
- Reproduced: 6 of 6 runs of the test alone in the UI test VM with a 1600x900 screen, and 0 of 13 at 1024x768.
- Fix: "Ask whether a tab can be clicked only once it lies in the window". With the fix, 8 of 8 runs at 1600x900 reached
  nothing.
- N: none. No run on GitHub's own Macs is known to have failed this way.
- Status: fixed. Stays under Potential, since an entry with no such failure has no N.

### `BrowserProgramSaveTests.testSaveTabsShowsTheUsersPanelAndWritesWhatTheUsersSaveWrites`, a save before the title

- Seen: 2026-12-19, once, in a full `make test-package` run in the UI test VM. Line 169 failed: ("130 bytes") is not equal
  to ("145 bytes").
- Cause: the test waited for the page to finish loading, not for its title. The title can arrive later. The program's save
  then wrote a tab with no title, and the user's save after it wrote `, "title": "ok"`. That text is exactly 15 bytes.
- Fix: "Wait for the page title before comparing two tab saves". The test now waits for the title too.
- N: none. No CI attempt has failed this way.
- Status: fixed. Stays under Potential, since an entry with no CI failure has no N.

### Package tests past the 120 s limit, with every dispatch thread blocked under PDFKit and Vision

- Seen: 2026-12-19, CI run 50575840236 attempt 1, `package (1)`, on draft PR #283. That branch was main plus a CI workflow
  change and one UI test, so it changed nothing a package test runs.
  `WindowKitTests.WindowScriptingTests.testACallerRefusedAfterTheDirectoryCheckOpensNoPaneAndNoTab` ran for 122 s and was
  aborted.
- Evidence: the sample says "Dispatch Thread Soft Limit: 64 reached in 1051 of 1051 samples -- too many dispatch threads
  blocked in synchronous operations". The blocked threads are these:
  - 64 on Vision's `VNRecognizeDocumentsRequestRevision1` queue, each in `-[VNRequest performInContext:error:]`, waiting
    on a semaphore.
  - 64 on `PDFKit.PDFDocument.formFillingQueue`. 53 of them wait for a slot in Vision's
    `VNControlledCapacityTasksQueue`, and 11 wait on another queue.
  - 6 on VectorKit's tile decode queues, waiting on a semaphore.
- Evidence: the main thread was freeing a map. It waited in VectorKit's `TaskContext::flushTileDecodeQueues`, under
  `md::World`'s release, for a tile decode queue.
- Evidence: the thread counts, one line per 5 s. The process held 4 to 8 threads for most of the run. Blocked threads then
  went from 3 at 03:50:55 to 30 at 03:51:06, 70 at 03:51:42, and 135 at 03:51:58. They never fell again. The climb runs
  through `TextAsideLoadTests`, `TextViewerCaptureTests`, `TextViewerRemoteTests`, and `TextViewerTabsTests`.
- Cause, reproduced outside the tests: `PDFView` sends each page that shows to Vision for text recognition. The work blocks
  its dispatch threads and never lets them go. The named test opens no PDF. It was the next one to need a thread.
- Evidence: a small program on macOS 27 opened PDFs in windows and then asked the global queue for an answer within 15 s.
  With 40 documents the answer came, with 86 threads held. With 64 or more it never came. Opening one every 0.5 s hung
  too. With PDFKit's page analysis off, 100 documents left 4 threads, and the answer came at once.
- Not known: why the Vision jobs never end, and why this run stalled when others pass.
- Not the entry on blocked animations below. No thread here is in `-[NSAnimation _runBlocking]`.
- Fix: "Keep PDFKit from using up the app's dispatch threads". The text viewer turns PDFKit's page analysis off.
  `PDFPageAnalysisTests` failed before the fix and passes with it.
- The app had the same fault. See `spec/bugs/20261219-many-open-pdfs-can-use-up-the-dispatch-threads.md`.
- N: not counted. This is the first CI sighting.
- Status: fixed. Stays under Potential until CI has enough clean runs.

### `TerminalFrameCaptureTests`, a child that drew before its terminal had its size

- Seen: 2026-12-19, in local loops on the new CI machine, an Apple M6 with macOS 26.6.2 in a Tart VM. With the class run
  alone on main, 3 tests failed in 5 of 5 rounds and 2 failed in 4 of 5. They are
  `testAFrameCarriesTheColorSpaceItsSurfaceIsTaggedWith`, `testAFrameHoldsTheColorsAndTheImageThatAreOnScreen`,
  `testAHiddenSessionGivesItsCurrentCellsAndNotItsLastFrame`, `testLiveSurfaceAcceptsKeysAndDrawsAfterMovingWindows`,
  and `testTwoCapturesAtOnceEachGetTheirOwnFrame`. Full package runs there failed 0 to 2 of them.
- Evidence: the stuck frames held 452608 or 453152 red pixels of 1600x800. The second is exactly 49 by 17 cells of 16 by
  34 pixels. The first is one cell less. A session starts on a 49 by 17 grid, and the window gives it 99 by 23.
- Cause, reproduced: libghostty starts each surface at 800 by 600 pixels, and applies a resize to the terminal 25 ms
  late. The fixture's child colored the screen once. A child that drew before the resize colored only the first grid,
  and nothing colored the cells the resize added. On an M3 Max the child drew after about 58 ms, measured once. The
  test sized the view after about 6 ms, so the resize was due at about 31 ms, and 6 rounds there passed. With the resize
  forced to land after the draw, the M3 Max gave the same two pixel counts.
- Fix: "Start each terminal on its pane's grid". A session takes its size when it is made, so the child never sees another
  grid. `testAChildThatDrawsBeforeItsViewIsPlacedDrawsTheWholeScreen` places the view only once the child has drawn. It
  failed before the fix with 452608 red pixels, and passes now. The fix replaces "Make the frame capture fixture's child
  wait for its size", which held the child back in the fixture alone.
- Checked on the M6: 2026-12-19, with the class run alone in 5 rounds. Before the fix, 23 of 35 test runs failed. With it,
  all 40 passed, the new test included, and none took longer than 1.2 s. The class also passed in 3 of 3 full CI-style
  runs there later that day.
- The app had the same fault. See `spec/bugs/20261219-a-fast-program-draws-before-its-pane-is-sized.md`.
- N: none. No CI attempt has failed this way.
- Status: fixed, and confirmed on the M6. Stays under Potential, since an entry with no CI failure has no N.

### `WindowSetTests.testAnAppearanceChangeReachesEveryOpenWindow`, two appearance controllers undoing each other

- Seen: 2026-12-19, in local runs on the M6. The window tests from M on ran after about 30 minutes of UI tests in the same
  VM. The test took 91.6 s once, and passed the 120 s limit twice. It never hung in a freshly started VM.
- Evidence: a sample of the hung process had 1,838 of 1,885 main-thread samples in an appearance controller's write of
  the app's appearance.
- Cause: each controller wrote its own setting back whenever the app's effective appearance changed. Two live
  controllers with different settings undid each other for as long as both lived. Reproduced on an M3 Max with two
  controllers and no windows. They passed 4,000 writes, and nothing else on the main actor got a turn.
- The second controller came from an earlier test. XCTest keeps every test instance until the process ends, and 27 test
  classes never cleared their fixture. When this test started, 394 controllers and 236 main windows were still alive.
  Each appearance change redrew all of those windows, which is why the test slowed down as more tests ran before it.
- Fix: "Stop two appearance controllers from undoing each other". Only a settings change writes the app's appearance now.
  `testTwoControllersWithDifferentSettingsDoNotUndoEachOther` failed before the fix with 11 changes where 1 was due.
- Also fixed: "Release each window test's fixture when the test ends". The test went from 2.9 s to 0.4 s after the other
  window tests on the M3 Max.
- Checked on the M6: 2026-12-19, in 3 full CI-style runs across two VMs, with the window tests from M on after the UI
  tests. That is the order that hung. All 3 runs passed, and this test took 0.24 to 0.31 s. The runs used a Makefile
  patch, not merged, that runs the window tests as a target of their own.
- Not explained: why it hung only after the UI tests.
- N: none. No CI attempt is known to have failed this way.
- Status: fixed, and confirmed on the M6. Stays under Potential, since an entry with no CI failure has no N.

### `ExecDriverChannelTests.testEndingTheCommandsDropsTheInvocationsThatWaitBehindAStalledReader`, a dropped stderr line

- Seen: 2026-12-19, once, in CI run 50536417588, job `package (0)`, on PR #279, which did not change this test or the
  code it covers.
- Evidence: `ExecDriverChannelTests.swift:1041` failed with "timed out waiting until the driver hears the end of its
  commands". The test took 18.1 s.
- Cause, reproduced: the driver logged two stderr lines for each of 400 events, and the test looked for a later line in
  the status history. The app keeps 64 lines of stderr between two drains on the main thread and drops the rest. A main
  thread that drained too slowly lost the line the test waited for. With the main thread held for 1.5 s after the
  release, the test failed the same way. A lost line could also have hidden an invocation the driver heard.
- Fix: "Read what the driver heard from a file, not from its stderr". The driver writes each message it reads to a file,
  and the test also requires all 400 events. It passed with the same hold, and it failed with the product's drop of
  queued invocations removed.
- N: not counted yet. The CI attempts that ran the test before the fix have not been listed.
- Status: fixed. Stays under Potential until its N is counted and reached.

### `ExecResultHoldTests.testARevokeReplacesQueuedCaptureReplyChunksWithEndedErrors`, a revoke before the last reads arrived

- Seen: 2026-12-19, once, in a local `make test-package` run while another project's tests kept the machine at a load
  average of about 23. The run's branch changed no exec driver code.
- Evidence: `ExecResultHoldTests.swift:306` found 5 chunk answers where at most 1 is allowed. Answers 2 to 8 were
  `ended` errors, and answers 9 to 12 were chunks.
- Cause, reproduced: the test revoked once the driver's "reads sent" line arrived and one read was held. That line comes
  through stderr, and the reads come through stdout, so the line can arrive first. The last 4 reads reached the channel
  after the revoke, and were answered as usual. With the fixture made to write the line before its last 4 reads, the
  test failed with the same 12 answers.
- Fix: "Revoke only once every capture read has arrived". The test counts the reads the host answered and the reads the
  channel holds, and revokes once they make 12. It passed with the same forced order.
- N: none. No CI attempt has failed this way.
- Status: fixed. Stays under Potential, since an entry with no CI failure has no N.

### `PackageProtocolTests.testARefusedNativeRunsFolderIsGoneBeforeTheRefusalArrives`, a read that failed under outside load

- Seen: 2026-12-19, once, in the same local run as the entry above. The test took 17.1 s.
- Evidence: the test threw `HelperWire.WireError error 5`, which is `io`. The raw peer's reads give up after 10 s, so a
  timed-out read is the likely cause. The error's text leaves out its `errno`, so the log does not prove it.
- Unchecked: which step was slow. The test sends 401 files, and the app writes them all and removes them before it
  refuses. The test took 0.5 s in a later run on the same machine, under a higher load average.
- New evidence: "Name the failed read in the refused package test". The next failure's message gives the read's error
  with its `errno`, the time since the send, and the number of items left in the runs root. `io(35)` is a timed-out
  read. Items left then mean the app was still writing or removing files, and none means it was slow to answer.
- N: none. No CI attempt has failed this way.
- Status: unresolved.

### `TerminalSessionIntegrationTests.testAProgramStartedInATerminalLeadsItsOwnGroupAndStopsAsOne`, a group read before the child left the test's

- Seen: 2026-12-20, once, in CI run 50560596816, job `package (0)` attempt 1, on PR #281, which changes no terminal or
  process code.
- Evidence: `TerminalSessionIntegrationTests.swift:1916` failed with "("Optional(31600)") is not equal to
  ("Optional(61137)")". The child 61137 was in group 31600. A crash report from the same job names 31600 as the `xctest`
  process, so the child was still in the test's own group.
- Cause: the test read the child's group as soon as `processStarted` arrived. That event follows the fork, and the child
  takes a group of its own only after it, before its exec of `login`. The event was right to name that child. The app
  signals a group only once the child leads it, so it never signals its own group in that window.
- Fix: "Wait for login's child before reading its process group". The wait for that child was already in the test, after
  the group checks, and now comes before them. A child that never leads its own group still fails. The race was not
  reproduced, so the test pins the fix, not the failure.
- N: not counted yet. The CI attempts that ran the test before the fix have not been listed.
- Status: fixed. Stays under Potential until its N is counted and reached.

### `DocumentHelperTests.testACrashingHelperLeavesThePaneRunningWithAMessage`, a fresh helper ended before its hello

- Seen: 2026-12-19, once in CI, in `package (1)` attempt 1 of PR #268's run 50414563888, at 00:51. #268 changes only
  a browser tab's detach. `DocumentHelperTests.swift:43` read a message where it expected text: "“good.rtf” could not
  be read. The document reader stopped answering." Line 44 then failed too.
- Cause: the test harness's watchdog. `Harness.settings` probes the real helper every 40 ms with a 500 ms pong grace,
  so a limit is reached fast. The app's grace is 3 s. The test starts a second helper right after the first one
  crashed, on a runner that had just built the package. A helper that took more than about 540 ms to send its hello
  was ended as unresponsive before it read the file. This is the same race as the stand-in entry for
  `testAHelperThatSendsGarbageIsRefused` below, with the real helper's start in place of a shell's.
- Fix: "Hold test helper probes until the helper's first frame". The document and image test harnesses now hold probes
  until the helper's first frame for every helper, not only for stand-ins. Each helper sends its hello before it reads
  a request, so every injected fault still comes after probes start. The two image and document targets pass, 588
  tests. A real helper's start cannot be slowed without a seam in the product, so the change pins the fix, not the
  sighting.
- N: 1 failure in the 403 CI attempts that ran the test from 2026-11-08 to 2026-12-19.
- Count: `DocumentHelperTests.testACrashingHelperLeavesThePaneRunningWithAMessage` since "Hold test helper probes until
  the helper's first frame", N 403.
- Status: fixed. Seen too rarely to reach its count soon, so it stays under Potential.

### The `changes` job, a full-history checkout fetch that stalled until the job limit

- Seen: 2026-12-18, once in CI, in the `changes` job of PR #267's run 50380972893, attempt 1. The PR changes only a
  bug file under `spec/bugs/`. `actions/checkout` started its `git fetch` of every branch and tag at 20:22:54 UTC and
  printed nothing more. The job's 5-minute limit cancelled it at 20:27:53, and `ci` then failed on the cancelled
  `changes`.
- Measurement: the same step on PR #266's run, started minutes earlier on the same repository, finished in seconds.
  Of the last 150 `ci` runs, this is the only one whose `changes` job did not succeed.
- Cause: unknown. The fetch received no pack data, so the stall came before or during the transfer from GitHub. The
  log does not say whether it stalled at connect, at the ref advertisement, or in the pack.
- Tracing: "Keep git's traces when the changes job's checkout stalls". The checkout step now has a 3-minute limit of
  its own, so the job keeps time to upload `checkout-trace-changes-attempt-<N>`. That artifact holds git's event trace
  and its curl trace. At the next sighting, the event trace's last region names the fetch phase that stalled, and the
  curl trace's last lines name the request.
- No N: a job timeout names no test, so it has no Count line.
- Status: tracing added. Stays under Potential until a sighting names the cause.

### `BrowserWebsiteDataTests.testClearRemovesTheCookieAndTheHostsAndReloadsNoTab`, no local storage to clear

- Seen: 2026-12-18, once in CI, in `package (0)` of PR #263, run 50294102713, attempt 1. PR #263 changes no browser
  code. `BrowserWebsiteDataTests.swift:169` failed with "a real page made no local storage to clear" after 3.782 s.
  The other 11 tests of the class passed. The job's log shows no network process restart near the failure.
- Not reproduced: `make test-package-select PACKAGE_TESTS='BrowserWebsiteDataTests'` passed 5 runs of 5 on macOS
  26.7.3, the test taking 0.29 s each time.
- Cause: unknown. Three causes fit the failure line. The page's write may not have taken effect, since the test ran
  it through `try?` and dropped any error. The write may not have reached the network process when the store was
  asked. Messages from the page and from the app reach that process over separate connections, so nothing orders
  them. Or the store may have answered from a network process that lost the write.
- Tracing added: the failure message now names what the page's write read back, or what it threw, how long the
  store took to answer, and every record the store holds, by site and type. A write that threw or read back nil
  points at the page. A good read-back with no records at all points at the store's answer. A good read-back with a
  record for the fixture's site of other types, such as cookies, but no local storage, points at the write arriving
  after the question. A long answer time points at a busy or restarted network process.
- Status: open. Seen once in CI.

### `BrowserPageExceptionTests`, two loads through the CONNECT relay that never finished

- Seen: 2026-12-18, once in one CI attempt, in the `package (0)` job of PR #260. Neither test ran first in its job.
  `testADocumentExceptionNeverLiftsBlocksForAPageWhoseUserinfoNamesItsHost` and
  `testAHidingOnlyExceptionNeverLiftsBlocksOnAHostThatStartsWithItsDigits` each timed out waiting until the page
  finishes loading, after 34 s and 30.5 s. The tests between them passed in under a second. So did
  `testADocumentExceptionLiftsBlocksOnItsOwnPagesOnly`, which loads through the relay three times. The PR did not
  touch the browser. Both tests passed in a local class run the same day.
- Evidence: `BrowserPageExceptionTests.swift:80` at the time. Both failing tests reach a host other than `127.0.0.1`,
  so their loads go through `ConnectRelay`. The failure message carried no state.
- Cause: unknown. The load could have stalled in the relay's accept, its CONNECT read, its connection to the fixture
  server, or its tunnel. It could also have stalled in WebKit after the page came back, or the title could have
  arrived without the load ending.
- Tracing added: the wait's message now names the title, `isLoading`, the web view's address, whether an error page
  shows, the applet's posts, every request the fixture server read, and the relay's trace. The trace lists each
  tunnel's steps in order: accept, the client's and server's states, the CONNECT, the established reply, and how many
  bytes each direction carried before it ended. No `GET /page/a` in `served` means the request never reached the
  server, and the trace's last step shows where it stopped. A served page with title `loaded` and loading still true
  points at WebKit. `harness.host.until` now builds its message only when the wait runs out, so the state is read at
  that moment. Read it in the failure line of the test.
- Seen again: 2026-12-20, once, in a full `make test-package` run in the UI test VM.
  `testADocumentExceptionLiftsBlocksOnItsOwnPagesOnly` timed out waiting until the page finishes loading. The new trace
  names the step. The relay read the CONNECT, and its own connection to the fixture server then stayed at `waiting` with
  POSIX error 48, "Address already in use". `served` was empty, so the request never reached the server. The test passed in
  the full run before it and in the two after it. Why a connection to a loopback server reports that error is unknown.
  Whether the CI sightings stopped at the same step is unknown too, since they carried no trace.
- Status: open. Seen once in CI, and once locally.

### `CanvasUITests.testTokenColorsFollowTheAppearance`, a dark launch drawn light

- Seen: 2026-12-18, once in one CI attempt, in the `app (0)` shard job of PR #260, run 50216148180. It did not run
  first in its shard. The shard ran `BrowserBlockingUITests BrowserPageUITests BrowserRemoteUITests BrowserUITests
  CanvasUITests CommandPaletteUITests ControllerConsentUITests ControllerRunUITests DataViewerUITests
  DirectoryWaitUITests DockedPaletteUITests ExecPaneUITests FileOpenUITests FormLayoutUITests`. It passed in a local
  run the same day, on macOS 26.7.3 with the system in light, as the runner was.
- Evidence: `CanvasUITests.swift:319` at the time: "in dark the box drew (30, 102, 245), not (137, 180, 250)". That is
  Latte's blue. The `canvas-dark` attachment shows the whole window light, its chrome and status bar included, so the
  app ran light, not just the canvas. The test launched twice into one scratch settings suite, light first and then
  dark. The kept log records no appearance from the app.
- Cause: suspected, not confirmed. A `dark` setting resolves to Mocha whatever the system shows, so a window drawn
  wholly light means the app read the setting as `light` or `system`. `makeDefaults` in the app delegate says a suite
  opened by path on macOS 26.7 can keep answering with a value another process wrote, even after this process
  overwrites it. The light launch wrote `appearance` first, so the dark launch may have read light. The local run did
  not show it, so the read is not stable.
- Fix: the light and dark checks are now two tests, `testTokenColorsFollowTheLightAppearance` and
  `testTokenColorsFollowTheDarkAppearance`. Each has a suite of its own. Every launch in a test seeds the same
  appearance, so no launch can read the other appearance from the suite.
- Tracing added: the app logs each palette it resolves under the `appearance` category, with the setting it read, the
  app's effective appearance, and the flavor. The kept log now takes that category. A line that reads `setting dark`
  with a light box points away from the settings, at how the window applies the palette. `setting light` or
  `setting system` under a dark seed confirms the stale read. Read it in the kept log of the failed shard.
- Second sighting: 2026-12-18, in the `app (0)` shard of PR #263, run 50261835042.
  `CanvasUITests.testAnExportedSVGDrawsAsThePaneDoes` launched light, then dark, into one suite. The dark launch's
  kept log reads `setting light, effective dark false, flavor latte`, and its pane capture is light. That confirms the
  stale read for a second launch in a different appearance. The test is now two tests,
  `testAnExportedSVGDrawsAsThePaneDoesInLight` and `testAnExportedSVGDrawsAsThePaneDoesInDark`. The app-side cause in
  `makeDefaults` is not fixed, so any test that launches twice with different appearances can still read the first.
- Status: open. Seen once in CI.

### `TextViewerUITests.testAnEditedFileReloadsInPlaceAndByRename`, no open panel asked for, then no shell prompt

- Seen: 2026-12-17, twice locally, then passed in a full `make test-app` run the same evening. It never failed in CI
  this time, so it adds nothing to N.
  - First, at 18:37:14, in a scoped run of five classes. "the app never asked for an open panel" after 10 s. The
    launcher closed after Cmd-7 and Return. The test-owned app from `UITests/OtherAppForeground.swift` was not running:
    its last launch, in `QuestionsWireUITests`, was terminated at 18:36:37. No other app came forward between uniterm's
    activation at 18:37:03 and the failure.
  - Second, at 18:42:17, in `TextViewerUITests` alone. "the shell never showed a prompt" after 42 s. The kept log's
    frontmost lines show Chrome in front at 18:41:36, 1.5 s into the test, then uniterm, then Chrome at 18:42:03 and
    WezTerm at 18:42:06. Another app took the front mid-test, so this sighting is no evidence about the test.
- Cause: unknown for the first sighting. Either Cmd-7 did not pick the text viewer, or the viewer did not ask for its
  file. The log cannot tell them apart.
- Tracing 2026-12-17: the test now checks that the launcher opened a text viewer before it answers the open panel. The
  check's message carries the focus report. At the next sighting, a failure there names a wrong pick and what held
  focus. A failure at the open panel then means the viewer opened and never asked.
- Status: tracing landed, cause unknown.

### `BrowserRemoteUITests.testAControllersFindScrollsToItsMatchAndSelectsIt`, a CONTAINS query that threw on a number

- Seen: 2026-12-16, once locally, in a `make test-app-select UI_TESTS='BrowserRemoteUITests'` run. The other 10 tests
  of the class passed. The check for the matched paragraph failed with `throwing "NSInvalidArgumentException: Can't
  use in/contains operator with collection 1 (not a collection)" - the page has no matched paragraph`. It never failed
  in CI, so it adds nothing to N. It ran 8th of 11 in its class, not first.
- Cause, read from the exception: the query matched the page's static texts with `value CONTAINS`. One element of the
  page reported the number 1 as its value, and the predicate throws on a value that is not a string. Which element
  carries a number depends on what the page's accessibility tree holds at the moment of the query.
- Fix 2026-12-16: the query matches the paragraph's exact text, as the same test already does for the page's top
  paragraph. An equality never throws on a number. The test then passed alone. The failure was not reproduced on
  demand, so the change pins the fix, not the sighting.
- Seen in CI: 2026-12-18, in the `app (0)` shard of PR #263, run 50261835042, with the same exception. That run's head
  did not yet hold the fix.
- Status: fixed. Stays under Potential until CI runs are clean.

### `ScriptLimitsTests.testASecondCtrlCEndsAScriptStuckInACallTheInterruptNeverReaches`, a first interrupt sent before the read

- Seen: four times, all locally, in full package runs on 2026-11-14, twice on 2026-11-27, and on 2026-12-08. Three of
  them were `make ci-package` in landing worktrees, one under heavy load from two other suites. The first Ctrl-C ended
  the script with `interrupted`, and the second found it `reaped`. It never failed in CI, so it adds nothing to N. The
  history is in `spec/bugs/20261114-second-ctrl-c-test-flaky-under-full-suite.md`.
- Cause, reproduced: the test sent the first SIGINT once the helper's main thread was in a kernel wait. A short wait on
  the way to the read passes that check too. The old fixture, with a 0.5 s sleep between its marker and its read,
  failed the same three assertions on every run.
- Fix 2026-12-16: the fixture reads two bytes in one call, and the test writes one. The test sends the first SIGINT
  once its own read end of the pipe shows nothing unread. The fixture keeps a 0.2 s sleep before the read, so the old
  check fails on every run and the new one passes.
- Status: fixed locally, no CI sighting. Stays under Potential until CI runs are clean.

### `make test-ci`, a quiet run of `run-swift-tests.sh` that lost its scratch folder

- Seen: 2026-12-13, once in one CI attempt, in `package (0)` of PR #252, run 49100959240. The check that runs
  `scripts/run-swift-tests.sh` 64 times under `/bin/bash` failed with `1 of 64 passing runs under /bin/bash wrote to
  standard error`. The run wrote `line 359: .../running.next: No such file or directory`, then
  `line 102: .../family: No such file or directory`. #252 touches no script.
- Cause, reproduced: macOS's bash 3.2 runs the script's EXIT trap, `rm -rf "$scratch"`, in a background job that is
  signaled before it has finished starting. The `passing` fixture ends at once, so the script signals its watcher
  right after forking it. The watcher then removed the scratch folder while the reader still wrote to it and before
  the script read `family`. A shell that signals a job just after `&` ran the trap in the job in 33 of 40 runs. A copy
  of the script that signals the watcher as it forks lost its folder in 7 of 8 runs.
- Fix 2026-12-13: the EXIT trap removes the folder only in the script's own process. It compares the parent of a
  process it execs with `$$`, since bash 3.2 has no `$BASHPID`. `test-ci.sh` now runs that early-signal copy 8 times
  and requires a quiet run, all output, status 0, and no folder left behind. It failed 7 of 8 before the fix.
- Status: fixed, awaiting clean runs. It has no Count line, since `scripts/flaky-clean-runs.py` counts XCTest
  "started" lines and this check is a shell script. The early-signal check fails on nearly every run without the fix,
  so each clean `package (0)` run is strong evidence on its own.

### `DocumentHelperTests.testAHelperThatSendsGarbageIsRefused`, a watchdog that outran a shell's start

- Seen: 2026-12-13, twice locally, in a `caffeinate -dimsu make ci-package` run and in a run of its class alone a
  minute later. `DocumentHelperTests.swift:175` failed its `could not trust` check after 1.66 s and 0.59 s. Sixteen
  later runs passed. It did not fail in CI, so it adds nothing to N.
- Cause, reproduced: the same race as the image client and list converter entries below, in the document helper. The
  stand-in is a `#!/bin/sh` script that writes garbage and never answers a ping. The test settings probe every 40 ms
  with a 500 ms pong grace, so a shell that needs more than about 540 ms to write is ended as unresponsive first. A
  stand-in that sleeps 0.7 s before it writes failed with `The document reader stopped answering.`
- Fix 2026-12-13: `DocumentHelperSettings.holdsProbesUntilFirstFrame` keeps the job from probing until the helper's
  first frame, as the image client's setting does. Only tests set it, through `Harness.standIn`, which every document
  stand-in now uses. The new 0.7 s stand-in test failed before the fix and passes now.
- Status: fixed locally, no CI sighting. Stays under Potential until CI runs are clean.

### `DebuggerTests.testAStepPausesAgainInTheSameEpisodeWithoutRestartingTheDeadline`, a deadline counted from a late timer

- Seen: 2026-12-12, once, in a full local `caffeinate -dimsu make test-package` run on `develop`, cg run X96VVD. It did
  not run in CI, so it adds nothing to N. The test ran in the full serial run, after
  `testARecoveryForTheUserResumesThePageAndTurnsDebuggingOff`. Its class passed alone 15 of 15 times, and four other
  full runs that day passed it. The work in flight touched no inspector code.
- Evidence: `DebuggerTests.swift:712`, the shared `expectUntil`, failed after its 20 s wait with
  `[breakpointResolved(breakpoint: 1, line: 2, column: 2)]`. The test took 24.55 s. The wait that failed was the last
  one, for the deadline's recovery, not the wait for the step's pause. Had the step's wait failed, the next line would
  have read `heard.pauses[1]` from fewer than two pauses and trapped, and no trap happened. The episode check after it
  raised no error either. So both pauses arrived in one episode, and the deadline never fired after the manual clock
  moved 31 s.
- Cause, reproduced: `DebugControl.startTimer` started a task that called `clock.sleep(for: deadline)`. That task runs
  on a later turn of the main actor, and the sleep read the clock only then. The test moves its `ManualClock` 20 s as
  soon as it sees the first pause. When the test's poll was already queued ahead of the timer's task, the clock moved
  first, and the deadline landed at 50 s. The test's 31 s never reached it. A busy full run makes that order more
  likely. The same delay applied in the app, where the deadline counted from the task's first turn instead of from the
  pause that the class's doc names.
- Forced order: `testTheDeadlineCountsFromThePauseEvenWhenItsTimerStartsLate` moves the clock 31 s inside the first
  pause's callback. That runs in the same turn as `startTimer`, before the timer's task can start. Before the fix it
  failed after 24.56 s with the sighting's text, `[breakpointResolved(breakpoint: 1, line: 2, column: 2)]`, and
  `clock=31.0 seconds sleeps=1`. It passes with the fix.
- Fix: "Count the debugger deadline from the pause, not from its timer's first turn". `startTimer` reads the end instant
  when the pause arrives and sleeps until it. `testTheDeadlineResumesThePageAndARecurringBreakpointCannotPauseItAgain`
  moves the clock the same way, so the fix covers its first stage too. Its own sighting above failed at a later stage
  and has another cause.
- Tracing kept: the step test's waits now name their stage, and print the pauses' episodes, the watch ends, the manual
  clock's time, and its count of sleeps. A sleep count of 1 with the clock past 30 s at the deadline wait would mean a
  deadline set from a late reading again.
- No N: one local sighting, so no Count line.
- Status: fixed locally, no CI sighting. Stays under Potential until CI runs are clean.

### A UI shard, cut off by its 38-minute test step with no test failed

- Seen: 2026-12-12, once in CI, in `app (0)` of PR #248's run 48966876233, attempt 1. Every test that finished passed.
  The step stopped at 38 minutes during `ImageViewerUITests`, the shard's last class.
- Measurement: the PR adds a Ghostty patch, so the Ghostty cache missed and the step built GhosttyKit from source,
  from 11:09:03 to 11:17:55 UTC. PR #247's run 48962337445 also added a patch, and the same shard's step took about
  34 of its 38 minutes. On #248 the build before the first test took 13.7 minutes against 11.7, and most classes ran 5
  to 30 percent slower.
- Fix: "Give a cold GhosttyKit build its own step and limit in the macOS jobs". The build runs as its own step with a
  15-minute limit, so the 38 minutes cover only the app build and the tests. Without the GhosttyKit build, the cut-off
  step needed about 31 to 32 minutes.
- Seen again: 2026-12-26, twice in CI, with no GhosttyKit build and no test failed. `app (1)` of a push to `main`, job
  160557870009, and `app (2)` of PR #324, job 160574695054, each ended at the 35-minute deadline. The second had run
  216 of its 226 tests.
- Cause: "End a UI test run at its deadline, or when its runner is stopped" ends the tests at 35 minutes, where the step
  had allowed 38. A shard had already passed in 36.7 minutes on 2026-12-25, in `app (2)`, job 160099356170.
- Fix: "Give a slow UI shard 42 minutes before its run is ended". The step's limit is 45 minutes and the job's is 77.
- Seen again: 2026-12-28, once in CI, in `app (1)` attempt 2 of #333, run 52225863240, on a GitHub runner. All 199
  tests passed. The run ended 0.1 s after the last one, at the 42-minute deadline. The app build and the class list took
  6.4 minutes of it.
- Measurement: the shards of recent passing runs took 29 to 39 minutes on GitHub's runners, and `app (1)` was most often the
  slowest. `FileExplorerUITests`, `CommandMarksUITests`, and `PaneCommandUITests` had no recorded time, so the split
  weighed them by their test counts. The suite needs about 91 minutes of tests, so an even split leaves about 36
  minutes a shard with the build.
- Fix: "Give a slow UI shard 50 minutes, and split the shards by fresh times". The step's limit is 53 minutes and the
  job's is 85. A split by the fresh times takes 2 to 3 minutes off `app (1)`.
- No N: a step timeout names no test, so it has no Count line. A UI shard stopped by its deadline or its test step's
  limit after the fix moves this entry back into question.
- Status: fixed. Stays under Potential until CI runs are clean.

### `MarkerUITests.testTheControllerSectionsOfATabMenuForReview`, the Revoke item fell outside the menu found

- Seen: 2026-12-12, once in CI, in `app (1)` of PR #248's run 48971427335, attempt 1. `MarkerUITests.swift:786`
  failed with "the menu found does not hold the whole tab menu" after 10.97 s. The test did not run first in its shard.
  It ran right after `testTheBadgeMenuNamesItsControllerForReviewDark`. The shard's selection was
  `InputRecordingProofTest LaunchServicesOpenUITests LauncherUITests LayoutUITests MapViewerUITests MarkerUITests
  MenuBarUITests MessageHistoryUITests OpenPanelUITests PaneControlUITests PaneInspectorUITests PaneTreeUITests
  PendingRequestsUITests PlaceholderPaneReviewUITests PresentationUITests`.
- The run before it on the same PR, run 48966876233, ran the same app and test code, and this test passed there in
  shard 1. The PR changes neither the tab menu nor this test.
- Evidence: the menu that held the go-to item lay at {{622, 73}, {314, 217}}. The test read the Revoke item's frame
  next and failed at once, so that frame lay outside the menu. The message named no frame. The `.xcresult` holds no
  attachment for the failure, and the kept log holds only the issue mark.
- Cause: unknown. Three causes fit. The Revoke query's first match could be an item in another menu. The menu's frame
  could still be moving when it was read. A second open menu could hold the go-to item.
- Tracing: the failure message now carries the menu's frame, the go-to, Revoke, and Close Tabs to the Right frames,
  each Revoke match with its frame, and every open menu's frame. A screenshot of the screen is attached as
  `<appearance>-tab-menu-frames.png`. At the next sighting, a second Revoke match names the query, a Revoke frame
  just below the menu names a frame read mid-layout, and two open menus holding the go-to name the menu search.
- No N: one sighting and no fix yet.
- Status: tracing added. Stays under Potential until a sighting names the cause.

### The `package` job, cut off by its 45-minute cap with no test failed

- Seen: 2026-12-11, once in CI, in the package job of PR #244's run 48735698981, attempt 1. Every test passed. The
  package tests ran from 07:25:44 to 08:06:55 UTC, and the cap cancelled the job at 08:07:33, during the app build
  for `test-helper-sandbox`. No test hung. The slowest took 28 s.
- Measurement: on main's run 48724485342 the steps after the package tests took about 4.3 minutes, so the cut-off job
  needed about 49.5. Successful package jobs from 2026-12-09 to 2026-12-11 took 31 to 45 minutes, and one finished 5 s
  under the cap. The same 6,172 tests took 21.8 minutes on run 48306968188's runner and 32.2 minutes on 48735698981's.
  The slowdown is spread across thousands of tests, with a median ratio of 1.44, so it is the runner's speed and not a
  few tests. The suite itself grew about 6 minutes over those three days. The numbers are in
  `spec/reports/20261205-ci-package-job-speed.md`, under "The 45-minute cap".
- Fix: "Split CI's package tests into two jobs by test target". Each half needs about 28 minutes on that slow runner,
  under a 40-minute cap.
- No N: a job timeout names no test, so it has no Count line. A package job cancelled by its cap after the fix
  moves this entry back into question.
- Status: fixed. Stays under Potential until CI runs are clean.

### `ScriptReplLimitsTests.testADeniedOperationFailsInTheReplToo`, denials counted before standard error caught up

- Seen: 2026-12-10, once in CI, in the package job of PR #237's run 48664546627, attempt 2.
  `ScriptReplLimitsTests.swift:1012` failed with `("2") is less than ("6")` after 0.049 s.
- N: 358. From the test's addition to the fix, 358 CI attempts ran it, and this was its only failure. Sixteen more
  attempts in that span have logs GitHub no longer serves, so N may be up to 374. The clean-run target is about 1,074
  runs, which CI will not reach soon. The entry stays under Potential for that reason. The forced-order test in
  "Forced order" below is the stronger evidence.
- Count: `ScriptReplLimitsTests.testADeniedOperationFailsInTheReplToo` since "Wait for a REPL's standard error
  instead of reading it once", N 358.
- Cause, traced and not reproduced: the test waited for `42` on standard output, then counted the sandbox's denials
  on standard error once. The two are separate pipes, and the answer can be read before the denials written ahead of
  it. The failure message read standard error a moment after the count, and it already held all six denials.
- Forced order: `ReplProcess` takes `errorLag`, which holds each chunk of standard error back before the test can
  read it. `testDenialsThatReachStandardErrorAfterTheAnswerAreAllCounted` runs the same check with a 500 ms lag. With
  the old count read once, it failed with `("0") is not equal to ("6")`. It passes with the fix.
- Fix: the test waits until standard error holds all six denials, then asserts exactly six. A REPL that let one
  operation through still fails when the wait runs out.
- The same race sat in `ScriptReplGrantTests.testAnUnknownCapabilityEndsTheReplBeforeItConnects` and
  `ScriptReplLimitsTests.testARunawayAllocationEndsTheHelperWithANoticeTheAppHears`. Each read standard error once
  after the process exited, and an exit does not mean the pipe was drained. Both now wait for their text. Neither has
  been seen to fail.
- Status: fixed locally. Stays under Potential until CI runs are clean.

### `HelperClientTests.testAnOversizeImageFrameIsRefusedOnItsHeader`, a real-time watchdog that outran a shell's start

- Seen: 2026-12-10, once, in a full local `caffeinate -dimsu make ci-package` run on a branch that changed only
  Markdown. `HelperClientTests.swift:515` failed with `Optional(HelperHost.HelperEnd.unresponsive)` after 1.6 s. It
  did not run in CI, so it adds nothing to N.
- Cause, reproduced: the helper is `Harness.scriptHelper`, a `#!/bin/sh` script that writes one frame and never
  answers a ping. The client's watchdog runs on real time, with `probeInterval` 40 ms and `pongGrace` 500 ms. A
  shell that needs more than about 540 ms to write its frame is ended as unresponsive before the reader sees the
  frame. With `sleep 0.7` before the script's `printf`, this test, `testAHelperOfAnotherVersionIsRefused`, and
  `testBytesThatBreakTheProtocolEndTheHelper` all failed this way. It is the same cause as the list converter entry
  below, in the image client.
- Fix: `HelperSettings.holdsProbesUntilFirstFrame` keeps the client from probing until the helper's first frame
  arrives, the way the list converter's fix holds its ticks. Only tests set it. Every stand-in now comes from
  `Harness.standIn`, which sets it, so no stand-in test can leave it off. After the first frame the watchdog runs as
  before, so a stand-in that spoke and went quiet still ends as unresponsive. Two new tests use stand-ins that sleep
  0.7 s before they write. Both ended as unresponsive before the fix, and pass now.
- Status: fixed locally, no CI sighting. Stays under Potential until CI runs are clean.

### `HelperClientTests.testAHelperOfAnotherVersionIsRefused`, no end seen from a stand-in in 20 s

- Seen: 2026-12-12, once, in a full local `caffeinate -dimsu make test-package` run on `develop`, with an uncommitted
  patch to the vendored Janet in the tree. It did not run in CI, so it adds nothing to N. The same full run passed
  18 minutes later without that patch. The test runs no Janet.
- Evidence: `HelperClientTests.swift:484` to `486`. The wait for `log.ended` ran out after 21.6 s, and `log.ended` was
  nil. The failure message carried no state. The next stand-in test in the class,
  `testAnOversizeImageFrameIsRefusedOnItsHeader`, passed in 3.2 s, where it takes well under 1 s alone.
- Cause: unknown. This is not the watchdog entry above, which ended as `unresponsive`. Here nothing ended at all.
  Suspected, not confirmed: the stand-in's frame never reached the client. `Harness.standIn` holds probes until the
  first frame, so a stand-in whose frame never arrives is never ended, and the test can only time out. A stand-in
  that never started, or a `printf` whose write to descriptor 3 failed, would both look like this.
- Tracing added: the wait's message now prints the client's events and `isRunning`. The next sighting shows whether
  the helper started and whether any frame arrived. Read it in the failure line of the test.
- Status: open. Seen once locally.

### `ImageZoomTests.testTheHelperReleasesAPrefetchedBitmapOnceItIsSent`, no prefetched image in 20 s

- Seen: 2026-12-13, once, in a full local `caffeinate -dimsu make test-package` run on `develop`, not first in its
  class. It did not run in CI, so it adds nothing to N. It passed alone in 0.24 s, and in its whole class in class
  order. Three later full runs that day passed it.
- Evidence: `ImageZoomTests.swift:968` and `970` at the time. The wait for the 4000 by 4000 prefetch ran out after
  about 21 s, and `log.images` was empty. The failure message carried no state.
- Cause: unknown. The prefetch was accepted, and the queue was idle, so it went to the helper at once. From there the
  client's watchdog ends the request well inside 20 s if no image comes. So something ended it, or the client never
  ran its watchdog. Which one is unknown.
- Suspected, not confirmed: a pong held behind the image. The helper's pong and the image body share the socket's
  write lock and one ordered stream. A ping sent while the 64 MiB body is in transit is answered only after the whole
  frame is written, read, and handled on the main actor. The test settings give that 500 ms. A loaded machine could
  end a healthy helper as `unresponsive` that way. No test holds the reply long enough to show it.
- Tracing added: each of the test's three waits now prints the client's events, `isRunning`, `decodesSent`, and
  `lastFootprint`. The next sighting shows the `ended` event and its reason. `unresponsive` points at the late pong.
  `overranTimeBound` means a slow decode. `overFootprint`, `crashed`, and `misbehaved` name themselves. No `ended`
  event at all means nothing arrived. Read it in the failure line of the test.
- Status: open. Seen once locally.

### `DebuggerTests.testTheDeadlineResumesThePageAndARecurringBreakpointCannotPauseItAgain`, no pause after debugging started again

- Seen: 2026-12-10, once, in a full local `caffeinate -dimsu make test-package` run on `develop`. It did not run in CI,
  so it adds nothing to N. The test ran in the full serial run, not first in its class. It passed alone right after in
  1.3 s.
- Evidence: `DebuggerTests.swift:676` failed with "debugging did not start again" after 38.8 s. The last wait allows
  20 s, so the earlier stages took about 18 s where they take well under 1 s alone. The whole class ran several times
  slower in the full run than alone. The failure message carried no state.
- Cause: unknown. Candidates are a refused breakpoint, a failed `dbg-on` command, and a page timer that stayed
  throttled or stopped after the resume. See `spec/bugs/20261210-debugger-deadline-test-fails-in-a-full-package-run.md`.
- Tracing added: the failure message prints the notices, the pause count against the count before re-enable, the
  watch ends, `isDebugging`, the breakpoint count, the page's `count` before the last wait and after it, and the
  milliseconds each stage took. A `breakpointFailed` notice means the second breakpoint was refused. A `commandFailed`
  notice means `dbg-on` or the breakpoint command failed. A page `count` that did not move means the timer stopped.
  A count that moved with no notice means the breakpoint never bound. "no answer" for the after count means the page
  was paused and did not answer. The stage times say which stage ate the 18 s.
- Moves to Fixed once a sighting names the cause and a fix lands.

### `SourceOpeningTests.testTheChosenFileReplacesInOneSourceViewersAndAddsATabInTheDataViewer`, a tab count read before the add finished

- Seen: 2026-12-09, once, in a full local `caffeinate -dimsu make test-package` run. It did not run in CI, so it adds
  nothing to N. It failed again when the class ran alone, so it is closer to confirmed than potential.
- Evidence: `SourceOpeningTests.swift:187` read the tab list as `["a.csv"]` where `["a.csv", "b.csv"]` was expected.
  The pane-local Open only queues the add. The add waits for a start-directory check off the main thread. The test
  asserted without waiting for that add.
- Cause: the test asserted before the add's completion signal.
- Fix: `SourceOpening.open` returns the add's task, and the test awaits it. `AddingFakeApplet` lost its yield loop for
  the same reason.
- Moves to Fixed with clean CI runs on a head holding the fix.

### `WindowsUITests.testChangingTheDockPositionMovesEveryWindow`, window 1 kept the old dock position

- Seen: 2026-12-09, once, in a local scoped UI run after a text viewer change. It passed when run alone. It did not run
  in CI, so it adds nothing to N.
- Evidence: `WindowsUITests.swift`, "window 1 kept it", after the 10 second poll in `waitForBar`. The failure message
  carried no state, so the run cannot say whether the bar never moved or the accessibility frames never updated.
- Cause: unknown. The test changes the dock from the menu while window 2 is key. It then reads window 1's accessibility
  frames, and a window that is not key may report stale frames. That is a guess.
- Tracing added: `waitForBar` keeps its last observation and the failure message prints it. The observation holds
  whether the bar and terminal exist, both frames, the window's frame, and how many windows the app reports. A repeat
  sighting names which of the two readings holds. A bar frame that never moved means the dock change missed the window.
  A bar frame in the new place on a late read means the accessibility tree lagged.
- Moves to Fixed once a sighting names the cause and a fix lands.

### `SessionLeaderSignalTests.testAnOrdinaryProcessCanStopContinueAndEndTheWholeSession`, a member read as unreached

- Seen: 2026-12-09, once, in a full local `caffeinate -dimsu make test-package` run. It did not run in CI, so it adds
  nothing to N. The run's change touched only the data viewer and table code. The class passed alone right after, 3 of 3.
- Evidence: `SessionLeaderSignalTests.swift:194`, the SIGKILL loop, read `unreached` where anything else was expected.
  The earlier SIGSTOP and SIGCONT loops, which have their own message, passed. The test failed on its first sighting
  with no timing or stderr to add.
- Lead, not confirmed: the loop lists the session's members once and kills them in turn. Killing one member ends
  others, such as `login` after its shell. A member that is exiting has lost its task before it reads as a zombie.
  `signal` then reads a token, gets ESRCH, reads no token on the retry, and still sees a matching start time, so it
  returns `unreached` for a process nothing can stop. A zombie alone does not do it, since `startTimeMicroseconds`
  reads nil for one and the result is `gone`. The window between the task's end and the zombie is not measured.
- Not known: which member it was, and whether the guard's token read or its signal failed.
- Tracing added 2026-12-09: the SIGKILL loop's failure message lists the members in order, and for each signalled
  member the result, the start time read right after, and `kill(pid, 0)`. At the next sighting, a nil start read with
  ESRCH after the `unreached` fits the lead, and the fix is then a design call in `ProcessInspection.signal` on what a
  task-less process that still has a start time reports. A matching start read means the member still lived, which
  points at the token read or at a permission refusal.
- Seen again, another way: 2026-12-20, once, in CI run 50562661146, job `package (0)` attempt 1, on PR #282.
  `SessionLeaderSignalTests.swift:203` found the leader still alive 10 s after the kills. No member read `unreached`.
  The test took 12.8 s, so it had spent 2.8 s before that 10 s wait.
- Likely cause of the second sighting, from the code and not reproduced: the test listed the session's members as soon
  as the session reported its leader. That report follows the fork, and the leader makes its own session only later. A
  list made before that is empty, so the test signalled nobody and then waited for a leader that still ran. The
  process group entry above has the same race, proven by the group it read.
- Fix for the second sighting: "Wait for the leader's child before listing its session". A child of the leader shows
  that `login` runs. The test now also fails when the leader is not in its own session, and the last failure's message
  lists each kill's result. A leader that outlives the kills with results listed would refute this cause.
- Seen again: 2026-12-23, once, in a full local package run in the VM. It did not run in CI, so it adds nothing to N.
  The run's change touched only the terminal's copy code. The class passed when rerun.
- Evidence: `SessionLeaderSignalTests.swift:168`, the SIGSTOP loop, "signal 17 did not reach" one member. That loop had
  no tracing, so the member and its state are not known.
- The lead can explain this one too, if a member exited by itself. Nothing is killed yet in that loop. The test lists
  the members as soon as `login` has a child, while the shell is still starting. `/etc/zprofile` runs
  `path_helper` then, and any such short-lived member can be exiting when its turn comes.
- The mechanism, now confirmed outside the test: a C probe on macOS 27.0 copied `signal` and pointed it at a child that
  exits by itself. It read `unreached` in 1809 of 2000 children with SIGSTOP and in 468 of 500 with SIGCONT. In every
  one the start time still matched, and the last try found no token. A child that only slept read `unreached` in none
  of 200. So the lead holds for a process that is exiting. It does not show that either sighting was one.
- Tracing added 2026-12-23: the SIGSTOP, SIGCONT, and SIGKILL loops now share one failure message. It adds each
  member's name, read before the first signal. At the next sighting, a nil start read with `kill(pid, 0)` errno 3 fits
  an exiting member, and the name says which one. A matching start read says the member still lived.
- No fix yet. Making `signal` report an exiting process as anything but `unreached` is the design call named above.
- N: not counted yet. The CI attempts that ran the test before the second sighting's fix have not been listed.
- Status: the second sighting is fixed if its likely cause holds. Which member the first and third met is unknown,
  with the tracing in place for all three loops.

### `InspectorConnectionTests.testAFailedCleanupNamesItsCause`, a time limit that started after the clock moved

- Seen: 2026-12-09, once, in CI `package` attempt 2 of #229, run 48297601941, at 12:30. `run-swift-tests` aborted it
  at the 120 s limit, after the test started at 12:29:56. #229's head touched no browser inspector code. The same test
  passed in 1.073 s in attempt 1 of #229, run 48286540640, whose head differed by one ExecDriver test file.
- Evidence: the hang file in the job log shows the main thread idle in XCTest's wait for the async test, in
  `-[XCTWaiter _synchronouslyWaitForTimeInterval:]`. No dispatch thread was blocked, and the counts stayed between 4
  and 8 threads, so the process had not run out of dispatch threads. Graphics was on and the console unlocked.
- Likely cause: an advance of the manual clock before the cleanup's time limit started to sleep. The cleanup starts its
  3 s limit in a task of its own, and delivers the dispose in another. The test waited for the dispose to be held,
  then advanced the clock 4 s. A limit task that ran after that advance took its deadline from the advanced time, 7 s.
  Nothing advanced the clock again, and the held dispose never answers, so the cleanup waited for good.
- Checked: a temporary probe delayed the limit task by 2 s in real time. The old test then hung until a 30 s limit
  aborted it. The fixed test passed with the same probe, in 3.17 s. The probe shows the mechanism, not that CI hit it.
- Not ruled out: a stall in `connect()`. The same manual clock carries its load and ready limits, so a WebKit stall
  there would also never time out. The sample cannot tell the two apart, since an async test's awaits show no frames.
- Fix: the test waits until one sleep waits on the clock before it advances, as `NetworkControlTests` already does. The
  wait for the cleanup's end is now bounded in real time and fails by name. No other test advances the clock right
  after `waitUntilHeld`.
- At the next sighting, "the cleanup's time limit never waited on the clock" or "the cleanup never ended after its
  time limit passed" names the step. A hang with neither message points at `connect()`.
- Status: fixed. It moves to Fixed once its clean CI runs count.

### `CommandPaletteUITests.testClearScreenFromABrowserClearsTheOutlinedTerminal`, typed text never showed in the first terminal

- Seen: 2026-12-09, once, in CI `app (0)` attempt 3 of #229, run 48314104541, at 15:04. It was not the shard's first
  test. #229 changed no palette, pane, or terminal input code. Attempt 2 of #229's earlier head, run 48297601941, passed
  the whole shard with the same app code.
- Evidence: `CommandPaletteUITests.swift:820` timed out after 20 s waiting for `far-marker` in terminal 0. The kept
  log holds an `input-recording` line for the click on pane 1 and for every key of `echo far-marker`. Each names the
  main window as key and a `terminal` as first responder. No event went unconfirmed, and the log has no quarantine line.
  So uniterm took every key, and a terminal was first responder.
- Not known: which terminal took the keys, and whether the shell echoed them. Every terminal shares the `terminal`
  identifier, in the test and in the input record.
- Also seen: a `SPRoundedWindow` from SafariPlatformSupport became key in uniterm 1.2 s before the click. That window
  shows 17 times in the shard, in tests that passed too, so it does not by itself explain the failure.
- Tracing added 2026-12-09: both marker waits now fail with each terminal's focus and the end of its text, then the
  shared focus report. At the next sighting, the marker in terminal 1 means the click did not move the keyboard. The
  command line with no marker line means the shell took the keys and never ran them. Neither means the keys went
  nowhere a terminal shows.
- Seen again: 2026-12-17, in CI `app (0)` attempt 2 of #257, run 50009063109, at 09:07. #257 changes the palette's
  go-to tab lookup and the terminal's mouse calls, but the first sighting predates both. The tracing fired.
- Evidence: terminal 0 held the keyboard. Its text ended `% echo far-marker` with no output line, so the click moved
  the keyboard and the shell echoed every key. Only the Return never ran. The focus report found a
  `CompletionListTableView`, labeled `Auto-Complete 0 Results`, with keyboard focus. uniterm's own sources make no
  such table. The layout holds a blank browser, and the first sighting saw a `SafariPlatformSupport` window go key
  just before the click.
- Likely cause, not confirmed: a completion list from WebKit's `SafariPlatformSupport` takes keyboard focus and
  swallows the Return. The same framework's `SPRoundedWindow` already intercepts pointer moves in UI runs with a web
  view. See the hover test's comment in `CommandPaletteUITests.swift`.
- `CompletionListTableView` is a class name in Safari's frameworks in the system's shared cache. Its selectors sit
  beside Safari's address-field completion and saved-account matching. WebKit loads Safari's support frameworks
  into a web view's host, which fits the browser pane. It does not rule out AppKit's own text completion for the
  terminal.
- Not known: what opens the completion list, and whether a user's Return can be lost the same way.
- Tracing added 2026-12-17: both marker waits now also name every element that claims keyboard focus, with its type
  and frame, the browser's frame, and uniterm's windows on screen with their layer and frame. At the next sighting, a
  list framed over the browser or in a window beside it points at WebKit. A list at a terminal's cursor points at
  AppKit's text completion for the terminal, which `GhosttySurfaceView` does not turn off. It adopts no
  `NSTextInputTraits`.
- Seen again: 2026-12-19, in CI `app (0)` attempt 1 of #273, run 50447111733, at 05:29. #273 changes no focus or key
  code. The tracing fired.
- Evidence: the list sat at `{740, 106, 314 x 225}`, under uniterm's own address field and not over web content. At
  launch the keyboard went to `browser-address`, then to terminal 0. The `SPRoundedWindow` turned key 0.7 s after that.
  `testmanagerd` sent the Return, key 36, and uniterm never took it off its queue. In the same shard the window also
  opened under the palette's field in windows with no web view. So WebKit is not the cause.
- Cause: macOS's AutoFill panel for one-time codes. AppKit offers it for any text field that takes focus, and it opens
  late, after the keyboard has moved on. A plain AppKit window with one text field opened the same
  `SPRoundedWindow`, and a debugger stack showed `displayOTPAutoFillRelativeToRect:` building it. A user can lose a
  Return the same way.
- Fix: "Keep macOS's one-time-code panel off uniterm's text fields". The app's `Info.plist` sets
  `NSAutoFillRequiresTextContentTypeForOneTimeCodeOnMac`, so only a field that asks for codes gets the panel. uniterm
  has no such field. In the plain window, the panel was built in 11 of 13 runs without the key and 0 of 13 with it.
- Not the fix: the `NSAutoFillHeuristicControllerEnabled` default, which Ghostty's app sets. On macOS 26.7.3 the panel
  was still built with it off.
- Not proved: the panel's absence in the running app. At the next UI run, the kept log holds no `window_became_key`
  line with `class=SPRoundedWindow`. One that does means the key did not work, and reopens this cause.
- Status: fixed, awaiting clean CI runs. N is not counted yet, so it has no Count line.

### `PDFPageReferenceTests.testTheLoadNeverWaitsOnAPageAndANewSlideEndsItsHelper`, an ended helper still counted

- Seen: 2026-12-19, once, in CI `package (1)` attempt 1 of #273, run 50453192934, at 06:33. #273 changes no PDF or
  text viewer code. The same job passed on #273's earlier head.
- Evidence: `PDFPageReferenceTests.swift:386` found a helper in `activeProcessIDs` right after the helper's process
  had ended.
- Cause: the test, not the product. Cancelling a draw queues the helper's kill on the main actor. The draw resumes
  there separately, and only then does the drawer forget the helper. The test waited for the process to end, then read
  the list at once. A one-second delay put before the draw's return failed the test at the same line on its first run.
- The same delay failed `testAReloadEndsTheOldPagesHelper`, which read the list the same way. CI has not seen that one.
- Fix: "Wait for the page drawer to forget an ended helper". Both tests now wait for the drawer to drop the helper's
  pid. With the delay still in, the whole class passed.
- Status: fixed, awaiting clean CI runs. N is not counted yet, so it has no Count line.

### `ClosePreparationTests.testAnInsertThatFailsAfterTheFitCheckKeepsTheEntryAndItsPreparation`, a reopen that claimed the step first

- Seen: 2026-12-09, once, in a full local `make test-package` run under `caffeinate`. It did not run in CI, so it adds
  nothing to N. The test passed alone right after.
- Evidence: `ClosePreparationTests.swift:590` read `[true]` where `[false]` was expected, so the one step ran on the
  main thread. The test closed a pane and reopened it at once, with no wait for the close's step to begin. A reopen
  that finds the box not begun claims the step and runs it on the calling thread, by design, as
  `testAThreadThatCannotStartLeavesTheStepToTheFirstReopen` pins. Under a slow schedule the preparation thread had not
  claimed the box yet.
- Cause: the test, not the product. It assumed the worker thread had claimed the step before the reopen. The class's
  other tests wait for the step first.
- Fix 2026-12-09: the test now settles the entry's preparation before the first reopen, as its neighbors do. That is a
  signal, not a longer wait. The race was not forced in a test, since the controller takes the shared scheduler.
- Status: fixed in the test, awaiting clean runs. No CI failure, so no N and no streak count.

### `CloseUndoLedgerTests.testEveryWayAnEntryLeavesTheLedgerFreesItsBox`, a trim while the worker claimed the box

- Seen: 2026-12-09, once in one CI attempt, in the package job of PR #233, run 48450532705. `CloseUndoLedgerTests.swift:79`
  failed with `XCTAssertNil failed: "WindowKit.ClosePreparation" - a trimmed entry's box lives on` after 2.5 s. #233
  touches no close or ledger code.
- Cause, traced and not reproduced: a worker loads its box from the scheduler's weak reference while it claims the
  step, and holds it strongly for that call. The test pushed the third close at once, with no wait for the first
  step to begin. A trim during the first worker's claim left the box alive. The test also took the shared scheduler,
  whose free threads depend on what earlier tests left.
- Fix: the test gives each box its own thread through a private scheduler, and waits for each step to begin before
  the ledger drops a box, as the class's neighbors in `ClosePreparationTests` do. The claim could not be paused in a
  test, so this pins the fix and not the failure.
- Status: fixed locally. Stays under Potential until CI runs are clean.

### `BrowserConsoleTests.testAFloodPastTheBurstIsCountedAsLost`, no flood line and no loss arrived

- Seen: 2026-12-09, once, in CI `package` attempt 1 of #224, run 48230779890, at 04:53. #224's head touched no browser
  code. Both waits ran their full 30 s. `BrowserConsoleTests.swift:430` timed out waiting for a loss, line 442 for
  `flood 1499`, and line 461 found no `rate` reason. So none of the 1,500 lines reached the watch, as message or as loss.
  The tests before and after it in the class passed. Main's CI passed it on the same day, and so did a local
  `make ci-package` on #224's head.
- Not known: whether the page ran the flood, and whether the watch was in place. The test dropped the page's
  evaluation error. Its `watch` helper also took a failed read of the tab's events as a ready watch, so a watch that
  never came up could pass as ready. The log holds no WebKit process line near the failure.
- Tracing added 2026-12-09: the test keeps the evaluation's error. Both waits' failure messages now name the
  evaluation's outcome, every `console-watch` state and reason, and the count and newest of the messages that arrived.
  The `watch` helper keeps waiting on a failed read and names the last read error if it times out. At the next sighting,
  an evaluation failure points at the page, a watch with no `ready` points at the bridge, and a ready watch with no
  messages points at the relay from WebKit.
- Status: cause unknown, tracing in place.

### `DirectoryResolverTests.testChecksOfOnePathShareOneCheckInFlight`, a gate opened before every caller joined

- Seen: 2026-12-08, once, at 15:32, in a full local `make test-package` run under `caffeinate`. It did not run in CI,
  so it adds nothing to N. No commit of that day touched the directory resolver, its tests, or the gate.
- Evidence: `DirectoryResolverTests.swift:97` read `["/share", "/share"]` where `["/share"]` was expected. The test
  took 11.063 s. Every other test of the class took at most 1 ms. The class passed alone right after.
- Cause found: a test that did not hold the first check open until the other callers had joined. It started three
  callers with `async let`, waited until one check parked in the gate, and opened the gate. Nothing showed that the
  second and third callers had reached the resolver. A caller that arrived after the first check answered started a
  check of its own. That check parked with no `open()` left, until the gate's own 10 s limit. A second `/share` and
  about 11 s fit that.
- Not known: what held the second and third callers back that long. The run kept no load figures.
- The product keeps its contract. `DirectoryResolver.isDirectory` looks for a running check of the path and adds its
  caller, or starts one, under one lock with no suspension before it. `finish` removes the entry under the same lock.
  So a second check of one path can start only after the first one answered. The test shares no state with another
  test: the gate and the resolver are locals.
- Checked: a temporary copy of the old test started the second and third callers after the first answer. Its one
  run failed with the same message at the same assertion, in 10.788 s.
- Fix: the test starts each caller with `Task.immediate`. An immediate task runs on the starting thread up to its
  first suspension, which here is the wait for the answer, after the caller joined. So every caller has joined before
  the test opens the gate. A temporary probe showed a caller's check already sent to the resolver's queue when its
  task returned, in 2,000 of 2,000 tries. The probe saw a caller that starts a check, not one that joins a running
  one. Both go through the same locked block.
  `testACallerInAnImmediateTaskHasJoinedBeforeTheTaskReturns` keeps that check, so a change that breaks it fails by
  name and the sharing test never races in silence.
- Also changed: `testALateAnswerNeitherMovesThePanelNorStartsAnother` had a gap of the same kind, never seen to fail.
  `panelStart` can answer before its detached check reaches the gate. The live path could then take the only slot
  first and reverse the order the test expects. The test now waits for the check to park first. That order could not
  be forced without a seam in the product, so the change pins the fix, not the bug.
- Open for the user: the resolver has no signal that says a caller joined a running check. A test seam for it is a
  design call, so none was added.
- Status: fixed locally. It moves to Fixed once its clean CI runs count. It has no N, since no CI failure was seen.

### Package tests past the 120 s limit, with every dispatch thread blocked in an animation

- Seen: 2026-12-08, six times, between 04:36 and 05:53, in local `make test-package` and `make test-package-select`
  runs of one session under `caffeinate`. Each time one test stopped, `scripts/run-swift-tests.sh` aborted it at the
  120 s limit, and the test process ended with signal 6. None ran in CI, so none adds to N.
  - 04:36, a full run: `BrowserInspectorTests.DebuggerTests.testABreakpointPausesTheFrameIsReportedAndResumeRunsThePageAgain`,
    5 min 30 s after the test process started.
  - 04:45, a full run that skipped `DebuggerTests`:
    `DirectoryResolutionTests.DirectoryResolverTests.testACheckBeyondTheCapWaitsForASlotAndIsNeverRefused`, after
    5 min 40 s.
  - 04:57, the selection `^[E-Z]`: `WindowKitTests.ExecLayoutTests.testADriverRunEndingDuringPreparationPublishesNothing`,
    after 4 min 14 s.
  - 05:25, the same selection: the same `ExecLayoutTests` test, after 4 min 20 s. Three tests failed on their own waits
    just before it. `ExecDriverChannelTests.testAnExitIsATypedWarningAndEndsTheChannel` took 19.9 s,
    `ExecDriverChannelTests.testCloseReturnsAtOnceAndEndsAChildThatIgnoresTerm` took 15.0 s, and
    `ExecLayoutTests.testADriverHasOneLayoutInPreparationAtATime` took 15.1 s.
  - 05:28, a narrower selection: `WindowKitTests.FileOpenCommandsTests.testASecondOpenDuringTheWaitStartsNoSecondPanel`,
    after 3 min 4 s.
  - 05:53, a full run: `BrowserInspectorTests.ConsoleGateTests.testAChurnOfWorkersIsRateLimitedAndCounted`, after
    4 min 55 s.
- Evidence: the script sampled the test process each time. All six samples carry the same line: "Dispatch Thread Soft
  Limit: 70 reached in 1950 of 1950 samples -- too many dispatch threads blocked in synchronous operations". The
  sample counts differ, and every one is the whole sample. Each sample's summary counts 70 threads in
  `-[NSAnimation _runBlocking]`.
- Evidence: in the 05:53 sample, each of those threads is a dispatch worker on `com.apple.root.user-interactive-qos`.
  It runs a block that calls `-[NSAnimation _runBlocking]`, which runs a run loop that waits in `mach_msg` for the
  whole sample. The main thread waits in XCTest's own run loop, inside `+[XCTWaiter waitForExpectations:timeout:enforceOrder:]`.
- Mechanism: the test process ran out of dispatch threads. A test that needs one to finish then waits forever. That
  fits a different test each time, and it fits the waits that ran out just before the 05:25 hang.
- Checked: each class passed alone. `FileOpenCommandsTests` passed alone at 05:48. The session reports that the full
  suite passed at about 09:45, with 6,125 tests in 871 s.
- Ruled out: the tree's change, since the same suite passed later with more code. Each test's own logic, since each
  class passes alone and the stalled test changes. The locked screen alone, since the session reports the screen was
  locked through the failing runs and through the passing one.
- Not known: what starts the animations. A sample names only `NSAnimation`, never its subclass or its caller.
- Not known: why they never end. A threaded animation that waits on a display that is asleep would fit. Not confirmed.
  The runs kept no display state.
- Not known: whether a passing run also holds blocked animation threads, only fewer. No passing run was sampled.
- Not ruled out: a display that slept under the locked screen, another session's test or UI run on the machine at the
  time, and a stuck window server.
- The six samples were only in the runs' captured standard error. Nothing in the repo kept them.
- Tracing: `scripts/run-swift-tests.sh` now keeps a trip's evidence in `.build/test-hangs/hang-DATE-TIME-PID.txt`.
  `make test-package`, `test-package-select`, `test-helper-sandbox`, and `test-webkit-smoke` name that folder. It
  holds the newest ten files. The script prints the file's path, and it prints the same text to standard error.
- CI gap: `ci.yml` does not upload `.build/test-hangs`. After a CI sighting, the `package` job's log is the only copy.
  Read the same sections there, between the "has run for" line and the "aborting test process" line.
- Confirming or refuting the sleeping display, the leading suspect, at the next sighting. Read "display and session":
  - The line `Current System Capabilities are:` without the word `Graphics` says the display had no power. With 70
    threads in `-[NSAnimation _runBlocking]` in the same file, that confirms the suspect.
  - The same line with `Graphics`, beside the same 70 threads, refutes it. The animations then stall with the display
    on, and the "animation objects" section is the next lead.
  - The line `"IOConsoleLocked" = Yes`, or a line `CGSSessionScreenIsLocked is set`, says the console was locked.
    A locked console with `Graphics` present repeats what the session reported, a lock that alone does not stall.
  - Under `Listed by owning process:`, a `powerd` assertion named "Powerd - Prevent sleep while display is on" is a
    second sign of a powered display. It was there on the awake machine.
  - Unchecked: nobody has read these lines on a machine that was locked, asleep, or both. The wording above for
    those states is expected, not seen. If a sighting's lines fit neither reading, record them as they are.
- What the file shows at the next sighting, section by section:
  - "sample of test process". The soft limit line with threads in `-[NSAnimation _runBlocking]` is this entry
    again. A sample without that line is another hang, and its main thread names the wait.
  - "dispatch threads of each test process". The script reads the process's dispatch thread counts at every poll,
    5 s apart, with the test running then. A blocked count that climbs across many tests names the classes that
    leave an animation behind. A count that jumps inside one test names that test. A count that is high from the
    first line points at the process's start, not at a test.
  - "animation objects in test process". `heap` lists the classes whose names hold `Animation` or `DisplayLink`,
    with counts. About 70 objects of one `NSAnimation` subclass name what starts them. An AppKit class points at a
    control or a window the tests show. A uniterm class points at product code.
  - "display and session". It holds `pmset -g systemstate`, `pmset -g assertions`, and the console's lock keys. On
    an awake, unlocked machine they read `CPU Graphics Audio Network` and `"IOConsoleLocked" = No`. The point
    above says how to read them.
  - "load" and "processes that could contend". These give the load averages, and every `xctest`, `swift-build`,
    `xcodebuild`, UI test runner, uniterm, WebKit, and window server process with its parent, age, and CPU share.
    Another session's run shows here with its start time.
- Checked: `make test-package-select PACKAGE_TESTS=BrowserInspectorTests.DebuggerTests TEST_TIME_LIMIT=1` trips the
  limit on a real test. Its file held every section. The thread counts read 10 threads and 0 blocked, and `heap`
  listed one `CVDisplayLink` and no `NSAnimation` object in that healthy process. `make test-ci` runs the script
  against a hung fixture, and checks the kept file, the count kept, and the exit status.
- Also changed: the abort signalled the test process alone, so a hung test's helpers outlived it. The 04:57 and
  05:25 aborts each left a `driver.pl ignore-term fixture-slides` process under launchd. The script now ends every
  process that was under an aborted test process. A helper whose own parent had already exited is not found.
- Cause, found on 2026-12-26: AppKit's window open and close animation, `_NSWindowTransformAnimation`, in the heap of a
  package test process with 14 or more blocked threads. Some of these animations never end. They came from many
  `WindowKitTests` classes, on an awake VM, and that run still passed. So a passing run holds blocked animation
  threads too, only fewer.
- Fix: "Turn window animations off in the package tests". The test process turns them off for itself. Package half 1 then
  held at most 2 blocked threads at once, where it had kept 13 or more.
- Not known: why the animations never end. `spec/bugs/20261207-package-test-window-closes-block-dispatch-workers.md` stays
  open for the app, where a window that closes right after it opens can leave a thread behind.
- Status: fixed by that change, with no CI sighting to count from. It stays here, as the rule says for an entry with no N.

### `make check-resolved-directory`, bus error in the package job

- Seen: 2026-12-08, once, in CI `package` attempt 1 of #220, run 47998307401. #220's head changed only
  `UITests/PaneInspectorUITests.swift`. The same script passed on #220's previous head, on #219, and on main's push
  after #219.
- Evidence: `scripts/check-resolved-directory.sh --self-test` passed. The plain run then ended with
  `make: *** [check-resolved-directory] Bus error: 10`. So the script's own bash process died from SIGBUS. No command
  inside it reported an error.
- Suspected cause: unknown. The script runs a `perl` scan per Swift file through nested process substitution. That is
  heavy on file descriptors and forks, but nothing in it explains a SIGBUS. Not confirmed.
- Tracing: the package job now keeps every crash report written during the job, as the `package-crash-reports`
  artifact. At the next sighting, the report names the crashed process, its version, and the faulting stack. Since the
  package tests split into two jobs, `make check` runs in half 0, and its artifact is
  `package-crash-reports-shard-0-attempt-N`.
- Seen again: 2026-12-09, in CI `package` attempt 1 of #225, run 48242386219. #225 changed only a browser test and
  spec files. Again `--self-test` passed and the plain run ended with `Bus error: 10`, about 10 s in.
- Evidence from the crash reports: the artifact `package-crash-reports-attempt-1` held 18 reports, all for `/bin/bash`,
  written from 06:18:12 to 06:18:19. Every one is `EXC_BAD_ACCESS`, SIGBUS, `KERN_PROTECTION_FAILURE` inside
  `libsystem_malloc.dylib`, in `mfm_alloc` under `malloc_type_realloc` or a direct allocation from bash. macOS marks
  each one a possible pointer authentication failure. All 18 fault at the same address, `0x102e3fce0`, in a `MALLOC`
  region. The crashed processes include bash children of bash and the top-level bash that `make` started.
- What that shows: the script runs under `/bin/bash`, the system's bash 3.2, since its `#!/usr/bin/env bash` finds
  that one first on the runner. A forked child inherits its parent's heap. So the heap was already corrupt when the
  children forked, and every later fork crashed on the same block. The fault is in bash 3.2's memory handling under
  this script's load, or in the system allocator under bash 3.2. It is not in what the script checks.
- Open for the user: the fix is a design call. The script could run under a current bash in CI and locally, or it
  could drop the nested process substitution that drives bash 3.2 this hard. Both would also work together.
- Fix: "Run the scripts under a current bash, in CI and through make". The macOS setup action puts Homebrew's bash
  first on PATH, and the Makefile refuses a bash older than 4. The crash came from bash 3.2's own heap, so the fix
  removes that bash rather than the script's load. Whether a current bash holds up under the same script is what the
  clean runs show.
- Status: fixed, awaiting clean CI runs.

### `BrowserFullscreenTests.testAClickInAFrameOfAnotherOriginLeavesNoActivationForALoadEither`, WebKit's allocator ends the test process

- Seen: 2026-12-23, once, in CI `package (0)` attempt 1 of #298, run 51250525257. The test had run for about 0.1 s when
  the process printed `pas panic: deallocation did fail at 0x10b174b60: Alloc bit not set in
  pas_segregated_page_deallocate_with_page`. `xctest` then exited with signal 5, which failed the job. No assertion
  failed, and the tests after it never ran.
- Evidence: `pas` is libpas, the allocator inside WebKit. The message says that something freed a block that was not
  allocated, such as a second free. The free that panicked may not be the one at fault, so an earlier test in the
  process may have caused it. #298 changes the browser applet, but a search of its source diff
  found no unsafe pointer, no manual release, and no WebKit type. The full package suite had passed on the same head in
  the VM. The runner had macOS 26.7.3.
- Cause: unknown. The job kept three crash reports, and all three are from the stand-in process that `make test-ci`
  aborts. The step that collects them ran 3 s after the crash, likely before macOS had written this one's report.
- Tracing: the package job now waits 15 s before it collects the reports, as the UI shards do. At the next sighting,
  read the `xctest` report in the `package-crash-reports-shard-0-attempt-N` artifact, which CI keeps for 7 days. Its
  crashed thread names the caller of the failed free. A stack in WebKit alone points at WebKit. A uniterm frame, or an
  Objective-C release under one, names the object that uniterm let go twice.
- N: not counted. One sighting.
- Status: open. Seen once, in CI.

### `ControllerTrustTests.FilePolicyTests.testReadingAStoreNearTheBoundIsFast`, a wall-clock bound under load

- Seen: 2026-12-08, once, in a full local `make test-package` run under `caffeinate`, while another session ran
  `make ci` on the machine. The run had 5,995 tests and 2 failures. `FilePolicyTests.swift:308` read "5.0865 seconds
  is not less than 3.0 seconds - read 8500 approvals in 5.0865 seconds". It did not run in CI, so it adds nothing to N.
- Evidence: the class passed alone right after, in 43 tests with the other failing class. On an idle machine the read
  takes 1.11 s of CPU time and 1.11 s of wall time. The read waits on nothing, so the 5.09 s was the same work
  stretched by a busy machine.
- Cause: the test bounded wall time. A wall bound fails under load by construction.
- Changed: the bound is the same 3 s, now on the calling thread's CPU time. A busy machine does not stretch CPU time
  the way it stretches wall time. The failure message prints the CPU time, the wall time, and the load averages. A
  work counter in the reader, such as bytes scanned per entry, would pin linearity exactly. It needs a seam in the
  product, which is a design call, so none was added. The date parser test already pins per-entry setup.
- Tracing: at the next sighting, CPU time near 1 s with a long wall time and high load averages means the change did
  not apply to that failure's cause. A CPU time over 3 s means the reader itself slowed down.
- Status: fixed locally, awaiting a clean full run and clean CI runs.

### `ListConverterJobTests.testGarbageFromTheHelperIsRefusedAsMisbehavior` and `testAHelperOfAnotherVersionIsRefusedBeforeAnyListMoves`, a watchdog that outran a shell's start

- Seen: 2026-12-09, in every local run for about an hour, alone and in the full `make test-package`. The first failed
  with `failure(BrowserApplet.ListConvertEnd.helper(HelperHost.HelperEnd.unresponsive))`. The second failed with
  `XCTAssertEqual failed: (".helper(.unresponsive)") is not equal to (".helper(.versionMismatch)")`. Each took about
  33 ms. They passed on the same code an hour earlier. They did not run in CI, so they add nothing to N.
- Cause, reproduced by a script that sleeps 0.5 s before it writes: the helper in both tests is a `#!/bin/sh` script
  that starts in real time. `runLimited` ticked the job every 5 ms of real time, and its injected clock moved one
  second per tick. The first tick sends a ping, and the 2 s pong grace passes at the fourth tick, about 20 ms in. A
  shell that needs longer than that to write its first bytes was ended as unresponsive before it spoke. The job
  published no event to wait on, so the test could not tell a slow start from a hang. How slow the shell was depends on
  the machine, which is why the failure came and went with the hour.
- Fix: `ListConverterJob.onHelperEvent` is called for each event the reader delivers. `runLimited` takes
  `afterFirstEvent`, and with it no tick runs until the helper's first event arrives. The two tests use it. A helper
  that sends something is never ended by a watchdog that started before it spoke. A regression that accepted the bytes
  would still end as unresponsive on later ticks, not hang. Two new tests use the same scripts after `sleep 0.5`. Both
  ended as unresponsive before the fix, and pass now.
- Unconfirmed: `testAStoppedHelperIsEndedAsUnresponsive` and `testAHelperThatAnswersPingsPastTheTimeBoundIsEndedAtTheBound`
  also tick on real time against a real helper that must answer pings. They passed in every run, and use the compiled
  helper, which starts in about a millisecond. They were not changed. `testAHelperThatNeverReadsIsEndedWhenTheSendPassesTheBound`
  needs the ticks to run with no event, by design. The slow start was seen in a debug build only.
- Status: fixed locally. Stays under Potential until CI runs are clean.

### `BrowserStarterListTests.testTheShippedStarterListBlocksAGenericPathOnTheFirstLoad`, a compile past the first load's bound

- Seen: 2026-12-09, once in one CI attempt, in the package job of PR #232. `BrowserStarterListTests.swift:764` timed
  out waiting until the page finishes loading after 31.6 s, then line 769 failed with `("0") is not equal to ("1")`.
  The page requested nothing. It passed in full local runs.
- Cause, reproduced by shrinking the first load's 10 s bound to 0.5 s: the test loaded the page as soon as the catalog
  started. In a debug build the shipped list compiles in seconds, about 6.7 s in CI by
  `testMainQueueWorkRunsWhileTheStarterListCompiles`. A compile past the bound cancels the first load by design, so
  the page never loaded. `testTheShippedStarterListBlocksTheFirstLoadHonorsAnExceptionAndLeavesOtherContentLoadable`
  had the same race and passed in 12.4 s.
- Fix: both tests wait for the catalog to settle before the first load.
  `testAFirstLoadWaitsForTheBuiltInListToCompileAndThenBlocks` owns the wait itself. With the fix, the test passed
  under the 0.5 s bound that failed it before.
- Status: fixed locally. Stays under Potential until CI runs are clean.

### `BrowserRemoteTests.testNavigateReloadBackAndForwardMoveTheControllersTab`, a read during the reload

- Seen: 2026-12-09, once in one CI attempt, in the package job of PR #232. `BrowserRemoteTests.swift:682` failed with
  `("Optional(AppletKit.JSONValue.string("127.0.0.1"))") is not equal to ("Optional(AppletKit.JSONValue.string("B"))")`
  after 3.7 s.
- Cause, traced and not reproduced: the test read the tab as soon as the server saw the reload's request. A reloaded
  document has no title until its head parses, and the read's title falls back to the address's host meanwhile.
- Fix: the test waits for the reload to show `B` and stop loading before it reads. The order could not be forced in a
  test, so this pins the fix and not the failure.
- Status: fixed locally. Stays under Potential until CI runs are clean.

### `ImageViewerAppletTests.HelperClientTests.testThePeakFootprintOfALargeDecodeStaysNearTheImage`, a wait that ran out

- Seen: 2026-12-08, once, in the same full local run as the entry above. `HelperClientTests.swift:608` failed with a
  bare `XCTAssertTrue failed` after 26.8 s. Line 608 is the wait for the decoded image, not the footprint bound. The
  20 s wait ran out. It did not run in CI, so it adds nothing to N.
- Evidence: the class passed alone right after. The assertion printed nothing, so the helper's state at the time is
  unknown.
- Suspected cause, not confirmed: the same as `HelperClientTests.testAClientOpensAndDecodesThroughARealHelper`. A
  loaded machine can leave the helper's pong late. The harness then ends the helper as unresponsive, and the decode
  never answers. A 3000 by 2000 decode under a concurrent `make ci` may also run past 20 s. Neither is checked.
- Changed: both waits in the test print the helper's events and whether it still runs, as the open test's waits do.
  The footprint assertion prints the peak, the image size, and the bound.
- Tracing: at the next sighting, an unresponsive end among the events confirms the pong lead. A running helper with no
  `.image` event means the decode was slow. A refusal or other end names its own cause.
- Status: unresolved.

### `ImageZoomTests.testZoomingAnAnimationPastTheBitmapBudgetIsRefusedAndRevertsToFit`, 8 KB over the budget it expects

- Seen: 2026-12-20, once, in a full `make test-package` run in the UI test VM. `ImageZoomTests.swift:388` failed: the lease
  held 4328192 bytes, and the backdrop and the fit frames came to 4320000. The gap is 8192 bytes. Again on 2026-12-22,
  once, in a full package run in the VM. `ImageZoomTests.swift:405` failed with the same two totals, and the message
  ended with `prefetched=n.png:8192` and `gap=0`.
- Evidence: on 2026-12-20 the waits before it passed, so the animation played at fit again. The test passed in the full
  run before it and in the two after it. The branch's change did not touch the image viewer. On 2026-12-22 the tree's
  change did not touch it either, and `ImageZoomTests` alone then passed 29 of 29.
- Cause: confirmed. The neighbor `n.png` is a 64 by 32 PNG, and its fit decode is 64 × 32 × 4 = 8192 bytes. It sat
  in the same folder as `loop.gif` for the second pane, so it was the animated pane's next image. The revert to fit
  starts a prefetch of it, and a prefetch is charged to the pane's lease. The prefetch takes the helper's idle slot
  only, and a frame request replaces one that waits. So it landed before the assertion only when a gap between frame
  decodes let it. The product is right to charge it, and the test's expected total left it out. With the animation
  stopped and the prefetch asked for, the old fixture failed with 5768192 held against 5760000 and the same
  `prefetched=n.png:8192 gap=0`.
- Changed: `n.png` sits in a folder of its own, so the animated pane has no neighbor to prefetch, and the test asserts
  that its listing holds one image. The expected total is unchanged. The test passed with the same prefetch asked for.
- Tracing: the assertion's message ends with `leaseCharges`. It names the lease's `held` total, the backdrop and each
  frame with the bytes it was charged, the cache's `previous` and `prefetched` images with theirs, and the `gap` the
  lease holds beyond them. A frame of 8192 bytes, or a second backdrop, names another charge. A `gap` of 8192 means
  bytes the pane charged and no longer tracks, a leak in the giveBack path.
- N: none. No CI attempt has failed this way.
- Status: fixed in the test. Seen twice, locally.

### `FileReplacementTests.testTwoSavesToOnePathEachReportTheirOwnResult`, a replace that found the file gone while other replaces ran

- Seen: 2026-12-22, once, in a full `make test-package` run in the UI test VM on macOS 26.6.2 (25G83).
  `FileReplacementTests` failed at round 6 with Cocoa error 260, no such file, on `race-6.png`. It ran in a full local
  run, not in a shard job.
- Evidence: three reruns of the class alone passed, which proves nothing about a race. The change under test touched
  no file-replacement code. An earlier commit of the same day did, and it did not cause this: the lines from the
  existence check through the replace are unchanged. The error carried `NSFileOriginalItemLocationKey` and `NSFileNewItemLocationKey`, which only
  `replaceItemAt` sets.
- Cause: known, in the product. Overlapping `replaceItemAt` calls on one destination leave the path absent for a
  moment on that macOS, and a further call that reads it then fails. A scratch program that races the same calls in the
  VM failed 5 rounds in 120,000 with 8 writers, and none with 2 or 3. The test runs 8 writers a round, so it fails
  about once in 600 runs on an idle VM. `ScreenshotSaveTests.testTwoSavesToOnePathEachReportTheirOwnResult` drives
  the same code with two saves, which did not fail in the scratch runs.
- Changed: "Ask again when a file changes while a save waits for an answer" made writes of one process to one file
  take turns, and the test now saves to a new path, which never calls `replaceItemAt`. The turns could still be missed,
  since the lock's key could take the staged file's name during a replace. The key now comes from the URL itself. See
  `spec/bugs/20261222-three-saves-to-one-path-at-once-can-fail-one-of-them.md`.
  `TargetLocksTests.testAFileBeingReplacedKeepsOneKey` covers the key.
- N: none. No CI attempt has failed this way.
- Status: fixed. Seen once, locally. No CI failure, so it has no N and stays under Potential.

### `ImageZoomTests`, a wait for sharp zoomed frames that never held

- Seen: 2026-12-07, twice, both in full local `make test-package` runs under `caffeinate`, while other sessions ran
  UI tests and builds on the machine. At 23:16, `testAZoomedFrameInAnHDRSpaceIsChargedAtHalfFloatSize` failed at
  `ImageZoomTests.swift:614`, the `framesAreSharp` wait, and again at line 628 with a held size of 1,440,128 where
  7,200,128 was expected. At 23:33, `testAFrameForAnOldLevelArrivingLateIsNeitherShownNorKept` failed at line 587, the
  same wait, then at line 589 with an `XCTUnwrap` of a nil `zoomLevel`. Both ran about 21 to 24 s, so the 20 s wait
  ran out. Neither ran in CI, so neither adds to N.
- Evidence: the next full run passed, and `ImageZoomTests` alone passes. The changes in the tree touched no image
  viewer code.
- Suspected cause, not confirmed: `framesAreSharp` asks for a window of three zoomed frames held at once while the
  animation plays. A playing animation drops each frame it leaves. When a 1200 pixel decode takes longer than the
  60 ms frame delay, each frame is shown as it arrives and the window never fills. This fits the first sighting.
  It does not explain the second, where `zoomLevel` was nil. A nil level means the zoom was refused or reverted to
  fit, which needs a warning, a failed frame, or a helper end that the failure did not print.
- Changed: the two tests stop the animation before they zoom, and wait for the window at the zoom's level through
  `zoomedWindowIsHeld`. Neither test is about playback, and a stopped animation holds the window it fills. Every wait
  for sharp frames in the file now prints `zoomTrace` on failure. It shows the zoom level, the phase, whether the
  animation plays, the current frame, the frames held with their levels, the requests out, the fit state, and the
  warnings the pane posted.
- Tracing: read the `zoomTrace` text in the failing assertion. A nil `zoomLevel` with a "zoom limit was reached"
  warning means a zoom was refused, and the warning's wording names the limit. A nil `zoomLevel` with no warning means
  something else reverted it. A non-nil level with `animating=true` and fewer than three frames at that level in
  `frames` means a slow decode starved the window. That would also mean the two changed tests are not the only ones
  exposed, since the other waits still poll a playing animation.
- Status: unresolved. The first mode has a suspected cause and a change. The second mode has neither.

### `ScriptReplTests.testEndingAReplHelperSignalsItByItsToken`, exit 74 after a signal that succeeded

- Seen: 2026-12-07, once, in CI `package` attempt 1 of #212, run 47779690985. It was the one failure among 5,709
  package tests. #212 changes `ScriptHost` for group adoption, but not the REPL channel or the reaper.
- Evidence: `ScriptReplTests.swift:788` read exit status 74 where `SIGKILL`, 9, was expected. The test took 0.074 s.
  The guarded kill reported `.byToken`, so the signal call succeeded. 74 is the helper's `connectionLost` code.
- Checked: the test passed 20 of 20 runs alone on #212's head, run one after another on an idle machine.
- Suspected cause: the helper exited on a lost connection before the kill. A signal to a process that has exited but
  not been reaped still succeeds, which fits `.byToken` with exit 74. `terminate` sends the kill before it closes
  the connection, so the close alone should not let the helper exit first. What could drop the connection earlier is
  unknown. Not confirmed.
- Tracing: the status failure now prints the channel's events from before the kill and after it. At the next sighting,
  an `.ended` among the events before the kill means the connection was lost first. No `.ended` there means the
  helper exited between the close and the kill.
- Seen again: 2026-12-18, once in one CI attempt, in `package (1)` of PR #260, run 50225974692. It did not run first in
  its job. The test took 0.079 s and read 74 again, with `.byToken`. The events before the kill held only `.attached`.
  After it they held `.terminated(.stoppedByUser)` and `.ended`. #260 does not touch the REPL channel or the reaper.
- What the sighting rules out: the reaper kills only when the helper's identity reads running, and that read is false
  for a zombie. So the helper had not finished exiting when the kill went out. Nor had the app seen its connection
  end. The earlier tracing's reading of "no `.ended`" assumed the app's events keep pace with the helper. They reach
  the channel on the main actor, so a lost connection the helper saw first may not show yet. The helper's own reads
  retry `EINTR`, so the `SIGCONT` that `terminate` sends to the group just before the kill does not end a read.
- Suspected cause: the helper was already inside `_exit(74)` when the kill arrived. A signal to a process that is
  exiting succeeds and changes nothing. What ended its connection first is still unknown. Not confirmed.
- Tracing added: the failure now also prints the helper's liveness just before the kill, and its standard error. The
  helper writes `uniterm: <reason>` there before it exits with 74, so the next sighting names the path that ended it.
  The REPL's quit text, "uniterm quit, or closed this REPL's connection", means its socket read ended.
- Status: unresolved.

### `PlaceholderPaneReviewUITests.testPlaceholdersBesideAShellForReview`, keys reached the shell

- Seen: 2026-12-07, once, in CI `app (1)` attempt 1 of #209, run 47766686015. #209 changes only the browser applet's
  controller commands, which this test never reaches. The test did not run first in its shard. The shard's selection
  was `InputRecordingProofTest LaunchServicesOpenUITests LauncherUITests LayoutUITests MapViewerUITests MarkerUITests
  MenuBarUITests MessageHistoryUITests OpenPanelUITests PaneControlUITests PaneTreeUITests PendingRequestsUITests
  PlaceholderPaneReviewUITests PresentationUITests QuestionsUITests`.
- Evidence: `PlaceholderPaneReviewUITests.swift:56` failed with "keys typed into the placeholder reached the shell".
  That is the first check, after `left.click()` and typing `abc`. The test stops at its first failure, so the focus
  check after it never ran.
- Evidence: the kept log shows the click's `leftMouseDown` taken with the terminal as first responder, and the focus
  mark following the responder to pane 1 at once. The `keyDown` records for key codes 0, 11, and 8, which are a, b, and
  c, all name `PlaceholderView#placeholder-pane` as the first responder in the key window. So uniterm routed every key
  to the placeholder.
- Checked: `PlaceholderView` has no `keyDown`, and nothing in the window or applet layers overrides `keyDown` or adds
  a key event monitor that reaches a terminal. An unhandled key there ends at the window with a beep.
- Seen again: 2026-12-18, in CI `app (1)` of PR #263, run 50269480384. PR #263 changes no code this test reaches.
  `PlaceholderPaneReviewUITests.swift:92` failed for the click on the placeholder's center, which types `def`.
- Cause, confirmed by the tracing: the shell's text before the click already held `def`, in the runner's hostname
  `...-fa0a4920-91b9-475f-9207-574a3def3570-...`, which the prompt shows. The text after the keys was the same. A
  runner's hostname holds random hex, so `abc` and `def` turn up in it by chance. The first sighting fits the same
  cause.
- Reproduced: the test now echoes `abcdefghijkl` in the shell before any key goes to a placeholder, so every key
  string is in the shell's text first. The old checks failed on that every run.
- Fix 2026-12-18: each check compares how often the keys appear in the shell's text before and after, in place of
  asking whether the text holds them. The test passed locally with the keys planted.
- No N is counted. The planted keys reproduce the cause on every run, which is stronger evidence than a streak of
  clean CI runs.
- Status: fixed. Stays under Potential until CI runs are clean.

### `ImageViewerAppletTests.HelperSandboxTests.testEverySampleableReportedTypeDecodesOrNamesItsFormat`, HEIF encode hung

- Seen: 2026-12-07, once, in CI `package` attempt 1 of #209, run 47766686015, under `make test-helper-sandbox`. #209
  changes only the browser applet's controller commands, which this test never reaches.
- Evidence: the test ran past the 120 s limit, and `run-swift-tests.sh` sampled it. The main thread sat for the whole
  sample in `CGImageDestinationFinalize` at `HelperSandboxTests.swift:120`. ImageIO's HEIF writer called CMPhoto, which
  released a VideoToolbox session. That release ended in `VTParavirtualizationGuestSendMessageWithIOSurfacesToHostAsync`,
  blocked in `mach_msg2_trap` on an IOKit call to the VM host. The job log also printed `IOServiceMatchingfailed for:
  AppleM2ScalerParavirtDriver` as the test started. The helper's reader thread was idle in `FramedSocket.readOnce`.
- Cause: the test encodes its own sample of every reported type with the system encoders at run time. On the CI
  runner, which is a VM, the HEIF encoder goes through VideoToolbox's paravirtualized path to the host, and that call
  never returned. The hang is in making the fixture, before uniterm's helper sees anything.
- Status: cause known. The fix needs a choice of how the test gets samples for encoders the VM hands to its host.
- Fix: "Commit the image helper test's samples instead of encoding them". The test reads 18 committed samples, one per
  encodable image type, and runs no system encoder. Awaiting clean CI runs.

### `QuestionsUITests.testEscapePressesCancel`, a system panel took the keyboard

- Seen: 2026-12-07, once, in CI `app (1)` attempt 1 of #211, run 47774360741. #211 changes only the image helper
  test's samples, which this test never reaches. The test did not run first in its shard. It ran right after
  `testEscapeClosesTheFilePanelBeforeItCancels`, in the same shard selection as the `PlaceholderPaneReviewUITests`
  entry.
- Evidence: `QuestionsUITests.swift:462` read a nil outcome where "cancelled" was expected, after the 15 s wait.
- Evidence: the kept log shows a window of class `SPRoundedWindow`, from `SafariPlatformSupport.framework`, becoming
  key in uniterm at 08:19:19.152, at level 101 with frame `{{505, -130}, {312, 237}}`. The test found the name field at
  08:19:19.64 and sent Escape at 08:19:19.73. uniterm logged no input record for that Escape.
- Evidence: the same panel class became key in uniterm 8 other times in that shard and 7 times in #209's shard, during
  passing tests. #211's other sightings all sat at `{{582, 363}, {312, 237}}`. #209's sat at four places, two of them
  at `{{505, -130}}` as here. So the panel at that place does not always fail a test.
- Suspected cause: a system panel, perhaps an AutoFill suggestion for the name field, took the keyboard as the form
  opened. The Escape went to it or was dropped, so the form never cancelled. Not confirmed. What shows the panel, why
  it takes key, and why it failed only this test are unknown.
- Next sighting: in the shard's kept log, look for a `window_became_key ... class=SPRoundedWindow` line just before
  the failing test's key, and for the key's own input record.
- Likely cause, found 2026-12-19: the panel is macOS's AutoFill panel for one-time codes. The entry for
  `CommandPaletteUITests.testClearScreenFromABrowserClearsTheOutlinedTerminal`
  holds the evidence and the fix. This sighting matches it, but was not traced to the same stack.
- Status: likely fixed, awaiting clean CI runs.

### `NetworkControlTests.testARegexRuleAndARemovedRule`

- Seen: 2026-12-05, once, in CI `package` of #188, run 47536122223. #188 changes no inspector code.
- Evidence: `NetworkControlTests.swift:371` and `372`. The fetch after `removeRule` never settled, and a third
  interception arrived, so the removed rule still held that request.
- Cause found: `removeRule` returns at once and sends the removal through the control's queue. No notice marks when it
  lands, and the test fetched right away. On a slow runner the fetch reached WebKit first. The scripting guide makes
  no promise about when a removal applies, so the product keeps its contract.
- Fix: "Wait for a removed intercept rule to land before the fetch it should not hold". The control's queue runs one
  operation at a time, each after the one before it answered. The test adds a rule that matches nothing after the
  removal and waits for its `ruleReady`. The race could not be forced locally, so the test pins the fix.
- Open for the user: a program that removes a rule has no event that says the removal applied. The guide could name
  that gap, or the control could post a notice for it.
- Status: fixed in #188. It moves to Fixed once its clean CI runs count.

### `ExecPaneUITests.testADriverCapturesTheFullPageOfABrowserTabItsLayoutOpenedAndReadsThePNG`

- Seen: 2026-12-05, once, in CI `app (0)` of #188, run 47536122223, the test's first CI run. #188 adds the capture.
- Evidence: `ExecPaneUITests.swift:598`, "a full-page image should be taller than the window: Optional(546)". The kept
  history shows the capture answered on its first try, with no `no-content` retry, as a 493 by 546 PNG of 6090 bytes
  at scale 1.
- Cause found: the capture runs when the user allows it. The test allowed the page's navigation and then the capture
  less than two seconds later, while `tall.html` still loaded. The tab then showed a blank document one viewport tall,
  which counts as content, so the driver had no reason to retry. Locally the page loads first.
- Fix: "Allow the driver's capture only once the tall page shows". The test waits for the page's text before it
  allows the capture. A local run could not reproduce the race, since the fixture server cannot delay a page, so the
  test pins the fix, not the bug.
- Status: fixed in #188. It moves to Fixed once its clean CI runs count.

### `ExecDriverReadTests.testASecondRequestIsRefusedWhileTheFirstWaitsAndAfterItIsAllowed`

- Seen: 2026-12-07, once, in a local five-module `make test-package-select` run (WindowKitTests, AppletKitTests,
  TerminalAppletTests, BrowserAppletTests, MapViewerAppletTests). The test passed alone, and in a full WindowKitTests
  run. A second run of the same selection did not repeat it.
- Evidence: `ExecDriverReadTests.swift:237`, the panel's row count was 0 where the test expected 1, and the next two
  lines found no row.
- Cause found: a missing completion signal in the test. A request holds the run's one request from the moment it is
  sent, and resolves its directories' links off the main thread before its row reaches the panel. A second request in
  that window is refused as "already waits", right, and the panel has no row yet. The test counted rows as soon as the
  refusal appeared. On a loaded machine the links took longer than the refusal. The product keeps its contract.
- Fix: the test waits for the first request's row before it counts. A new test sends two requests in one turn, which
  forces the refusal before the row, and shows the count is 0 then and 1 after the row appears.
- Status: fixed locally. It moves to Fixed once its clean CI runs count. It has no N, since no CI failure was seen.

### `MapAsideLoadTests.testASecondChoiceMakesTheEarlierAnswerDoNothing`

- Seen: 2026-12-05, once, in CI `package` of #185, run 47519570193. #185 changes no map code. The test ran past the
  120 s limit, and the runner aborted it.
- Cause found: the test waited for each file question with 200 `Task.yield()` turns, not a signal. A question comes
  after its file's read, and on a loaded runner the read took longer than the turns. No question was pending, nothing
  answered it, and the test then awaited a load that waited on that question forever. With the bound cut to one turn,
  the test fails and hangs locally the same way.
- Fix: "Wait for the map test's questions on the host's signal, not a count of turns". The test awaits the recording
  host's `questions` stream, as the terminal tests do.
- Status: fixed in #185. It moves to Fixed once its clean CI runs count.

### `WindowsUITests.testPopOutPaneMovesTheLiveShellToAWindowOfItsOwn`

- Seen: 2026-12-05, twice, in CI `app (2)` of #185, runs 47514724128 and 47517552639, the first two CI runs of the
  test. #185 adds Pop Out.
- Evidence: `WindowsUITests.swift`, "the moved shell lost its screen". The second run attached the moved terminal's
  text and a screenshot. The shell had survived, and its command line still showed, but the `before:retained:` output
  line under it was gone.
- Cause found: CI's zsh prompt is the runner's long `user@host ~ %`, so the command wrapped over several rows in the
  half-width pane. The move widens the terminal, and the reflow puts the command on fewer rows. zsh redraws its prompt
  after a resize by moving up the rows the prompt took at the old width and clearing below, which erased the output.
  The local prompt is a short `% `, so nothing wrapped. With CI's prompt in the test's `.zshrc`, it failed locally the
  same way.
- Fix: "Give the pop-out test a short prompt so the resize redraw keeps its output". The test writes the fixture
  `.zshrc` with `PROMPT='%% '`, as other UI tests that read shell output do.
- Status: fixed in #185. It moves to Fixed once its clean CI runs count.

### `PresentationUITests.testThePresenterExampleStepsADeckAndStopsFromThePalette`, the arrow step

- Seen: 2026-12-05, twice, locally. Once in an experiment that held the first slide's show for 3 s, before the focus
  mark fix. Once in a scoped `make test-app-select` run after the fix, while another app kept taking the foreground.
- Evidence: `PresentationUITests.swift:285`, "presenter-slide-2-right-arrow-no-click: the slide did not turn red". In
  the second run uniterm was frontmost when it failed. Google Chrome took the foreground 3 s later.
- Checked: the class passed 3 of 3 in the next run on the same tree, with the screen left alone.
- Suspected cause: not traced. The step sends an arrow key with no click, so a key that lands outside the slide fails
  it the same way.
- Status: unresolved.

### `SlideImageTests.testEveryImageThatCannotBeShownLooksLikeAMissingOne`

- Seen: 2026-12-05, once, in CI `package` of #180, run 47499962075. #180 adds tracing and the presenter example, and
  no change to how a slide shows an image.
- Evidence: `SlideImageTests.swift:294`, `../escape/secret.png` and `bad.png` showed a 52 by 47 box where the missing
  image showed 55 by 50. The other unshowable images matched. Both had no `src` when measured, since that check passed.
  The test took 0.46 s.
- Checked: it passed 16 of 16 in its class locally. Two causes were ruled out locally:
  - Removing `src` in the viewer's error handler updates the box at once. A box measured inside the error event, right
    after the handler, matched a refused image.
  - A failed image's `complete` did not turn true before its `error` event fired, so the test's wait does not skip it.
- Tracing: "Print each image's layout when a slide's alt-text box differs". The failure prints both images' `complete`,
  alt text, display, font, line height, border, padding, CSS size, and the slide's class and style. A different font
  size points at the slide's fit. A different border or display points at the broken-image rendering.
- Seen again: 2026-12-05, once, in CI `package` of #189, run 47543130177. #189 changes the Controllers window and bug
  files only.
- Evidence: `SlideImageTests.swift:309`. Here `missing.png`, the first image, was the odd one at 55 by 50, and all
  five other unshowable images were 54 by 50. The trace shows every other property equal: `complete`, alt text,
  display, font size 34.556843 px, line height, border, padding, and the slide's scale 0.75625.
- Lead, unproven: a broken image's alt-text box may be sized when its load fails and not again. The slide's fit sets
  a fractional font size, so an image that failed before the fit settled keeps a box from another size or rounding.
  The two sightings differ in which images are odd, which fits a race between the failures and the fit. A probe that
  changes a slide's font size after an image fails, then measures it, settles the lead. If it holds, the fix is a
  product change to how a failed image is measured, which is a design call.
- Seen earlier, found on 2026-12-05 in the kept CI logs: 2026-12-04, once, in CI `package` attempt 1 of #174, run
  47420097000. `SlideImageTests.swift:294`, `../escape/secret.png` at 51 by 47 and `bad.png` at 52 by 47, against 55
  by 50. That makes three CI sightings. In two of them the odd images were the same pair.
- Cause found, 2026-12-05: the lead holds. A temporary probe showed a slide with two unshowable images, then set
  `--um-slide-size` by hand to 20, 60, and 34.56 px. Both boxes stayed 64 by 59, the size from the 46.8 px they
  settled at, also 50 ms later. A new `img` with no source measured 49 by 44 at 34.56 px. Setting `alt` again changed
  nothing. Hiding an image, laying the page out, and showing it again measured it afresh, at 49 by 44. So WebKit
  sizes an alt-text box once for each renderer.
- How that fails the test: each image's failure schedules a fit for the next turn. On a slow runner the failures
  span turns, a fit runs between them, and the later boxes are measured at another type size. Locally every failure
  lands in one turn.
- This is a product bug, not only a test race. A pane resize refits the type and leaves every alt-text box at its old
  size. See `spec/bugs/20261205-slide-alt-text-box-keeps-an-old-type-size.md`, which lists the options.
- Fix: "Measure a slide's alt-text boxes again at each type size the fit tries". The fit builds each alt-text
  image's renderer again whenever it sets a size, so every box follows the type. The new
  `testAnAltTextBoxFollowsTheTypeThroughARefit` forces a fit between two images and failed before the fix, with
  boxes of 56 and 35 points at one type size. The CI order itself, failures that span turns, was not forced.
- Status: fixed, awaiting clean CI runs. It was seen 3 times in CI.

### `PresentationUITests` slide pane never takes the keyboard

- Seen: 2026-12-05, in CI `app (1)` attempt 1 of #180, run 47477742559, which lands UTERM-025's presenter example.
  `testThePresenterExampleStepsADeckAndStopsFromThePalette` and
  `testRevokeAllControllersEndsAPresenterWhoseSlidePaneIsClosed` both failed, neither first in its shard.
- Evidence: each failed at `UnitermUITestCase.swift:628`, inside `focusReport`, with "Failed to get matching snapshot".
  The report read the label of a focused element that did not exist. That failure hid the wait the report served.
  The timing fits "the slide pane never took the keyboard": the Pending Requests panel closed at about 7.4 s, and the
  test failed at about 31.7 s, past that wait's 20 s.
- Evidence: in the palette test, the kept log shows the review panel's window resign key and the main window become key
  again at 04:42:45.966. No other window took the key after that. So the window was key, and nothing in it had keyboard
  focus. The slide pane never became first responder.
- Tracing: "Read the focused element's label only when one exists", in #182. The next sighting reports the wait's own
  message and who held the keyboard, instead of failing in the report.
- Seen again: 2026-12-05, in the rerun of the same job, attempt 2 of run 47477742559. The same two tests failed the
  same way, so on CI this fails every time, not now and then. The tracing fix was added to #180 so its next run names
  the wait that fails.
- Seen again: 2026-12-05, on #180's head with the tracing fix. Both tests failed at `PresentationUITests.swift:249`:
  "the slide pane never took the keyboard. The app is in the foreground. The frontmost app is uniterm. In the app,
  nothing has keyboard focus." So the wait that fails is the slide pane's focus, and no other app took the keyboard.
- Lead, unproven: the layout publishes the new pane and calls the pane area's `focus`, which marks the pane focused
  and asks its applet to take the keyboard. On CI, the review panel had just closed, and the main window became key
  again after it. A focus that ran before the window was key again would leave nothing focused. That timing is not
  checked.
- Seen again: 2026-12-05, in `app (1)` of #180, run 47485825289. The same two tests failed the same way. The kept
  log shows the order: the review's Allow click at 06:14:23.7, WebKit's web content process born at 24.495, the
  panel resigning key at 24.516, and the main window key again at 24.519. So the layout focused the slide pane while
  the panel was key, and the slide could only show after the main window was key again. No input event reached the
  app after that, so the kept log names no first responder.
- Checked, lead refuted locally: both tests pass locally, alone and with the rest of the class. A temporary build
  held the first slide's show for 3 s, which forced CI's order: focus while the panel was key, the main window key
  again, then the show. The slide still took the keyboard. The terminal held it the whole time, so the text viewer's
  deferred focus found the responder it waited on. Becoming key moved no responder.
- Tracing: "Log each step that moves the keyboard between panes". Each focus request, each move of the focus mark,
  and the text viewer's deferred focus decision log the window's key state and first responder, in the
  `dev.uniterm.app` `focus` category. The kept log now collects that category. At the next sighting, read the
  `[dev.uniterm.app:focus]` lines of the failing test in the shard's kept log. They show which responder the slide
  waited on, which one held the keyboard when the slide showed, and whether the page was refused the keyboard.
- Seen again: 2026-12-05, in CI `app (1)` of #180, run 47499962075, with the focus trace. Both tests failed the same
  way. In the revoke test, pane 4 asked for the keyboard at 09:01:05.672 while the review panel was key, so the
  terminal kept it. At 09:01:06.139 the focus mark followed that responder back to pane 1. At 09:01:08.257 the Markdown
  page took the keyboard, with the window key. No line shows the mark following it to pane 4.
- Cause: the focus mark followed the first responder only from `NSWindow.didUpdateNotification`, which the window
  posts after an event. The slide takes the keyboard when its page loads, with no event after it, so the mark stayed
  on the terminal while keys went to the slide. The test waits for the slide pane's mark. Locally a later event moved
  the mark, which hid the bug. "Nothing has keyboard focus" in the report means only that no element inside the web
  view reported focus.
- Fix: "Move the focus mark with the keyboard when no event follows". The mark also follows each change of the
  window's first responder, observed by key-value observing.
- Regression and fix: on its first CI run the observer followed a responder AppKit picked on its own while a restored
  window was not yet key. The window then gave that pane the keyboard instead of the restored one.
  `PlaceholderPaneReviewUITests` lost its expected failure, and `ImageViewerUITests.testClosingAnAnimatingViewerNeverAsks`
  never saw the viewer's status. "Follow the focus mark only in a key window" guards both ways the mark follows.
  `FocusMarkTests` pins that guard in a window that is not key. The presenter tests prove the key-window case in the
  app, since a test window never becomes key.
- Status: fixed, awaiting clean CI runs.

### `BrowserInputTests.testASynthesizedClickOnADownloadLinkNeverCountsTowardTheQuestion`

- Seen: 2026-12-05, once, in CI `package` attempt 1 of #182, run 47480789131. #182 changes only a UI test helper,
  which no package test reaches.
- Evidence: `BrowserInputTests.swift:616`, the download hold counted 1 start where 0 was expected. So one of the five
  synthesized clicks on the `download` link was taken as the page's own. The test took 7.0 s on CI. Locally it takes
  0.2 s.
- Checked: a link decision counts as the user's only when it finds a mouse-up noted at most `LinkGesture.bound`, 1 s,
  before it. The tab notes the mouse-up before WebKit sees the event. The decision comes back from the web content
  process, so a loaded runner can make it late. The test runs on the wall clock. The test page has no other link a
  decision could spend the note on. Its class of 16 tests passed once locally after the tracing change.
- Lead, unproven: a late decision on a loaded runner. Another link decision spending the click's note would fail the
  same way.
- Tracing: "Name what each link decision found of a mouse-up". The tab keeps its last eight link decisions, each with
  the file it named and its verdict: `noNote`, `onTime(age)`, or `late(age)`. The assertion prints them. A `late`
  verdict on `file.txt` confirms the lead, and its age says how late. A `noNote` verdict points at a note another
  decision spent, and the decisions before it name that one.
- If the lead holds, a real user on a loaded machine meets it too. Their click is counted as the page's, and enough of
  them bring the question. The fix is then a design call on the gate's bound, not a test change.
- Status: unresolved.

### `InspectorHandoffTests.testUserOpeningInspectorStopsAdmissionBeforeCleanupAndLateRepliesCannotReviveIt`

- Seen: 2026-12-05, once, in CI `package` attempt 2 of #182, run 47480789131. #182 changes only a UI-test helper, which
  no package test runs.
- Evidence: `InspectorHandoffTests.swift:56`, the cleanup ended `.failed`, not `.confirmed`. Line 77 then counted 2
  `inactive` rejections where 1 was expected, and line 80 found the connection ended as cleanup-failed. The test took
  8.4 s. Locally it takes 1.7 s.
- Checked: locally the cleanup's `release` and `dispose` take about 2 ms after the user's inspector opens, against a
  3-second limit. The extra `inactive` rejection fits the page's 600 ms busy reply reaching the host before `release`
  ran, so the frontend answered late. That points to the cleanup's time limit or to a delivery that threw. The log
  cannot tell the two apart, since a thrown delivery and a timeout both read as `.failed`.
- Tracing: "Name why an inspector cleanup failed". The connection records the reason, and every assertion on a
  confirmed cleanup prints it. The next sighting shows one of "no answer within 3.0 seconds", "dispose threw ...",
  "releasing request N threw ...", or the bridge's own answer to `dispose`.
- Status: unresolved.

### `PlaceIdentitiesTests.testAPlaceKeepsOneIdentityAndNoIdentityHoldsANumber`

- Seen: 2026-12-04, once in CI `package` of #165, run 47354977274, after #165 was rebased onto the revoke test fix.
  `PlaceIdentitiesTests.swift:32` failed on the tab identity `t:95abd86aacc79f6bda47e66c74242861`.
- Cause: an identity is a letter, a colon, and 32 random hex digits. The test checks that no identity contains "4242",
  the pane's number, and this draw held it by chance. The three identities give 87 places for it to start, so a
  system draw fails about 1 run in 750. The product was right.
- Fix: "Give the place identity test fixed draws". The test draws from a counter that never spells "4242". The class
  passed 4 of 4 locally.
- Status: fixed, awaiting clean CI runs.

### `DeclaredFileRunTests.testBothChoicesGrantTheFolderForTheRunAndTheRevokeEndsIt`

- Seen: 2026-12-04, once in CI `package` of #165, a batch that streams a declared script's bytes. Both passes of
  the loop failed "the revoked run kept running", about 30 s apart. The test took 62.974 s. Not the first test in its
  job.
- Evidence: the test passed in 60.527 s on #164's CI and in 60.275 s locally. Each pass of its loop waited out the
  fixture's 30-second sleep.
- Cause: a revoke refuses a run's calls and ends its grant. It never signals the process, and UTERM-032 promises no
  more. The fixture makes no call after it prints, so it ran until its sleep ended. The wait for the process to exit
  had the same 30-second bound, so the test raced the fixture's sleep. The product was right.
- Fix: "End the revoked run in the input folder revoke test". The test sends SIGTERM after the revoke checks, then
  checks the run's end does not restore the grant. It passed in 0.221 s locally, and its class passed 37 of 37.
- Status: fixed, awaiting clean CI runs.

### `TerminalSessionIntegrationTests.testEachMemberOfTheSessionsTreeTakesTheSignalPathTheTeardownExpects`

- Seen: 2026-12-04, once, in CI `package` attempt 1 of #162, run 47302464553. #162 adds the inspector bridge and does
  not touch the terminal.
- Evidence: `TerminalSessionIntegrationTests.swift:965`, "no sleep under the shell": the tree held 2 members, not more
  than 2. The test waits until the session reports that it runs something, then records the process tree under
  `login`. The session reported it before `sleep` showed up in the tree.
- Checked: it passed 8 of 8 alone locally on #162's head, and in the local `make ci-package` run before the push.
- Suspected cause: not traced. The busy signal may come from the shell's fork, before the child is listed under it.
- Cause: the busy flag rises before the shell forks, so the wait could end before `sleep` joined the tree.
- Checked: with the shell counting to 200,000 before `sleep 1000`, the old wait failed every time with "(2) is not
  greater than (2)".
- Fix: "Wait for sleep in the process tree, not for the busy flag" waits until a member of the tree runs `sleep`. It
  does the same in the two close tests, and drops their 300 ms sleeps.
- Status: fixed, awaiting clean CI runs.

### `DataAsideLoadTests.testAFailedSendBeforeAnyTableEndedSwapsBackToTheTableStillLoading`

- Seen: 2026-12-04, once, in CI `package` attempt 1 of #162, run 47302464553, in the same run as the terminal entry
  above. #162 does not touch the data viewer.
- Evidence: `DataAsideLoadTests.swift:678`, the session still loading read "idle", not "loading", after the bad send
  failed and before the test released its gate.
- Checked: it passed 8 of 8 alone locally on #162's head, and in the local `make ci-package` run before the push.
- Cause: the first table starts loading only once its source resolves off the main actor. Until then the session is
  idle, so a send that failed first found no table loading. A probe read "idle" right after the source was replaced.
- Fix: "Wait for the first table to start loading before the failed send".
- Status: fixed, awaiting clean CI runs.

### `BrowserInspectorTests.DebuggerTests`, two tests

- Seen: 2026-12-01, once each, in local full `make test-package` runs during the `/work-queue` run that built
  UTERM-032 and UTERM-024. Neither change touches the browser or its inspector.
- Evidence: `testAPagesOwnDebuggerStatementNeverPausesItWhileAControllerDebugs` failed with `InvalidTransition`
  during UTERM-032 M1.
- Evidence: `testAWorkerThatPausesInALoopIsResumedAndLeaksNoCallback` failed at `DebuggerTests.swift:614` with
  "worker pauses were not counted: foreignPauses(count: 1)" during UTERM-024 M2.
- Checked: each passed alone, and the next full run passed. A passing rerun proves nothing.
- Seen again: 2026-12-02, once, in a local full `make test-package` during the `/work-queue` run that built UTERM-026
  M4. That change touches the window set, the Questions pane, and the script host. The inspector reaches none of them.
- Evidence: `testAWorkerThatPausesInALoopIsResumedAndLeaksNoCallback` failed at `DebuggerTests.swift:614` with
  "worker pauses were not counted: foreignPauses(count: 1)". The test took 21.5 s, and its wait for the pauses is 20 s.
- Checked: it passed alone with the `DebuggerTests` filter, in 2.0 s. The next full run passed it in 1.5 s. A passing
  rerun proves nothing.
- Suspected cause: `spec/bugs/20261201-debugger-pause-at-connect-shows-inspector.md` describes a pause that races the
  bridge's hook. That may be the same race. It is not confirmed.
- Seen again: 2026-12-03, once, in a local full `make test-package` during the `/work-queue` run that built UTERM-065,
  UTERM-066 M1, and UTERM-055 M1. `git diff` over the browser inspector, the browser applet, and their tests is empty
  for that run.
- Evidence: `testAPagesOwnDebuggerStatementNeverPausesItWhileAControllerDebugs` failed in 1.66 s with
  `InvalidTransition { phase: idle targetPhase: failed(deinit) }`. The string appears nowhere in this repo, so it likely
  comes from WebKit or a dependency at teardown.
- Checked: it passed alone, and all 211 `BrowserInspectorTests` passed together. With the `DebuggerTests` filter it
  failed in 2 of 3 runs, with the same message, after `testABreakpointPausesTheFrame...` ran in the class.
- Reproducing it with the class filter meets the confirmed bar in the rule. Its cause still needs a fix.
- Status: `testAPagesOwnDebuggerStatementNeverPausesItWhileAControllerDebugs` was traced to a pause that lands before
  the bridge, and fixed by "Hold a pause that lands before the bridge, and keep the hidden inspector's window down". The
  `worker pauses` failures have another cause, not found. Unresolved.

### `BrowserInspectorTests.DebuggerTests.testAProfileReturnsACompactRecordWithinTheLimit`

- Seen: 2026-12-28, once, in a local `make test-package` in the test VM, while a second VM on the same Mac ran UI
  tests. The change under test does not touch the browser inspector. Not a CI sighting.
- Evidence: "caught error: InvalidTransition { phase: idle targetPhase: failed(deinit) }", after 12.1 s. The test
  usually takes 0.8 s. That text is not the thrown error. It comes from the macOS shared cache.
- Suspected cause, not confirmed: a command to the hidden inspector got no answer. Each command has a 10 s limit, and
  the attach and the cleanup would account for the rest.
- Checked: the failure did not come back in 60 runs of the test's steps alone, 12 runs of the class in order, and 12
  runs of the class with 8 busy loops beside it.
- Tracing: "Say what stopped when the profile test fails". A failure now names the step it reached, the seconds, and
  the thrown error. It also says whether the page and the inspector's frontend still answer a script.
  - "Starting the profile" with `bridgeEnded` after about 10 s means the start command got no answer. If the frontend
    answers, the message was lost between the two. If it does not, the frontend was suspended or starved.
  - "Waiting for the profile" with `timedOut` means the profile started and its result never came.
- Status: unresolved.

### `BrowserNetworkTests.testFourTabsStayInsideTheRunBudget`

- Seen: 2026-12-05, once, in a local full `make test-package` run during the review fixes for remembered driver
  approvals, which do not touch the browser network code. The test ran 38.7 s. It passed alone in 1.8 s with the other
  13 tests of its class, and in the next full run. Not a CI sighting.
- Evidence: 3 failures. "timed out waiting until the handle h1 finishes" and the same for h3, which are the 15 s waits
  of `ControllerDriver.outcome`. The third was a missing `.busy` refusal. The run kept no more than that.
- Not the keyboard budget: "run budget" in the name is `ResultLimits.bytesPerRun`, the result store's byte budget. The
  program keyboard budget is not reached by this test. The failure also came before that change.
- Reading of the failure, not confirmed: a body transfer that stays pending past 15 s on two of four tabs, while the
  other two finish, ends with its reservation released only when the transfer fails. The host's own wait per message is
  15 s too (`InspectorConnection.Timeouts.body`). A transfer that fails releases its reservation, so the later fourth
  request finds room and the `.busy` is missing. This fits a transfer that stalled between the frontend's open or
  chunk message and the host. It does not say where the message went.
- Checked: `make test-package-select PACKAGE_TESTS=BrowserAppletTests` passed this test, and `BrowserNetworkTests`
  alone passed it in 5 of 5 runs. No failure reproduced, so the cause is unknown. No pinning of cores was tried.
- Tracing added: each tab keeps when its running body transfer began (`BrowserTab.bodyTransferStarted`) and the
  latest 16 transfers' outcomes with their milliseconds (`bodyTransferTrace`). `ControllerDriver.outcome` prints both
  for every tab in the message of a handle that does not finish within its wait. The harness's `eventually` now builds
  its message when the wait fails, so the note is read at the stall and not before it began. A finished transfer's
  trace is pinned by `testAFinishedBodyTransferLeavesItsOutcomeAndNothingRunning`.
- Not added: stage tracing inside the inspector's transfer (open, each chunk). It would name the stalled message, but
  it edits the BrowserInspector module, which moves the adapter digest and needs `make test-webkit-smoke` to rewrite
  the compatibility record. That smoke run on 2026-12-05 recorded `browser/debugger` as fail ("a resume runs the page
  again"), where the committed record says pass. The record was not changed. Add the inspector stages if the applet
  trace shows a transfer still running at the stall.
- What the next sighting will show: in the failure text of "timed out waiting until the handle hN finishes". A tab
  that reports "transfer running for N s" means the transfer never ended, so the stall is in the inspector's transport
  or the page. A transfer that ended with "failed: timedOut" took about 15 s. That is the host's own per-message wait,
  so a message from the frontend never arrived. A transfer that ended with bytes, yet a handle still pending, points at
  the result store. No tab with a watch means the watch ended first.
- Seen earlier, found on 2026-12-05 in the kept CI logs: 2026-12-04, once, in CI `package` attempt 1 of run
  47285727590, on the inspector bridge's landing branch. `BrowserNetworkTests.swift:419`, "timed out waiting until
  the handle h3 finishes", in 40.2 s. It was the job's only failure. Here h1 finished and the third body stalled, so
  the stall is not tied to the first transfer.
- Seen again: 2026-12-05, once, in CI `package` of run 47474946001, the closed experiment that ran the package tests
  in parallel. `BrowserNetworkTests.swift:433`, `441`, and `448`: h1 and h3 timed out and the `.busy` refusal was
  missing, the same three failures as the local sighting. That run overloaded its runner, and its head predates the
  tracing.
- Seen again: 2026-12-05, once, in CI `package` of #188, run 47532311735. #188 changes the controller dispatcher, which
  carries the test's commands, but no browser code. The class passed 14 of 14 locally on the same tree.
- Evidence: `BrowserNetworkTests.swift:433`, "timed out waiting until the handle h1 finishes". Handles count from h1,
  so the first of the two body reads stayed pending for the whole 15 s wait. The test then sent the third read while
  the first two still held the budget, which was refused as busy. An `InvalidTransition { phase: idle targetPhase:
  failed(deinit) }` error followed at teardown. A local probe that cut the wait to zero shows the same error whenever
  the test ends with transfers still running, so it is a side effect, not a cause.
- Suspected cause: not traced. The same CI day saw a starved runner hold the main thread for 3 s in the iframe flood
  test, and each body read takes chunk round trips through the inspector.
- Tracing: "Name each body transfer's state when a stalled read's wait runs out". The failure now prints the handle's
  last reply, whether each tab's transfer was still running, and when the earlier bodies finished. That commit came
  25 minutes after run 47532311735 failed, so no sighting carries it yet.
  - Both transfers running, with the first body never finishing, points at a stalled or starved inspector read.
  - A transfer done while its handle stays pending points at a lost completion in the applet.
- Tracing, second part, added 2026-12-05: "Name the message a stalled body transfer waits on". Each transfer keeps the
  one message it waits on, how long it has waited, how many chunks arrived, and its slowest earlier step. A running
  transfer's line and the applet's failure line both print it. A failed transfer keeps where it stopped.
  - Waiting on "the answer to body-open", "the answer to body-chunk", or "the answer to body-release" means the
    frontend never answered a script the host delivered. That is the inspector's transport or a starved frontend.
  - Waiting on "the ready message" or "the chunk at offset N" means the frontend answered and its own message never
    came back. That is the frontend's read of the body from the page.
  - "Nothing, between chunks" with a long wait means the host's own main actor was starved.
  - A large slowest step on a transfer that later stalls says the transfer was slow throughout, not stuck at one point.
  - `NetworkBodyTests.testAReadThatNeverAnswersHoldsTheSlotUntilTheTimeoutThenFreesIt` pins both lines. All 233
    `BrowserInspectorTests` and `BrowserNetworkTests` passed with it.
  - Seen end to end on 2026-12-05: a temporary print in this test, read 0, 2, and 6 ms after the reads began, showed
    both tabs' transfers on "the answer to body-open", then "the ready message", then "the answer to body-chunk at
    offset 65536 of 262144, after 4 chunks". A read that has not reached the inspector yet prints "kept no progress".
- Status: unresolved. Moves to Fixed only with a cause and its fix. It waits on the next CI sighting, the first that
  will carry these traces.

### `BrowserInspectorTests.InspectorContractTests.testAConnectThatFailsBeforeAnySessionClosesTheFrontendAndNamesTheFailure`

- Seen: 2026-12-05, twice, in local full `make test-package` runs during the `/work-queue` run that built remembered
  approvals for verified exec drivers and verified script drivers. Neither change touches the browser inspector. Each
  time it passed alone afterwards. The failures took 0.39 s and 0.40 s, and the log line is `<unknown>:0`.
- Source of `InvalidTransition`: the string is not in this repo or its build. The macOS dyld shared cache holds it. The
  error the host actually threw was `InspectorError.userInspectorOpen`. A probe at the exit of the second `connect()`
  showed it. XCTest prints something else for it, and this run did not find why.
- Reproduced: `make test-package-select PACKAGE_TESTS=BrowserInspectorTests` failed this test in 3 of 7 runs. With
  `InspectorConnectionTests InspectorContractTests` it failed in 1 of 8. The test alone passed. Polling the inspector
  for 1.5 s after the first failure hid it, so the second connect's own wait is what meets the race.
- Evidence: a trace added to the refusal showed, at the second connect, `connected true, closed 0.251 s ago, state idle,
  frontend is the last one: false, frontend loading: false, frontend url: inspector-resource, frontend window visible:
  true`. The inspector had closed, then came back with a loaded frontend and a visible window within the 250 ms settle.
  That is WebKit showing the reused frontend again when its reload finishes. The first connect fails with its load
  limit at zero, so the frontend is still loading when the host closes it.
- Cause: a product race. A connect that follows a close of the same view's inspector by about the settle found the
  window shown again, and refused it as the user's. A real failed connect, such as a frontend load that timed out,
  would hit the same refusal and flash a window at the user.
- Tried first: calling `stopLoading()` on a still-loading frontend before the host's close in the failed-connect path.
  It did not help. The failure came back in 2 of 5 full `BrowserInspectorTests` runs with the same snapshot. The
  private inspector API has no call that stops WebKit's reload after a close. So the cause fix was not possible, and
  the host cannot tell its own reshown window from the user's.
- Fix: a connect that finds the inspector visible within two settles (0.5 s) of this host's own close closes it once
  more and waits out the settle again. A window still visible after that is the user's, and so is any window that
  appears later. The 0.5 s bound rests on one observation, a window at 0.25 s. A user who opens their own inspector
  within 0.5 s of this host's close has it closed once.
- Fix, second part: the connect now claims `.connecting` before it waits to close the window, and restores the old state
  when it refuses. Otherwise a second `connect()` on the same connection could run in the wait, and both would reach
  the frontend. The refusal keeps a snapshot in `lastVisibleRefusal`, and the test prints it when the later connect
  fails.
- Tests: three tests in `InspectorContractTests` pin the branch without WebKit's own reload. They show the inspector
  100 ms after a failed connect, since WebKit ignores a show that comes sooner. One shows that the window is closed and
  the connect goes on. One shows that a window past the bound stays and refuses the connect. One shows that a second
  connect during the wait finds the connection busy. Disabling the bound failed the first, and removing the claim
  failed the third. WebKit's own late reshow cannot be forced, so the flaky test itself pins that part.
- Checked after the fix: `make test-package-select PACKAGE_TESTS=BrowserInspectorTests` passed this test in 5 of 5
  runs, and in 6 of 6 runs of the first version of the fix. It had failed in 3 of 7 before. A full `make test-package`
  passed. A pass proves little at these counts, so the status stays open until CI agrees.
- Status: fixed, awaiting clean CI runs. If it fails again, the printed snapshot says whether the window was the host's
  reused frontend or not.

### `TerminalPaletteSyncTests.testAppearanceSettingDrivesTheEngine`

- Seen: 2026-12-01, once, in a local full `make test-package` during the UTERM-024 M1 work-queue run. That change
  touches controller commands and the script wire, not the terminal or its palette.
- Evidence: the test process stopped inside this test with exit 2 and no failure message. It started just after a full
  `make test-app` run released the screen.
- Checked: the class passed alone, and the whole suite passed on the next run.
- Suspected cause: terminal tests have failed before while the display was off. That is not confirmed here.
- Status: unresolved.

### `BrowserInputTests.testTypedTextEntersAFieldThroughTrustedKeyEvents`

- Seen: 2026-12-01, once, in CI `package` attempt 1 of #161. That PR changes the browser's context menu for Download
  Linked File, and no key input code.
- Evidence: `BrowserInputTests.swift:243`, the wait for the field to show the text timed out. The field held
  `Hello, wörld! 1+`, 16 of the 20 characters, so the last four keys never reached the page in time. The test took
  19.3 s.
- Checked: it passed 3 of 3 alone locally on the same head, and it passed on the rerun of the failed jobs.
- Seen again: 2026-12-04, in CI `package` attempt 1 of #167, run 47366038227, which changes only a window kit test.
  `BrowserInputTests.swift:243` timed out the same way after 19.4 s. The log does not show what the field held. It
  ran right after `testNamedKeysAndModifiersReachTheField`, which passed.
- Seen again: 2026-12-04, in CI `package` of #168, while landing a batch. The field held `Hello, wörld! 1+1`, 17 of
  the 20 characters.
- Seen again: 2026-12-04, in CI `package` attempt 1 of #172, run 47410042329, which changes only the UI-test input
  recorder. The field held `Hello, wörld! 1+`, 16 of the 20 characters. Every sighting lost the last three or four
  keys of the burst.
- Seen again: 2026-12-04, in CI `package` attempt 2 of #172, run 47410042329. The field held `Hello, wörld! 1+1=`,
  18 of 20, after the full wait, and the page logged only 18 keydown events. So the last keys never reached the page
  at all. They were not merely slow.
- Ruled out locally on 2026-12-04, with all 20 keydowns reaching the page in every run: the page's main thread busy
  for 0.3 to 20 s during the burst, a 5 s stall inside the page's keydown handler at the 15th key, and the whole
  WebContent process stopped with SIGSTOP for 2 to 12 s and then resumed. So WebKit's queue between the processes does
  not drop keys. One run made without `caffeinate` froze for minutes and delivered only the first key, which did not
  recur under `caffeinate`.
- Lead, unproven: WebKit sends every key through the input method service with
  `handleEventByInputMethod:completionHandler:`, and a key reaches the page only when that completion fires. A lost
  completion on a loaded runner would leave the head delivered and the tail stuck, as in CI. The next step is to
  record the page's keyup count beside its keydown count on failure, or turn on WebKit's TextInput logging in CI.
  Narrowed on 2026-12-05: the first half of this is wrong. WebKit asks the input method only once it knows the focused
  element takes text. The lead applies only to a burst that lands on that path. See the 2026-12-05 points below.
- Checked on 2026-12-05: WebKit logs no key at a level a system build keeps. The unified log was read at debug level
  for `com.apple.WebKit` and `com.apple.TextInput`, once for a run on each of the two paths below. It held 805 and
  815 lines, and none from WebKit or the test process about a key. So WebKit's TextInput logging is not available in
  CI.
- Tracing, added 2026-12-05: "Count each typed key at the input method when the burst loses its tail". The test
  replaces `-[NSTextInputContext handleEventByInputMethod:completionHandler:]` and the web view's
  `insertText:replacementRange:` for its own length. The failure prints how many keydowns and keyups the input method
  was asked about, how many it answered, each key it never answered with its age, the slowest answer, and how many
  times the web view was handed text.
  - Asked more than answered confirms the lead. The named keys are the ones whose completion never came.
  - Asked and answered 20 each, with the page short, puts the loss after the input method, in WebKit's send to the page.
  - Asked fewer than 20 and more than zero means the burst met both of WebKit's paths. See the next point.
  - Zero asked, with the page short, means the burst took the direct path and the input method never saw a key. That
    rules the lead out for that sighting. It is the likeliest result, since the test takes that path locally.
- Found with the trace on 2026-12-05: WebKit takes one of two paths for a key. Until it learns from the page that the
  focused element takes text, it sends keys straight to the page and asks the input method nothing. It learns that 20
  to 30 ms after the click. The test types right after the click, so locally it takes the direct path: 0 keys asked in
  19 of 19 runs with no wait or a forced wait of up to 10 ms. A wait of 20 or 30 ms split 3 and 3. With a wait of
  50 ms to 2 s it took the input method path in 26 of 26 runs, 20 asked and 20 answered. All 51 runs passed, so
  neither path loses keys here. On a slow runner the burst may land on either path, and the trace says which.
- Status: unresolved. "Report the page's keyups when typed text loses its last keys" makes the next failure name
  the page's keyup count beside its keydown count.
  - More keyups than keydowns means the tail's keydowns alone went missing. The input method swallowing them fits that.
  - Equal counts mean the tail's keys never reached the page at all.
  - No package run has failed this test since that change, as of 2026-12-05.
  - Checked on 2026-12-05 in the kept CI logs: the test was the only failure in 4 of its 5 failed jobs, runs
    46713127908, 47366038227, 47373524856, and 47410042329 attempt 1. Only attempt 2 of 47410042329 failed another
    test with it, the image viewer scroll test. So this is its own cause, not one of a starved runner's cluster.
  - Six pull request runs finished between 2026-12-05 19:08 UTC and 2026-12-06 05:00 UTC. Five passed on the first
    try and one was cancelled, so no sighting carries the keyup count yet.
  - `type-text` hands the web view every key event of the burst in one main-actor turn. Pacing the burst, one stroke
    per turn or per input method completion, would change how the command delivers keys. That is a design call, and
    it waits on this evidence.
  - `type-text` right after a click skips the input method, and the same command 50 ms later goes through it. Whether
    the command should wait for WebKit to learn the focus is a second design call. It waits on the same evidence.

### `BrowserPageUITests.testASiteLoginSurvivesAQuitAndARelaunch`

- Seen: 2026-12-01, twice in CI, both in shard 0 of 3, where it ran second, after
  `testARealClickOnALinkToAnotherAppAsksAndCancelOpensNothing`. Once in `app (0)` attempt 1 of #159, which changed the
  palette and the viewers' load failure strip. Once in `app (0)` attempt 3 of #157, which changed the Edit menu's undo
  titles. Neither PR touches the browser.
- Evidence: `BrowserPageUITests.swift:251`, "the login did not survive the relaunch". Before the quit, the account page
  got the cookie. After Cmd-Q and the relaunch, the restored pane asked for `/account` with no cookie. The fixture's
  cookie is persistent, with `Max-Age=900`.
- Checked: it passed alone locally on #159's head, and it passed on the reruns of both PRs' failed jobs.
- Suspected cause: not traced. The app does nothing at quit to make sure WebKit has written the cookie store. If WebKit
  writes the new cookie only after the app has exited, a real user who quits right after signing in loses the login.
  That would make this a product bug, not a test flake. See
  `spec/bugs/20261201-login-cookie-lost-on-quick-quit.md`.
- Seen again: 2026-12-04, in CI `app (0)` attempt 1 of #162, run 47302464553, at line 251 with the same message. It
  ran second in shard 0 again, after `testARealClickOnALinkToAnotherAppAsksAndCancelOpensNothing`. #162 adds the
  inspector bridge and does not change the browser's store or the app's quit. The test passed on #162's three earlier
  heads, the last of which differed only by a UI test fix for the image viewer.
- Seen again: 2026-12-04, in CI `app (0)` attempt 1 of #166, run 47335928681, at line 251 with the same message. It
  ran second in shard 0 again, after `testARealClickOnALinkToAnotherAppAsksAndCancelOpensNothing`. #166 changes only a
  script host test and this file.
- Seen again: 2026-12-04, in CI `app (0)` attempt 1 of #167, run 47366038227, at line 251 with the same message. It
  ran second in shard 0 again, after `testARealClickOnALinkToAnotherAppAsksAndCancelOpensNothing`. #167 changes only
  a window kit test and this file.
- Seen again: 2026-12-04, in CI `app (0)` attempt 1 of #172, run 47410042329, at line 251 with the same message, in
  the same position. #172 changes only the UI-test input recorder. It does not carry the cookie fix in #171.
- Fix: "Write the browser's cookies to disk before a quit". A confirmed quit waits up to 2 seconds for WebKit to write
  the browser's cookie store. A package probe found no cookie file on disk before the write.
- Status: fixed, awaiting clean CI runs.

### `WebKitSmokeTests.testEveryCapabilityIsDrivenAndTheBuildIsRecorded`, the debugger driver

- Seen: 2026-12-04, once, in a local `make test-webkit-smoke` on macOS 26.7.3 (25G342). The run followed a change that
  adds the cookie write to the private module's selector table. That change touches no debugger code.
- Evidence: `browser/debugger fail: a resume runs the page again; a resume runs the page again`. The run wrote the
  debugger's result as `fail` into the compatibility record. Every other capability matched the earlier record.
- Checked: the next run on the same tree passed, and its record matched the earlier one.
- Seen again: 2026-12-05, once, in a local `make test-webkit-smoke` on macOS 25G342, after the change "Name why an
  inspector cleanup failed", which touches no debugger code. Same message, twice. The next run on the same tree passed,
  and only that run's record was committed.
- Seen again: 2026-12-05, once, in a local `make test-webkit-smoke` on macOS 25G342, after the change "Name the message
  a stalled body transfer waits on", which touches no debugger code. Same message, twice. The next run on the same tree
  passed, and only that run's record was committed. That is 3 local sightings in 2 days.
- Lead, not checked: `DebugDrivers.swift:165` resumes while the breakpoint in `tick` is still set. `tick` runs every
  50 ms, so the page pauses again at once. The check then reads `window.count` from a page that is mostly paused,
  every 200 ms for 3 s. The driver does not resume those later pauses before the check.
- Suspected cause: not traced.
- Status: unresolved. The smoke tests run only by hand, so this entry has no CI count.

### `TextAsideLoadTests.testAReloadOfTheOldFileDuringAnAsideLoadNeitherDropsNorCommitsIt`

- Seen: 2026-12-01, once, in CI `package` attempt 1 of #159. That PR adds only a read-only source-name property to
  the text viewer, which this test never reads.
- Evidence: `TextAsideLoadTests.swift:406`, the old page never reported itself rendered after the reload, and the two
  page checks after it failed with it. The test took 20.6 s. The same run starved for macOS runners, and several of its
  jobs were cancelled before they started.
- Checked: it passed in the PR's local `make test-package` before the push, in its whole class alone, and 4 of 4 alone
  after that. It passed on the rerun of the failed jobs.
- Seen again: 2026-12-05, in CI `package` attempt 1 of #182, run 47480789131, at `TextAsideLoadTests.swift:410`, in
  0.47 s. #182 changes only a UI-test helper. The same job also failed
  `BrowserInputTests.testASynthesizedClickOnADownloadLinkNeverCountsTowardTheQuestion`.
  Line 410 is the page text check, after the render wait. A failure there in 0.47 s means the wait passed at once on
  the first render, and the reload then reset the page before its text was read. That fits the cause below.
- Checked: 2026-12-04, locally. A passing run recorded no report, and the page stayed at generation 1. The wait passed
  at once on the first render's state, before the reload reached the page. So most runs never checked the reload. CI's
  failure fits a run where the reload reset the page first. Waiting for the reload's own render, the page showed
  twice and rendered once, at generation 3.
- Status: unresolved. "Wait for the reload's own render in the aside reload test" makes every run check the reload.
  That may make a real stall fail more often. Why CI's render never came is not known. "Name what the reloading page
  reported when it never renders" makes the next failure list every render, failure, and content process end the
  shown page reported after the reload, with its generation.
  - No report at all means WebKit never finished either reload's load.
  - A render listed at a lower generation than the page's final one means the second reload reset the page after the
    first one rendered, and the second reload's render never came. The view drops a render from an older load before
    reporting it, so such a render cannot show up here.
  - A content process end means WebKit lost the page.
- Seen earlier, found on 2026-12-05 in the kept CI logs: 2026-12-05, once, in CI `package` of #180, run 47499962075,
  at `TextAsideLoadTests.swift:406`, `410`, and `411`, in 20.5 s. That is the first sighting's stall again. #180's
  head did not hold the new wait or the report, so the failure names nothing more.
- All three CI sightings ran the old test. None has the report yet.
- Checked: 2026-12-05, locally, with two temporary probes in one test process each.
  - Two `show` calls on one page, 0 to 120 ms apart in 13 steps, 12 times each. The page rendered the second
    document in 156 of 156, within 4 s.
  - The test's own steps, 60 times, each with a new pane. A third of them held the failed render back by up to 30 ms.
    The page reached generation 3 and rendered once in 60 of 60, about 10 ms after the load beside the pane ended.
  - So two loads in a row do not lose a render locally. The stall needs something the runner adds.
- Seen again: 2026-12-06, in CI `package` attempt 1 of #202, run 47635682865. #202 changes browser interception and
  nothing in the text viewer. It failed at `TextAsideLoadTests.swift:431` after 20.9 s with "the page at generation 3
  reported ["failed: Load failed"], and the pane shows another page".
- Checked: the new report names a case the branches above did not list. The shown page's load at generation 3, the
  second of the test's two reloads, failed, and the pane then replaced the page. "Load failed" is WebKit's message for
  a JavaScript `fetch` that failed, so the viewer's own fetch of the content failed. Two reloads in a row would fit,
  if the second cancels the request the first started and the page's fetch sees the cancel.
- Likely cause, not reproduced in timing: the local probes above never hit it, and CI's report fits it. Each show loads
  the page again, and `ready` was the one page message the host took from any load. The first
  page could say it was ready after the second show began. The host then started the newer document's render in that
  page, the navigation cancelled its fetch, and the newer document failed with "Load failed". A test that hands the
  view a ready from an earlier load started a second render before the fix.
- Fix: "Drop a Markdown page's ready when it was loaded for an earlier document". The page carries the document it
  was loaded for and says it back when ready.
- Status: fixed, awaiting clean CI runs.

### `HelperClientTests.testAClientOpensAndDecodesThroughARealHelper`

- Seen: 2026-12-01, once, in CI `package` attempt 4 of #158, which changed only `docs/scripting.md`.
- Evidence: `HelperClientTests.swift:43`, `44`, `48`, and `49`. The client neither opened nor decoded through the
  helper, and the size came back nil. The test took 40.2 s. The same job also failed
  `BrowserEventsTests.testAThousandIframesNeverPushAReplyPastTheCapOrBlockTheMainThread` and
  `ImageViewerScrollTests.testScrollMovesTheImageTheWayAScrollViewMovesItsDocument`, which points to a loaded runner.
- Checked: it passed on the rerun of the failed jobs.
- Lead, not confirmed: the tests' harness ends a helper as unresponsive once a ping goes 500 ms unanswered, and a
  loaded runner could leave a busy helper's pong that late.
- Status: unresolved. "Print the image helper's events when the open test's waits run out" makes the next failure
  name every event the helper sent and whether it still runs. An unresponsive end confirms the lead. No event at all
  means the helper never answered its hello.

### `QuestionsUITests.testEveryAnswerTypeReturnsItsShape`

Fixed by: "Wait for the form's focus before typing its answers" and "Give the Questions form its own Tab order"

- Seen: 2026-11-22, in the first CI `app` run of the PR that added it.
- Evidence: `QuestionsUITests.swift:266` read a null name where "Ada" was typed.
- Cause: the test typed as soon as the name field appeared. The form takes the keyboard a moment later, so the keys
  went nowhere.
- Fix: the test waits for the field to hold the keyboard before typing. `testANewFormTakesKeysAtOnce` still types
  as soon as the field appears, since how soon keys arrive is its claim. It shares the exposure.
- Seen again: 2026-11-25, in both CI `app` runs on the script tab numbers PR, and in 5 of 10 local runs on its head.
  The same 10 runs without that change all passed. That change sits nowhere on the test's path, so it shifts the
  timing only.
- Evidence: `QuestionsUITests.swift:278` read a null name. The whole outcome was null. A person watching a failing run
  saw "7-0.5" in the count field, an "Enter a number." error, and a disabled OK.
- Cause: the ratio field starts below the form's visible part. XCUITest scrolls the form, then clicks where it found
  the field. The click landed before the scroll took effect, so the ratio's keys went to the count field. OK stayed
  disabled, and no outcome came. The null name only reflected the missing outcome.
- Fix: the test moves between fields with Tab, and the form chains its own Tab order. Without that chain, Tab went
  wherever AppKit's default sent it, which changes with the Keyboard Navigation setting. With the fix, the script tab
  numbers PR's head passed 30 of 30 local runs.
- Checked: an event-logging monitor, a screenshot after typing, and the debug input recorder each hid the failure or
  changed it. Only a person watching an uninstrumented run saw the real one.
- Status: the count of clean CI runs is not yet set for this window.

### `DataViewerUITests.testEditFindExistsAndIsDisabledWithNoFile`

- Seen: 2026-11-07, once in a full suite.
- Evidence: `DataViewerUITests.swift:365` failed with "Invalid parameter not satisfying: point.x != INFINITY" when
  clicking Edit > Find. The test passed 6 of 6 alone.
- Suspected cause: state in the menu bar left by earlier tests in the suite.
- Checked: a closed menu is not the cause. With the Edit click removed, XCUITest opened the menu path itself and the
  test passed. A menu item has no frame when the app's menu bar is not on screen, so uniterm may not have been
  frontmost. That fits the lost-key entries above.
- Status: unresolved. The test now waits for the item to take a click, and the failure names the app's state, the
  frontmost app, and the focused element.

### `DataViewerUITests.testADoubleClickOnALongTextCellShowsItsWholeValue`, a popover value that never ended in the cell's last word

- Seen: 2026-12-09, once, in the first UI run of the viewer tabs work. The class ran with `LayoutUITests` and
  `FileOpenUITests`.
- Evidence: the value popover appeared, since the wait for `data-viewer-value-text` passed. Then the wait for a value
  ending in "THE END" ran out after 5 s, at `DataViewerUITests.swift:301`. The test planted one tab, so the multi-tab
  restore it ran beside is not a cause. The same run failed the two tab bar tests for a reason that was a missing bar on
  restore, which a fix has since cleared. The long-text test passed on the next run.
- Suspected cause: unknown. The popover text view takes its whole string at init, so the app never shows a cut value.
  The accessibility value that XCUITest read may have been read before the text view laid out, or from a text view that
  had not yet taken its full string.
- Checked: the failure message of that run held no observed value, so the three readings could not be told apart.
- Status: unresolved. The failure now names the observed value's length and last characters, the text view's frame, the
  window's frame, and whether a popover exists. The next sighting shows whether the value was short, empty, or a stale
  element.

### `PaneTreeUITests.testFocusMovesWithTheKeyboardAndInputReachesOnlyTheFocusedPane`

- Seen: 2026-11-07, once in a full suite.
- Evidence: `PaneTreeUITests.swift:59` failed. The typed `echo "L:$((6*7)):"` never showed in the focused pane within
  20 s. The test passed 3 of 3 alone.
- Suspected cause: keys sent right after Cmd-Option-Left moved focus went nowhere. This is the same pattern as the fixed
  Cmd-W flake.
- Checked: `PaneAreaView.focus()` moves the focus mark and the first responder in one synchronous call. The test's
  wait for "focused" cannot run ahead of the responder, so a race inside the app is unlikely. Something outside the
  app taking the keyboard fits better, such as another session's UI run or a system prompt.
- Status: unresolved.
- Next sighting: the failure message now names the app's state, the frontmost app, and the element with keyboard
  focus. UI runs also wait for each other now, so a run from another session cannot share the screen.

### `PaneTreeUITests.testReopenBringsBackTheClosedPaneFromItsDescription`

- Seen: 2026-11-07, once in a full suite, in the same run as the entry above.
- Evidence: `UnitermUITestCase.swift:142` found no `pane-2`. The test passed 3 of 3 alone.
- Suspected cause: the pane-opening key went nowhere, as in the entry above.
- Status: unresolved.
- Next sighting: the failure message now names the app's state, the frontmost app, and the element with keyboard
  focus. UI runs also wait for each other now, so a run from another session cannot share the screen.

### `MapViewerUITests.testLauncherOpensAMapAndTheViewMenuSwitchesItsStyle`

- Seen: 2026-11-20, once, in a run of `MapViewerUITests` alone with 10 tests. It ran right after the go-to field
  failure above, whose paste also never landed.
- Evidence: `MapViewerUITests.swift:51` failed when the launcher did not appear within 5 s after Cmd-D. The same class
  order then passed 10 of 10, and the test passed 3 of 3 alone.
- Suspected cause: Cmd-D sent before the app was frontmost, as in the fixed
  `DataViewerUITests.testLauncherOpensAnEmptyViewerAndItsOpenButtonLoadsAFile` entry. `waitForTerminal` should
  prevent that, so the cause is unconfirmed.
- Reruns: the same 5 class runs as the entry above. It passed in every one.
- Status: unresolved.

### `LayoutUITests.testQuitAndRelaunchRestoreTheSplitLayoutAndTheShellDirectory`

- Seen: 2026-11-20, once, in a full `make test-app` run of 175 tests.
- Evidence: `UnitermUITestCase.swift:249` failed after 30 s with "No matches found for Elements matching predicate
  'identifier BEGINSWITH "pane-"'". No pane showed after the relaunch. No uniterm crash report was written.
  `LayoutUITests` then passed 21 of 21 alone, with each of its 7 tests run 3 times.
- Reruns in order: `LaunchServicesOpenUITests`, `LauncherUITests`, and `LayoutUITests` ran together 5 times. Those
  are the classes that ran just before it in the full suite. The test passed in all 5 runs.
- Suspected cause: unknown. The run that saw it changed only the map applet and map tests.
- Status: unresolved.

### `TerminalLinkUITests` (both tests)

- Seen: 2026-11-17, during the UTERM-015 M6 work-queue run. At 01:00, both tests failed in one run. At 01:03, a
  three-iteration run failed 4 of 6: the relative-path test 3 of 3, and the hover test 1 of 3.
- Evidence: "no overlay with Command held over the path" (`TerminalLinkUITests.swift:62`, then `:77`), and "the
  message does not say why. It reads" with an empty status message (`:107`, then `:120`). The UI hierarchy showed the
  printed path in the terminal, an empty status message, and no overlay, so no link hover reached the app.
- Not reproduced: two later three-iteration runs with the debug `terminal-link` log streaming passed 12 of 12. The log
  showed each relative click refused as relative and each absolute click opened. Between the failing and passing
  runs, only the test's pointer moves and the debug logging changed.
- Known mechanism, not proven to be this one: libghostty drops a pointer move within 1 px of its stored position, so
  a hover that starts on the target sees no link. The test now moves across cells before it hovers. A real pointer
  moved by a person during the run would also break the synthesized hover.
- Seen again: 2026-11-21, locally, on `main` and on a branch that touches no terminal code. The relative-path test
  failed 1 of 2 fresh launches on `main` and 3 of 3 on the branch. It then failed 5 of 5 on `main` with the debug log
  on.
- Evidence: each failing log has `flags mods=8` when the test sets Command, then `pointer` and `press` lines with
  `mods=0`. The click reached libghostty without Command, so it was a plain click, and nothing refused a link. In one
  run, 179 `pointer` lines arrived during the test's 2 s idle wait. They wandered up to 200 px on a curving path.
  XCTest sent no events then.
- Cause: a physical mouse or trackpad moved during the runs. Real input events carry the real modifier state, so
  they drop the synthesized Command. They also move the pointer off the target. No CI run has failed this test.
- Status: cause found. Neither the test nor the product is at fault. Keep the pointer and keyboard still during a
  local UI run.
- Seen again: 2026-11-29, locally, during the UTERM-047 M2 work-queue run. Both tests failed in a scoped run with the
  same two messages. Chrome and WezTerm were frontmost at several test starts, and the test runner restarted after an
  input synthesis timeout in `ReplUITests`. The same tree passed both tests in the next scoped run. This fits the
  known cause.

### `BrowserUITests.testCommandWClosesTheTabAndCommandShiftTReopensIt`

- Seen: 2026-11-12, once, as the first test of a full `make test-app`.
- Evidence: `BrowserUITests.swift:166` failed with "Cmd-Shift-T brought no tab" after 49.8 seconds. The other 157
  tests passed. `BrowserUITests` then passed 12 of 12 alone, this test in 11.6 seconds.
- Suspected cause: a cold first launch of WebKit at the start of the suite. Not confirmed.
- Status: unresolved.

### `ControllerConsentUITests`, several tests, after the strict and unsafe modes landed

- Seen: 2026-11-15, in four local runs during the work-queue run that added strict and unsafe script modes. Each run
  failed a different test, and every test passed in at least one other run of the same code:
  - `testAPlainScriptsQuestionNamesItsRun`, `testControllersAndPermissionsShowsAndRevokesTheApproval`, and
    `testThePanelAllowsOnceAndDeniesAReview` failed in one five-class run. All three passed together when run alone.
  - `testThePanelTrustsAVersionThatThenRunsWithoutAsking` failed with "the window never showed the review. The shell
    wrote none. Standard output: none Standard error: none". The typed shell line never ran.
  - `testADeclaredFilesReviewAndApprovalReachThePanelAndTheWindow` exceeded its 1-minute allowance as the first test of
    a class-only run.
- Evidence: the class passed 7 of 7, four times, before the change. The change made each test's run wait for a review,
  and added two tests. The failure messages now report what the shell and the command wrote.
- Suspected cause: lost keystrokes or focus races between app instances, or a system prompt holding the first test.
  Not confirmed, and not reproduced on the commit before the change.
- Seen again: 2026-11-18, in the CI `app` rerun of PR #67. `testAPlainScriptsQuestionNamesItsRun` passed every panel
  step, then `ControllerConsentUITests.swift:379` read `""` where `exit=0\n` was expected, 0.5 s after Deny.
- Partial fix: "Wait for a status file's whole line before reading it". The shell's `echo ... > file` creates the file
  empty before it writes, and `waitForFile` returned whatever it read first. It now waits for the line's newline. That
  answers an empty read only. The other failures above carry other messages.
- Seen again: 2026-11-18, `testAPlainScriptsQuestionNamesItsRun` was the only failure of 172 in a full `make test`.
  It failed at `ControllerConsentUITests.swift:352` with "the window never showed the review. The shell wrote none".
  The class then passed 9 of 9 alone on the same tree. That tree changed only which exec driver requests need a
  remote-controlled pane, which this script path does not reach. The partial fix above does not cover it. The typed
  shell line never ran, so no status file appeared.
- Seen again: 2026-11-21, locally, in a run of `ControllerConsentUITests` alone on a tree that changes no app or UI
  test code. `testThePanelTrustsAVersionThatThenRunsWithoutAsking` ran past its 1-minute allowance.
  The trust, the close of Pending Requests, and the click on the terminal all passed. The test then typed its second
  `sh` line at 20.7 s, and no UI step followed for the remaining 40 s. The other 8 tests of the class passed.
- Seen again: 2026-11-21, locally, in the next run of `ControllerConsentUITests` alone.
  `testAnUnsafeReviewOffersThreeChoicesAndNoTrust` failed at `ControllerConsentUITests.swift:414` with "the review
  never reached the panel". The pending-permissions indicator showed at 3.7 s, so the script ran and asked. Pending
  Requests then opened, and its first row never appeared in 30 s. The test passed 3 of 3 alone right after, on the
  same tree. That run typed script paths through a `.zshrc` variable. This class keeps the fixture's `.zshrc`, so the
  variable was set, as the indicator shows.
- Seen again: 2026-11-22, locally on main, in a run of the five classes up to `DataViewerUITests`.
  `testAPaneCallQuestionShowsTheRunsPID` failed at `ControllerConsentUITests.swift:139` with "the terminal did not
  take the keys, so typing would beep". That run made three passes, and the class failed once.
- Seen again: 2026-11-22, in a full local `make ci` on a tree that adds the Questions applet.
  `testASignedFilesReviewOffersTrustThisIdentity` failed at `ControllerConsentUITests.swift:126` with
  "pending-requests-window did not close". It passed 3 of 3 alone right after, on the same tree.
- Seen again: 2026-12-01, in a full local `make test-app` during the UTERM-030 M2 work-queue run.
  `testAnUnsafeReviewOffersThreeChoicesAndNoTrust` failed at `ControllerConsentUITests.swift:147`, clicking the Window
  menu's "Pending Requests…" item, with "Invalid parameter not satisfying: point.x != INFINITY". The menu never
  opened. The other 288 tests passed, and the class passed 11 of 11 alone right after, on the final tree.
- Seen again: 2026-12-05, twice, locally, in the selection `MenuBarUITests ControllerRunUITests
  ControllerConsentUITests` during the UTERM-076 M1 work-queue run. Each run failed in a different shared step before
  any menu bar assertion. The first failed `testAPlainScriptsQuestionNamesItsRun` at the terminal click, with "no
  longer valid after interruption handling". The second failed `testAPaneCallQuestionShowsTheRunsPID` ("the window
  never showed the review"), plus two `MenuBarUITests` tests in the same review helpers: a `point.x != INFINITY`
  assertion in `answerFirstReview`, and "the review's row cannot take a click". Each class passed alone, and the same
  three-class selection passed whole on the next run. Another session was landing PRs on the same machine at the
  time. Whether it held the screen is not known.
- Tracing added 2026-12-05 for the `point.x != INFINITY` and "the review's row cannot take a click" sightings.
  `answerFirstReview` now attaches a `click-target-window-menu`, `click-target-pending-requests-item`, and
  `click-target-review-row` text attachment before each click, and the row's failure message carries the same report.
  The report gives the element's frame and whether it is hittable, the review window's frame, whether it is on a screen,
  whether it holds the keyboard, whether it is hittable, the frontmost app, and the windows on screen at the click
  point, front first, with their owners and layers. The next sighting reads it in the failed test's attachments in the
  `.xcresult` (`xcrun xcresulttool export attachments`), or in the failure message for the row. An element with a
  frame of zero or infinite size or off every screen says the menu or panel never laid out. A hittable element with
  another app's window first among the windows at the point says that window covered the click, and names its owner.
  A frontmost app that is not uniterm says the app lost the screen to another session or a system window. A review
  window that is not key with a normal frame points at activation, not layout.
- Status: unresolved. The sightings name several different failures. For the 2026-12-01 crash, "Wait for each
  Window menu item before clicking it" makes the consent tests wait until the item can take a click. A menu that
  opens late then passes. A menu that never opens now fails with "the Window menu never showed", not with XCUITest's
  crash. The others need their kept logs read under the stalled-event fields in the Rule section.

### `PendingRequestsUITests.testADenialReachesTheProgramAndClearsTheIndicator`

- Seen: 2026-11-15, once, in a five-class local run. It passed in the run before.
- Evidence: "Unable to find hit point for ScrollView, {{20.0, 749.0}, {739.0, 180.0}}".
- Suspected cause: the scroll view was covered or still moving when the test clicked it. Not confirmed.
- Status: unresolved. Both row clicks into the Pending Requests panel now wait for the row to take a click, and the
  failure names the app's state, the frontmost app, and the focused element.

### `WindowsUITests.testCommandWClosesOnlyTheKeyWindow`, after its fix

- Seen: 2026-11-15, once in a full `make test-app` run during the UTERM-007 M5 work-queue run, the only failure of 165.
- Evidence: `WindowsUITests.swift:120` failed: `echo "K:$((6*7)):"` produced no output in 20 s after a click on the
  first window. That is the full-suite symptom the fix in "Fixed" below names. `WindowsUITests` passed 6 of 6 alone
  right after, on the same tree.
- Status: the earlier fix covered the foreground read. This symptom came back once. Cause unknown.
- Next sighting: the failure message now names the app's state, the frontmost app, and the element with keyboard
  focus. UI runs also wait for each other now, so a run from another session cannot share the screen.

### `WindowsUITests.testClosingTheLastWindowKeepsTheAppRunningAndCommandNOpensAgain`

- Seen: 2026-11-21, locally, on a branch that touches no window code. It failed in a full `make test-app` run and on
  the first of three iterations alone. Both failures came in the same few minutes as the outside pointer input that
  the `TerminalLinkUITests` entry above names.
- Evidence: "the app left the foreground" at `WindowsUITests.swift:95`, about 10 s after Cmd-W closed the last
  window. The test then passed 4 of 4 fresh launches, and `main` passed 5 of 5.
- Suspected cause: the same outside input, such as a real click that moved focus to another app. Not confirmed.
- Status: unresolved.

### `ExecPaneUITests.testWindowShortcutsWorkWhileTheDriverStalls`

- Seen: 2026-11-15, once in a filtered run of five UI classes during the UTERM-007 M5 work-queue run, the only failure
  of 20 tests.
- Evidence: `ExecPaneUITests.swift:185` failed with "Cmd-D did nothing while the driver stalled". The trail showed the
  app slow throughout: 30 clicks on Next took 13.37 s, and Cmd-D took 15.22 s. It then passed 3 of 3 alone, and its
  class passed whole, on the same tree.
- Status: unresolved. That run changed the exec wire's hello decoding and moved the exec protocol to 4. It also
  revalidates pending replies when remote control turns on. Neither was ruled out by a run on the base commit.
- Next sighting: the failure message now names the app's state, the frontmost app, and the element with keyboard
  focus. UI runs also wait for each other now, so a run from another session cannot share the screen.

### `ControllerRunUITests.testTheBundledCommandRunsAVerifiedPackageAndNotAChangedOne`

- Seen: 2026-11-18, once in a full `make test` run at the start of a bug sweep. It was the only failure of 138 UI
  tests.
- Evidence: the test hung in `runInTerminal`. Typing the `sh` command into the terminal took 18 s. The next wait for
  the app to idle never returned, and the test hit its 60 s allowance. It then passed 3 of 3 alone. It also passed with
  `ControllerConsentUITests` run first, as in the full suite, on the same tree.
- Status: unresolved. The app was slow before the hang, much like the `ExecPaneUITests` entry above. No crash report
  from uniterm appeared in that window.
- Next sighting: note what ran just before it, and whether the app was slow in earlier tests of that run.

### `ScriptHostAPITests.testOpenTabCarriesItsArgumentsToTheApp`

- Seen: 2026-11-18, once, in a local `make ci-package` run for PR #67 while another test run loaded the machine.
- Evidence: the test ran past its 120 s limit. A sample showed `ScriptFixtures.finish` waiting, with the listener idle
  in its accept loop. The class then passed 5 of 5 alone at about 0.1 s per test, and the full rerun passed.
- Suspected cause: unknown. PR #67 changed the listener, and whether that plays a part is not settled.
- Seen again: 2026-11-21, in the CI `package` rerun of PR #81, which changes only a doc comment in the script host.
  `ScriptHostAPITests.testEveryFunctionRejectsBadArgumentsBeforeTheAppHearsOfThem` ran past its 120 s limit. The
  sample showed `ScriptFixtures.finish` blocked in `waitUntilExit`, and no child of `xctest` was still alive. So the
  helper had exited, and its exit was never seen. The first `package` run of the same head passed this test.
- Seen again: 2026-11-21, in a local `make ci` of a landing batch that changes no script host code.
  `ScriptLintCommandTests.testUsageMistakesAreRefusedWithTheUsageStatus` ran past its 120 s limit, with the sample
  again showing `ScriptFixtures.finish` blocked in `waitUntilExit`. A rerun of the same tree passed its package tests.
- Seen again: 2026-11-23, in a local `make test-package` during a bug sweep, checking a fix that changes only WindowKit
  and an AppletKit doc comment. `ScriptHostAPITests.testEveryFunctionRejectsBadArgumentsBeforeTheAppHearsOfThem` ran
  past its 120 s limit. The sample again showed `ScriptFixtures.finish` blocked in `waitUntilExit`. `ScriptHostTests`
  does not depend on WindowKit. The full rerun of the same tree passed all 3214 tests.
- Change: UTERM-046 M2. The script fixture spawns each helper with `posix_spawn` and is its only reaper. One thread
  per helper waits with `waitid` and `WNOWAIT`, sets the reaped flag under a lock, and then reaps with `waitpid`.
  `finish` waits on that reap, not on Foundation's exit report, and returns at once for a helper already reaped.
  Every caller of `start` and `finish` now runs its helper this way, including the nine that built their own
  `Process`.
- Which sightings it explains: the 2026-11-21 CI sighting. It recorded that no child of `xctest` was alive, so the
  helper had been reaped and Foundation never reported it. The fixture no longer waits on that report. If another
  reaper took the helper, the wait now fails the test with an error that names another reaper.
- The other two `waitUntilExit` sightings recorded no process listing. They are explained only if their helper had
  been reaped. A helper that was still running would be ended by the fixture's 60 s and 70 s deadlines, as the old
  watchdogs already ended it. The first sighting shows only a wait, so the same holds for it.
- After the change, `ScriptHostTests` passed 358 tests, with 3 skipped, and the 3 shipped-command tests passed under
  `make test-helper-sandbox`. No test reproduced Foundation missing an exit, so the fixture's tests pin the fix, not
  the bug.
- Status: unresolved. It stays under Potential until it meets the closing rule in the Rule section.

### `ExecPaneUITests.testARestoredExecPaneRunsOnlyAfterValuesAndApprovalThenDrivesTheApplet`

- Seen: 2026-11-18, once, in a filtered `ExecPaneUITests` run during a bug fix that split the driver's
  disconnected-pane refusal.
- Evidence: it failed with "the panel did not show the launch's argv", a Pending Requests panel check. It passed when
  rerun alone once, on the same tree. The fix changed only which driver requests need a remote-controlled pane. It did
  not touch the launch panel.
- Status: unresolved. The change under test was not ruled out by a run on the base commit.

### `CommandPaletteUITests.testAProgramTitleShowsNeutralizedAsATab`

- Seen: 2026-11-18, once in a full `make test` run right after a rebase onto upstream main. It was the only failure of
  172 UI tests.
- Evidence: `CommandPaletteUITests.swift:290` failed with "the palette never showed". Typing Cmd-K took 20 s, from
  3.91 s to 24.36 s. The palette did not appear in the 5 s wait after it. The test then passed 3 of 3 alone on the same
  tree.
- Seen again: 2026-11-22, in the same full local run as the third `ControllerConsentUITests` sighting of that day.
  It failed at `CommandPaletteUITests.swift:294` with "the title was not neutralized", and passed 3 of 3 alone
  right after.
- Seen again: 2026-11-22, in a local `make test-app-select UI_TESTS=CommandPaletteUITests` run while landing the
  palette's Control-K and Control-A keys. It was the class's first test. It failed at `CommandPaletteUITests.swift:353`
  with "the title was not neutralized", after 10 s of row checks. It passed 3 of 3 alone on the same tree.
- Seen again: 2026-12-07, once in a full local `make test-app` run of 412 tests. It failed at
  `CommandPaletteUITests.swift:382` with "the title was not neutralized". No key stalled, and every synthesized key
  has a record. The kept log shows two `keyDown` records with `source_pid=0` in the terminal, 120 ms apart, just
  before the test typed its `printf`. Those are hardware keys, not the test's. A hardware Command press followed, and
  WezTerm took the front 2.2 s later, while the test polled for the row. The keys most likely mangled the `printf`
  line, so the title was never set. That is not proven: the recorder keeps no key code for a hardware key, and nothing
  logs the terminal's contents or the palette's rows. The class passed 22 of 22 alone right after. This sighting is
  outside input during a local run, not the stall the earlier sightings guessed at.
- Status: unresolved. A single keystroke that takes about 20 s also shows in the `ControllerRunUITests` and
  `ExecPaneUITests` entries above. The app may stall now and then in a long run. That is not confirmed.
- Next sighting: when a key stalls, as Cmd-K did, the kept log shows which of its four numbered events timed out. The
  frontmost lines and the key-window lines show whether another app or a panel held the keyboard. The app's records
  show whether uniterm dequeued each timed-out event. `testmanagerd`'s `Got NSAccessibilityEventProcessedNotification`
  lines from uniterm's pid show whether its event loop ran through the stall. That tests the guess that the app stalls.
  When nothing stalls, as in the two later sightings, the records name the first responder when uniterm took each
  typed key.

### `CommandPaletteUITests.testChoosingABackgroundTabSelectsItAndTheKeyboardFollows`

- Seen: 2026-11-22, in the class run right after the sighting above, on the same tree.
- Evidence: `CommandPaletteUITests.swift:323` failed with "the background tab was not listed", after 10 s of row
  checks. The test typed its `printf` 1.6 s after launch, before any prompt showed. The class then passed 2 of 2 on
  that tree and 2 of 2 on upstream main. The change under test reroutes only Control-K and Control-A while the
  palette's field has the keyboard, and the test sends neither.
- Status: unresolved. Like the entry above, the row for a tab a program titled never showed. Both tests type the
  title before the shell is shown to be ready.

### `DockedPaletteUITests.testTheTopStripSitsInTheTitleBarRowAndTheOverlayOpensAwayFromTheEdge`

- Seen: 2026-11-18, once in a full `make test` run that set the baseline for a bug sweep. It was the only failure of
  172 UI tests.
- Evidence: `DockedPaletteUITests.swift:135` failed with "Failed to get matching snapshot: No matches found" for
  `command-palette-results`. In the top-docked half, Cmd-K showed the results overlay at 2.83 s. The overlay was gone
  when the test read its frame at 3.13 s, and two retries did not find it. The test then passed 3 of 3 alone on the
  same tree.
- Status: unresolved. Something closed the overlay right after it opened. A lost key window would close it, which fits
  the lost-key entries above. That is not confirmed.

### `StatusBarUITests.testClickingTheDismissControlClearsAnError`

- Seen: 2026-11-19, once in a full `make test` run for a text viewer fix that does not touch the status bar. It was the
  only failure of 172 UI tests.
- Evidence: `StatusBarUITests.swift:119` failed with "the error stayed on the bar". The click on `status-dismiss` fell
  back to the element's center point at 2.89 s, and synthesizing it took until 8.20 s. The message then stayed on the
  bar through the whole wait. The test passed 3 of 3 alone on the same tree.
- Status: unresolved. A synthesized event that stalls for seconds also shows in the `CommandPaletteUITests`,
  `ControllerRunUITests`, and `ExecPaneUITests` entries above. Whether the click reached the control is not known.
- Next sighting: the kept log shows whether the click's mouse up timed out. XCTest waits on no other event of a click.
  The bar dismisses on the mouse down, which XCTest sends without waiting. The app's record of that mouse down says
  whether uniterm took the press. Its `location` says where in the window the press landed. The bar answers every hit
  test inside it, so the record's hit view reads `status-bar`, not `status-dismiss`. The frontmost lines show whether
  another app was in front.

### `ScriptRunCommandTests.testSubprocessAndNetworkAreDeniedByDefaultAndGrantedByTheirNames`

- Seen: 2026-11-19, once, in the first CI `package` run of PR #74, which changes only the exec driver's member commands.
- Evidence: `ScriptRunCommandTests.swift:176` failed with "XCTAssertEqual failed: ("13") is not equal to ("0")". The
  `denied-subprocess` script, run with the `subprocess` grant, exited 13 with empty standard error. The same test
  passed in `make ci-package` locally on that tree, in CI on PRs #72 and #73, and in the rerun of the failed job.
- Suspected cause: 13 is SIGPIPE's number. The script or its `/usr/bin/true` child may write to a pipe that already
  closed. Not confirmed.
- Status: unresolved. "Name the script run's exit or signal when a granted run fails" makes the next failure read
  "ended by signal 13" for SIGPIPE, or "exited with status 13" for a status the run itself chose. The script command
  defines no status 13, so the second would come from something it passes through.

### `TerminalSessionIntegrationTests.testShellSeesTheNewSize`

- Seen: 2026-11-06, twice in CI's `build` job, on PRs #21 and #29. Neither PR changes terminal code. Found later by
  reading CI logs, not at the time.
- Evidence: both runs failed with "timed out waiting for stty to report S:11x49" after about 20 s. The rerun of each
  failed job passed on the same head.
- Cause: the old test typed `stty size` right after the resize. libghostty applies a resize to the pty 25 ms later, so
  `stty` could still report the old size, and the wait for the new one never ended. No CI run since 2026-11-06 has
  failed it.
- Fix: "Bump Ghostty to 1.4.0 with Zig 0.17.0", merged in #33 on 2026-11-07. The test's script now waits for the
  SIGWINCH the kernel sends once the size changes, and asks only then. Both sightings came before it.
- Status: fixed, awaiting clean CI runs.

### `BrowserUnsentInputTests.testEditsInASubframeMarkTheTabAndOnlyThatFrameClearsIt`

- Seen: 2026-11-08, once in CI's `build` job, on PR #34, which changes only the palette. Found later by reading CI logs,
  not at the time.
- Evidence: it failed with "timed out waiting until the main frame reported its edit" after 16 s. The rerun of the
  failed job passed on the same head.
- Seen again: 2026-11-25, once in CI's `package` job on PR #117, at 04:38:45 UTC on 2026-11-26. Its first attempt
  failed and the rerun of the failed job, attempt 2, passed on the same head. The test is a package test, so it did not
  run in a shard job, and no shard selection applies.
- Evidence: `BrowserUnsentInputTests.swift:196` failed with "timed out waiting until the main frame reported its edit
  and its clear" after 19.049 s. It was the only failure in that job. The test passed in 0.46 to 0.70 s in the
  `package` jobs of the other three pull request runs after the sharding landed, and in the rerun. Its message now also
  names the clear, so it may come from a different wait than the 2026-11-08 sighting. That is not confirmed.
- Cause of the 2026-11-25 sighting: a race in the test. The tracker posts only when its check finds the frame's state
  changed, and its first check runs on a timer. The test typed the edit and the clear with only a script round trip
  between them. When both landed before the check ran, the field read unchanged, nothing was posted, and the wait for
  `[true,false]` timed out. Slowing the tracker's timer by 500 ms in the test failed it every time, with the same
  message.
- Fix: "Wait for the unsent-input edit report before typing the clear". The test now waits for the edit's report
  before it types the clear, and every check in it runs 500 ms late, so it cannot lean on a fast timer. Its failure
  now names what the main frame reported. The fix does not explain the 2026-11-08 sighting, whose older wait was for
  the edit alone.
- Status: fixed, awaiting clean CI runs.

### `WindowsUITests.testCommandNOpensASecondWindowWithItsOwnShell`

- Seen: 2026-11-21, once, in a full local `make test-app` run of 176 tests, the run that moved UI test waits to
  quarter-second polling. It was the only failure.
- Evidence: `UnitermUITestCase.swift:118` failed when the second window's terminal never appeared. Synthesizing Cmd-N
  took 20 s, from 0.51 s to 20.73 s, and no second window opened in the 15 s after. With the faster waits, Cmd-N went
  out about half a second after launch, once the first prompt showed and the app was frontmost. `WindowsUITests` then
  passed 30 of 30, each test 5 times, on the same tree.
- Status: unresolved. A synthesized event that stalls for seconds also shows in the `CommandPaletteUITests`,
  `ControllerRunUITests`, `ExecPaneUITests`, and `StatusBarUITests` entries above. Whether a key sent that soon after
  launch makes it likelier is not known.
- Next sighting: the kept log shows which of Cmd-N's four numbered events timed out. The app's `Recording input` line
  marks its launch. The gap from it to Cmd-N's first event says how soon after launch the key went out. The app's
  records show whether uniterm dequeued each timed-out event, and which window was key. The frontmost lines and the
  key-window lines show whether another app or a panel held the keyboard.

### `CommandPaletteUITests.testATabThatClosesWhileThePaletteShowsDisappearsFromTheList`

- Seen: 2026-11-22, once, in a full local `make ci` run on a tree that adds the Questions applet and changes no
  palette code. It was one of 5 failures of 203 UI tests.
- Evidence: `CommandPaletteUITests.swift:319` failed a bare `XCTAssertTrue`. The test passed alone right after, on the
  same tree.
- Status: unresolved.

### `MapViewerUITests.testProgramPinsReturnOnReopenAndAreAnnouncedAfterARelaunch`

- Seen: 2026-11-22, once, in the same full local run as the `CommandPaletteUITests` entry above.
- Evidence: `MapViewerUITests.swift:489` failed with "a live run shows the earlier-run segment". The test passed alone
  right after, on the same tree.
- Status: unresolved.

### `MapViewerUITests.testTheStyleSurvivesARelaunchAndAnUnknownStyleShowsStandard`

- Seen: 2026-11-22, once, in a local run of the four viewer classes and `OpenPanelUITests`.
- Evidence: `MapViewerUITests.swift:160` failed a bare `XCTAssertTrue`. Apple's TV app had started 9 s before the
  first test, from outside the run. In the same run,
  `DataViewerUITests.testLauncherOpensAnEmptyViewerAndItsOpenButtonLoadsAFile` failed with TV frontmost and uniterm
  in the background. The next two passes of the same classes passed 98 of 98.
- Suspected cause: another app took the front during the test. Not confirmed.
- Status: unresolved.

### `BrowserHungProcessTests.testClosingASpinningTabEndsItsProcessWhenTheBoundRunsOut`

- Seen: 2026-11-21, once, in the first CI `package` run of #91, which changes only a UI test and this file.
- Evidence: it failed at `BrowserHungProcessTests.swift:178`, "timed out waiting until the closed tab's process ends",
  and at line 294, where the signal log was empty: `[] is not equal to [12101]`. So the watch sent no signal.
- Suspected cause: the test gives the spinning page 0.3 s of real time, and the watch signals only a page that used at
  least half a core over it. On a loaded runner the page can get less, and the watch then rightly sends nothing. Not
  confirmed.
- Measured before the change: 2026-11-25, on a 14-core Apple silicon Mac. The test recorded the watch's two live
  readings. It also read the closed process's scheduling state at the close and at the fire.
  - Over the test's 0.3 s window, the watch read a share of 0.989 of a core on the idle machine. With a busy loop per
    core it read 0.966 for 14 loops in the test process, 0.987 for 14 separate processes, and 0.997 for 42 of them.
  - Over a 10 s window, the product's bound, it read 0.9999 idle, 1.000 with 14 loops, and 0.9994 with 14 processes.
  - In every run, at the close and at the fire, `proc_pidinfo` read the task's priority as 31 and its spinning
    thread's as 47. `getpriority(PRIO_DARWIN_PROCESS)` read 0, so Darwin did not run it in the background. Its Darwin
    role read UI focal. In three loaded runs, the thread's current priority read 0 at the close, before its loop had
    used the core. It read 47 at the fire.
  - No run read a share under half a core, and no priority dropped after the close. The loops ran at default priority,
    below the page's 47. Even 42 loops at user-interactive QoS in the test process left the page 98% of a core. The CI
    failure did not reproduce, so its cause stays unconfirmed.
- Change: UTERM-046 M1, in "Feed the closed-tab browser tests a derived busy sample". The closed-tab tests read the
  page through a sample derived from the live one. It keeps the live start time, time taken, and nil for a process
  that is gone. Only the processor time is replaced, by the time taken, so the page always reads as one full core. The
  tests fire the bound right after the close, with no window. A reading no later than the one before it fails the
  test, so a skipped watch cannot pass a test that expects no signal. The live-sample test now checks its units
  against independent readers instead of timing a spinning page.
- After the change, the class passed 9 of 9 on the idle machine, with 14 and with 42 busy loops in the test process,
  and with 14 busy processes. The failure never reproduced locally, so the test pins the fix, not the bug.
- Status: unresolved. It stays under Potential until it meets the closing rule in the Rule section.

### `BrowserUITests.testCommandLFocusesTheAddressBar`

- Seen: 2026-11-22, once, in a full local `make ci` on a tree that adds the Questions applet and changes no browser
  code.
- Evidence: `BrowserUITests.swift:55` failed a bare `XCTAssertTrue`. The test passed 3 of 3 alone right after, on the
  same tree.
- Status: unresolved.

### `ImageViewerScrollTests.testScrollMovesTheImageTheWayAScrollViewMovesItsDocument`

Earlier fix: "Wait for the reference scroll view to move in the image viewer scroll test"

- Seen: 2026-11-08, once in CI on a PR that changed no image viewer code.
- Evidence: the first case, a precise scroll of 0,40, failed "no oracle". The reference scroll view had not moved, so
  the test also read the image's correct pan as wrong. Run alone, it failed 1 of 20 before the fix.
- Cause: a fresh scroll view applies its first scroll on a later run loop pass, not inside `scrollWheel(with:)`. The
  test ran the run loop for a fixed 0.05 s and then read the scroll view once. Under load, that pass had not run yet.
  With no wait at all, the test failed every time, on that first case only. The image viewer itself was right.
- Fix: the test now runs the run loop until the scroll view leaves its starting point, with a two-second bound. A scroll
  view that never moves still fails the "no oracle" check. After the fix, it passed 20 of 20 alone.
- Seen again: 2026-11-22, once, in a local `make ci-package` of a batch that changes only a script host test. The
  first case of the 0,-40 precise scroll failed "no oracle", as before the fix: the reference scroll view had not
  moved within the two-second bound. The test then passed 20 of 20 alone on the same tree.
- Seen again: 2026-12-01, twice. Once in CI `package` attempt 4 of #158, which changed only `docs/scripting.md`.
  Once in the local `make test-package` that checked the browser download batch before its push. Both failed the
  first case, the 0,40 precise scroll, with "no oracle". The class passed alone right after the local failure, and the
  CI rerun passed.
- Seen again: 2026-12-04, in CI `package` attempt 2 of #172, run 47410042329, at `ImageViewerScrollTests.swift:117`,
  "no oracle", in the same job as a typed-text failure. #172 changes only the UI-test input recorder.
- Status: unresolved. The earlier fix does not cover this sighting. "Say whether the scroll test's oracle moves
  after its bound" makes a "no oracle" failure keep polling for up to 10 s more, then say whether and when the
  reference scroll view moved, which screen held its window, and whether the main display slept. The case fails
  either way.
  - A move soon after the bound means the scroll view's later pass ran late on a loaded runner.
  - No move at all, with no screen or a sleeping display, points to a scroll that waits on the display.
- Checked: 2026-12-05, locally. Every earlier loop ran the test alone, and every local sighting came inside a larger
  run. So the whole `ImageViewerAppletTests` target ran 10 times in a row, 202 tests each, under `caffeinate`. All 10
  passed. The class's own order does not produce it.
- The 2026-12-04 CI failure printed the plain "no oracle" message, so its head predates the report above. No sighting
  carries the report yet. It waits on the next one.

### `ShortcutOwnershipUITests.testARemapOntoAnAppletKeyWinsAndWarnsOnce`

- Seen: 2026-11-25, once, in the first CI `app` run of #109. That PR changes map, viewer, browser, and terminal tab
  code, and no palette or shortcut code.
- Evidence: `ShortcutOwnershipUITests.swift:132` failed: the palette never went away after Escape. Synthesizing
  Escape took 5.09 s, from 1.80 s to 6.89 s into the test, where Cmd-T took 0.16 s. Its check for interrupting
  elements took 0.25 s, against about 0.03 s for every other event in the test. After the stall, the palette check
  answered every 0.57 s until the wait ran out at 17 s, so the app was not hung. The whole class then passed 7 of 7
  locally on the same head, the rerun of the CI `app` job passed, and the test passed 50 of 50 alone locally with
  `-run-tests-until-failure`.
- Seen again: 2026-11-25, in a local run of the test alone with `-test-iterations 15 -run-tests-until-failure`. Three
  of nine iterations stalled. Escape took 15.2 s in the sixth and Cmd-T 5.1 s in the seventh, and both passed. In the
  ninth, Cmd-T took 10.1 s and the test failed at `ShortcutOwnershipUITests.swift:129`, "the remapped key did not
  win". `testmanagerd`'s log for the ninth shows Command down and Command up confirmed within milliseconds, and the T
  down and T up each "confirmed implicitly by confirmation delay timeout of 5.00s". uniterm sent `testmanagerd` other
  event notifications about every 8 ms through those 10 s, so its event loop ran. In the seventh, Command down timed
  out and the T events were confirmed.
- Reruns: 2026-11-25, 45 local runs of the test alone on the same machine, with UTERM-060's in-app record built. None
  stalled, and `testmanagerd` logged no confirmation timeout. With recording on, 15 ran as separate
  `make test-app-select` runs and 15 as one run of `-test-iterations 15`. With recording off, 15 more ran as one run of
  `-test-iterations 15`. The earlier run stalled in 3 of 9 iterations, so the rate fell in both conditions. These runs
  cannot show whether recording changes it. No T event went unconfirmed, so whether uniterm records one stays open for
  the next sighting.
- Suspected cause: XCTest sends each key as numbered events and waits up to 5 s for the app to confirm each one. Each
  stall is that window running out for one or more events, and the effect of an unconfirmed key never came. Escape
  closes the palette only through its field's `cancelOperation`, and the palette sets that field as first responder
  before Cmd-T returns. This matches the stalled single events in the `CommandPaletteUITests`, `StatusBarUITests`, and
  `WindowsUITests` entries. Not confirmed: why the events went unconfirmed. The CI run kept no `testmanagerd` log.
- Status: unresolved. Since "Name the class of each window the input recorder sees turn key", the kept log names the class
  of the window that took the keyboard. "Record the bundle of each window that takes the keyboard" adds the bundle of each window that takes or gives up the keyboard. uniterm's own windows name the app. A window
  from a system framework names that framework, which says what showed it.
- Next sighting: the kept log shows which of the stalled key's numbered events timed out. The frontmost lines and the
  key-window lines show whether another app or a panel held the keyboard. For each timed-out event, the app's records
  show whether uniterm dequeued it, and which first responder held the keyboard then. UTERM-060 M5 reads this entry's
  next Cmd-T stall. It records here whether uniterm recorded the unconfirmed T events.
- Seen again: 2026-12-01, once, in CI `app (2)` attempt 1 of #151. That PR changes no shortcut or palette code. The
  test did not run first in its shard. `ShortcutOwnershipUITests` started after `ScriptRunUITests`. It failed at
  `ShortcutOwnershipUITests.swift:132`, the palette still showing after Escape, as in the first sighting. The rerun of
  the failed jobs passed.
- Evidence for the 2026-12-01 sighting, from the kept log of shard 2, read on 2026-12-04. This is not a Cmd-T stall.
  No event went unconfirmed. The log holds no "confirmed implicitly by confirmation delay timeout" line in the test.
  The Command down, T down, T up, and Command up were events 4501 to 4504. Each was confirmed by AX Notification
  within 2 to 96 ms. uniterm, pid 13531, recorded each one, with `source_userdata` 4501 to 4504. The first responder
  was the terminal surface for the first two and the palette's text view for the last two. The palette appeared, and
  `window_became_key` for window 444 came at 04:46:17.876.
- Evidence: Escape was events 4505 and 4506, Key 53 down and up, sent at 04:46:18.197. `testmanagerd` logged each as
  "confirmed by AX Notification" within about 20 ms. Neither confirmation came from uniterm. Each followed
  `NSAccessibilityEventProcessedNotification` from `{pid=13552}`, a process `testmanagerd` set up AX for at
  04:46:18.177, after the Cmd-T. The log names no process or bundle for pid 13552, so its role is unknown. Each
  notification was followed by "state source ID and source process ID do not match ... ignoring". Every one of the
  four T confirmations came from `{pid=13531}`, the uniterm process, with its record logged just before. So the
  Escape confirmations are not proof that uniterm received the key.
- Evidence: there is no `input-recording` line for either Escape event. The uniterm process, pid 13531, wrote no line
  after 04:46:17.876, while `testmanagerd` logged 263 lines after the Escape and before the issue mark at
  04:46:28.521. The log holds no quarantine line for pid 13531, though it holds one for each of three other uniterm
  pids in the same shard. That run's head holds "Keep the log's quarantine line in the kept UI test log". By the
  rule above, AppKit never dequeued the Escape. It stays unknown why. The log cannot show whether the quarantine line
  itself is ever lost.
- Possible lead, 2026-12-30: the same symptom repeats in the test VM after a test that ends in full screen. There, most of
  the notifications came from `ThemeWidgetControlViewService`, an AppKit helper. Whether pid 13552 was that helper, or a
  full-screen test ran before this one, was not checked. See
  `spec/bugs/20261230-a-full-screen-test-makes-the-next-ui-tests-lose-keys.md`.
- Evidence: the frontmost lines show Finder at the test's start and uniterm activated at 04:46:16.412, with no later
  activation. The key-window lines show window 431 became key at 04:46:16.721 and window 444 at 04:46:17.876. No
  `window_resigned_key` followed, so no other app or panel took the keyboard.

### `DataViewerUITests.testLauncherOpensAnEmptyViewerAndItsOpenButtonLoadsAFile`

Fixed by: "Wait for the app to be frontmost before UI tests type, and paste open-panel paths"

- Evidence: alone, it failed 1 of 6 at `waitForExistence` on the launcher after Cmd-D. The key never took effect.
- Evidence: in a full suite, it failed at the go-to field check. The typed temp path had become a neighbouring
  container's path. The `dev.uniterm.app.UITests.xctrunner` component turned into `dev.uniterm.UITests.xctrunner`.
- Cause of the first failure: the test sent Cmd-D before the app was frontmost. A synthesized key event goes nowhere
  then. The app never deactivates itself, so the race is in the test.
- Cause of the second failure: the open panel's go-to field autocompletes each path component while text is typed.
  Sibling folders that share a prefix make that rewrite the path.
- Fix: `waitForTerminal` now waits for the app to be frontmost, and activates it once if it is not. The test pastes
  the path instead of typing it, so the field has no keystrokes to autocomplete. It still checks the field's value.
- Seen again: 2026-11-26, once, in a full local `make test` run of 213 UI tests on `agent/petunia`, at "Say
  UTERM-061's stable palette list has landed". It ran mid-class in `DataViewerUITests`, not first.
- Evidence: `UnitermUITestCase.swift:546` failed after 36.7 s with "the panel never selected sales.csv. The app is in
  the background. The frontmost app is Google Chrome". That is a later wait than either earlier failure. The kept log
  shows event 177863, a Shift key down at 15:01:18, confirmed only by the 5 s timeout. The frontmost lines show Google
  Chrome activating at 15:01:30 and 15:01:46, Finder at 15:01:49, and Chrome again at 15:01:51. Whether a person or the
  run caused those activations is not known. The test passed alone right after, on the same tree.
- Status: unresolved. The sighting moves this entry back from Fixed.

### `LaunchServicesOpenUITests.testADeniedOpenFromAnotherProgramOpensNothingAndSaysSo`

- Seen: 2026-11-26, once, in the same full local run as the `DataViewerUITests` sighting above. It ran mid-class, not
  first.
- Evidence: `LaunchServicesOpenUITests.swift:57` failed after 33.7 s with "the question never reached the panel". The
  Pending Requests panel opened, and its table showed no row within 30 s. The kept log shows no event confirmed only by
  timeout during the test. The frontmost lines show only uniterm activating, under two process ids that alternate:
  96726 and 31876. No other app took the front. Neither process was alive after the run. The test passed alone right
  after, on the same tree.
- Suspected cause: unknown. One reading is that the open from another program reached the other uniterm process. That
  is not traced.
- Status: unresolved.

### `LauncherUITests.testEscapeClosesTheEmptyPane`

- Seen: 2026-11-27, once in CI, in shard 1 of PR #123's first attempt. That PR changed only `run-swift-tests.sh` and
  `test-ci.sh`, which the UI tests do not run. It ran mid-class, not first. The shard's selection was
  `InputRecordingProofTest LaunchServicesOpenUITests LauncherUITests LayoutUITests MapViewerUITests OpenPanelUITests
  PaneControlUITests PaneTreeUITests PendingRequestsUITests PresentationUITests QuestionsUITests`, 68 tests.
- Evidence: `LauncherUITests.swift:104` failed when the launcher never went away after Escape. Cmd-D opened it, and
  its Escape's "Synthesize event" step took 5.12 s, the length of XCTest's confirmation timeout. So the Escape key event
  went unconfirmed. uniterm was frontmost, activated at the test's start. The shard's kept log was not read, so it is
  not known whether uniterm took the event.
- Suspected cause: the lost-key pattern of the entries above.
- Status: unresolved. Like the `ShortcutOwnershipUITests` entry, the Escape went out just as a text field took
  focus. The next sighting's kept log names the class, and since "Record the bundle of each window that takes the
  keyboard", the bundle of each window that takes or gives up the keyboard. uniterm's own windows name
  the app. A window from a system framework names that framework, which says what showed it.

### `BrowserPageUITests.testTheDownloadSegmentShowsTheNamePercentAndCountLight`

- Seen: 2026-11-28, once, in a full local `make test` run of 280 UI tests on `agent/petunia`, at "Finish the UTERM-023
  M2 session report". It was test 8 of 280, 1 min 33 s into the run. It ran after
  `testTheDownloadSegmentShowsTheNamePercentAndCountDark`, not first in its class. The same six tests passed together in
  a rerun with `make test-app-select`, 82 s.
- Evidence: `BrowserPageUITests.swift:107` failed with "no launcher" after Cmd-D. uniterm was the frontmost app, pid
  63868, and `terminal` held the keyboard.
- Evidence: the kept log shows events 615395 and 615396, Key 2 down and Key 2 up, both "confirmed implicitly by
  confirmation delay timeout". Key 2 is D. The Command key down, event 615394, was confirmed and recorded. Key 2 down
  went out at 21:23:01.349 and the pair cost 10 s.
- Evidence: no `input-recording` line exists for either event. The log holds no quarantine line for pid 63868. So AppKit
  never dequeued the D.
- Evidence: the frontmost lines show uniterm activated at 21:23:00.034, Mattermost at 21:23:02.391, uniterm at
  21:23:03.877, WezTerm at 21:23:05.558, and uniterm at 21:23:07.708. The `window_resigned_key` at 21:23:02.390 and the
  `window_became_key` at 21:23:03.869 match the first two. The key window was back at 21:23:07.693.
- Evidence: events that do not come from `testmanagerd` carry `source_pid=0`. In this test the log holds 267 such
  `mouseMoved` records, 3 `flagsChanged`, and a `leftMouseDown` at 21:23:07.678 on the terminal view. That click came 15
  ms before the key window returned. It also held a `leftMouseUp` at 21:23:11.611. A second click came at 21:23:16.044.
  The test's own events never click.
- Suspected cause: unknown. The D arrived 1.3 s after uniterm was activated and while it held the key window. It was
  never dequeued. Something outside the run changed the frontmost app over the next 6 s. Whether a person caused it is
  not known. The same pattern shows in the `LauncherUITests.testCommandTwoPicksProgramModeAndFocusesTheCommandField` and
  `MapViewerUITests.testRightClickAddsAPinThatUndoesAndSaves` entries below, and the
  `TabsUITests.testClosingATabRunningSomethingAsksFirst` entry.
- Checked: no entry names this test. The class has none. No uniterm crash report and no `ExcUserFault` file appeared in
  `~/Library/Logs/DiagnosticReports` between 21:21 and 21:53. The result bundle's `frontmost-record.txt` matches the
  log's frontmost lines.
- Status: unresolved.

### `ImageViewerUITests.testScrollMovesAZoomedImageTheWayATableMoves`

- Seen: 2026-11-28, once, in a full local `make test` run of 280 UI tests on `agent/petunia`, at "Finish the UTERM-023
  M2 session report". It was test 95 of 280, 11 min 19 s into the run. It ran after
  `testLauncherOpensAnEmptyViewerAndItsOpenButtonLoadsAnImage`. The rerun with `make test-app-select` passed it.
- Evidence: `ImageViewerUITests.swift:519` failed with the first visible row "12" before and after a wheel of +100. The
  test parks the table with a wheel of -600 and one of +300. It then reads the first visible row, sends +100, and reads
  again. The table is the data viewer's.
- Evidence: the three wheels went out at 21:32:58.0, 21:33:02.7, and 21:33:10.5. No event went unconfirmed. Wheels are
  sent without waiting for confirmation. The first two wheels ran while uniterm was frontmost. 10 of the first wheel's
  28 events and 5 of the second's 14 have `input-recording` lines. AppKit merges scrolls, so the rest prove nothing.
- Evidence: the third wheel has 4 events, 628034 to 628037, and none has a record. That also proves nothing alone. But
  WezTerm took the front at 21:33:08.789 and Messages at 21:33:09.818. The `window_resigned_key` came at 21:33:09.101.
  The wheel went out 0.7 s after Messages. uniterm was not frontmost for it. The `frontmost-record.txt` agrees with the
  log.
- Evidence: one `mouseMoved` and one `flagsChanged` came from outside `testmanagerd`, at 21:33:00.469 and 21:33:07.941.
  The log holds no quarantine line for pid 69158.
- Suspected cause: the third wheel went out after uniterm lost the front. Whether that stopped the table moving is not
  proven. The wheel goes to whatever is under the pointer, and the log shows no record of the three events either way.
  Whether a person caused the activations is not known.
- Checked: no entry names this test. `ImageViewerScrollTests.testScrollMovesTheImageTheWayAScrollViewMovesItsDocument`
  is a unit test with a different symptom. The `LauncherUITests.testAShortPaneKeepsTheFilterBoxAndScrollsToTheLastEntry`
  entry is the nearest wheel failure.
- Status: unresolved.
- Seen again: 2026-11-29, in the full local `make test-app` run of 281 tests for the UTERM-070 row review. This time
  the image half failed, at `ImageViewerUITests.swift:547`: "a scroll of +100 left the center green at 127". UTERM-070
  M2 had reworked the image viewer's loading, though not its scrolling. Rerun alone on the same tree, it passed.
- Seen on CI: 2026-12-04, twice, in UI shard 1 of PR #162's runs 47268707039 and 47285727590. Both times the test
  passed every assertion but ran past XCTest's 1-minute allowance, 60.4 s in the second run. It was not first in its
  shard job. The shard's selection names `ImageViewerUITests` among its classes. Earlier CI runs passed it in 43.2 s
  and 51.5 s, so the allowance had little room.
- Measurement: every XCUI lookup of "main-window" took 2.0 to 2.5 s on CI. Each wheel looks the window up four times,
  so each of the three table wheels cost 8 to 10 s. The table snapshot took 4.7 to 5.5 s. A lookup of the scroll view
  took 0.02 s. The window and the table cost that much because their subtrees hold the table's 2000 rows. The two
  launches took 1.1 s and 1.6 s. One run of the test is the observation, and it took most of the old 60 s wait.
- Fix: "Cut the image scroll test's table to 200 rows and give it 120 seconds". 200 rows still leave the wheels room
  to move without reaching an end. The test launches the app twice, so it gets the suite's 120-second ceiling, as
  `MessageHistoryUITests` does. The local failures above are a separate symptom, and this fix does not address them.

- Seen again: 2026-12-04, once, in the full local `make test-app` run of 308 UI tests that closed the `/work-queue` run for UTERM-065, UTERM-066 M1, and UTERM-055 M1. That run changed no image or data viewer code.
- Evidence: `ImageViewerUITests.swift:651` failed with "XCTUnwrap failed ... no visible row".
- Checked: it passed alone with `make test-app-select` on the same tree. A passing rerun proves nothing.
- Next sighting: "Describe the table snapshot when the scroll test finds no visible row" makes the failure name the
  frame the rows were checked against, the scroll view's frame then, and the snapshot's first rows with their frames.
  Rows outside a stale frame mean the frame was read before the pane settled. No rows at all mean the table had not
  loaded.

### `LauncherUITests.testCommandTwoPicksProgramModeAndFocusesTheCommandField`

- Seen: 2026-11-28, once, in a full local `make test` run of 280 UI tests on `agent/petunia`, at "Finish the UTERM-023
  M2 session report". It was test 106 of 280, 12 min 43 s into the run. It ran after
  `testASplitStartsInTheDirectoryOfThePaneItCameFrom`, not first in its class. The rerun with `make test-app-select`
  passed it.
- Evidence: `LauncherUITests.swift:115` failed a bare `XCTAssertTrue`. That is the launcher's first appearance after
  Cmd-D, not the Cmd-2 step.
- Evidence: the kept log shows events 629686 and 629687, Key 2 down and Key 2 up, both "confirmed implicitly by
  confirmation delay timeout". They went out at 21:34:10.190 and 21:34:15.265. The Command key down, event 629685, was
  confirmed and recorded. Command up, event 629688, was recorded too.
- Evidence: no `input-recording` line exists for either event. The log holds no quarantine line for pid 69840. So AppKit
  never dequeued the D.
- Evidence: the test started with Messages frontmost. uniterm activated at 21:34:09.784, Messages at 21:34:12.621, and
  uniterm at 21:34:14.838. The `window_resigned_key` at 21:34:12.629 matches the Messages activation. The
  `window_became_key` at 21:34:14.836 matches the return. A `leftMouseDown` with `source_pid=0` hit the terminal view at
  21:34:14.828, 8 ms before the key window returned.
- Evidence: the test had 234 `mouseMoved` records with `source_pid=0`.
- Suspected cause: unknown. It shares the pattern of the
  `BrowserPageUITests.testTheDownloadSegmentShowsTheNamePercentAndCountLight` entry above. Both lost the D after the
  Command key, both saw another app take the front, and both regained it at a click from outside the run.
- Checked: no entry names this test. `LauncherUITests.testEscapeClosesTheEmptyPane` has an unconfirmed Escape in the
  same class, but its shard log was not read. No uniterm crash report appeared.
- Status: unresolved.

### `MapViewerUITests.testRightClickAddsAPinThatUndoesAndSaves`

- Seen: 2026-11-28, once, in a full local `make test` run of 280 UI tests on `agent/petunia`, at "Finish the UTERM-023
  M2 session report". It was test 136 of 280, 15 min 31 s into the run. It ran after
  `testQuittingAnEditedMapAsksEvenWhenNothingRuns`, not first in its class. The rerun with `make test-app-select` passed
  it.
- Evidence: `MapViewerUITests.swift:298` failed with "Cmd-Z did not undo". The test right-clicks, picks "Add Pin Here",
  sees `pins=4 edited`, then presses Cmd-Z and waits 10 s for `pins=3`.
- Evidence: the kept log shows events 632467, 632468, and 632469 all "confirmed implicitly by confirmation delay
  timeout". They are Key 6 down, Key 6 up, and Command up. Key 6 is Z. The Command down, event 632466, was confirmed and
  recorded. Key 6 down went out at 21:37:00.437.
- Evidence: none of the three has an `input-recording` line. The log holds no quarantine line for pid 71614. So AppKit
  never dequeued the Z.
- Evidence: uniterm was frontmost from 21:36:58.210. WezTerm took the front at 21:37:06.996. The key window events
  differ from the entries above. The `window_resigned_key` at 21:36:59.923 was window 245207, the menu. No window became
  key until 21:37:04.102, when a `leftMouseDown` with `source_pid=0` hit the map's chrome view. The Z went out in that 4
  s gap, at 21:37:00.437.
- Evidence: the test had 301 `mouseMoved` records with `source_pid=0`.
- Suspected cause: unknown. The map window was not key when the Z went out. The log does not say why. A click from
  outside the run made it key again. This could be the menu's dismissal leaving the app with no key window, or an
  outside input event. The log cannot tell which.
- Checked: no entry names this test. No `MapViewerUITests` entry records a lost key event. No uniterm crash report
  appeared.
- Status: unresolved.

### `MapViewerUITests.testThePinEditorAndItsGlyphPickerInBothFlavors`

- Seen: 2026-11-28, once, in a full local `make test` run of 280 UI tests on `agent/petunia`, at "Finish the UTERM-023
  M2 session report". It was test 138 of 280, 16 min 22 s into the run. It ran right after
  `testTheEarlierRunCalloutComesWithAReopenAndGoesWithANewRun`, 50 s after the entry above. The rerun with `make
  test-app-select` passed it.
- Evidence: `MapViewerUITests.swift:787` failed with "the callout for Kite Meadow shows []". That is `select`'s 5 s wait
  after a click on the pin. The call came from the Dark flavor's `openEditor`, after the test closed Settings with
  Cmd-W.
- Evidence: no event went unconfirmed. uniterm stayed frontmost from 21:37:48.560 to the end. The log holds no
  quarantine line for pid 71975. Every `testmanagerd` event in the final 10 s has an `input-recording` line.
- Evidence: the pin click went out at 21:38:04.168 at screen point (600.0, 1009.5). Its record names `StatusBarView` as
  the hit view, not the map. The earlier map click at (600.0, 389.5) hit `MKMapView`. So the click for the pin landed on
  the status bar.
- Evidence: outside `testmanagerd`, the test had 2 `mouseMoved` records and 2 pairs of `flagsChanged`, at 21:37:58.644
  and 21:38:08.452. None carries a key.
- Suspected cause: unknown. The test took the pin's frame from a snapshot and clicked its middle. The log does not show
  whether the frame was stale after the window changed with Settings closing, or whether the pin sat under the status
  bar. This failure differs from the four stalls in the entries above and shows no lost event.
- Checked: no entry names this test. No uniterm crash report appeared.
- Status: unresolved.

### `TabsUITests.testClosingATabRunningSomethingAsksFirst`

- Seen: 2026-11-28, once, in a full local `make test` run of 280 UI tests on `agent/petunia`, at "Finish the UTERM-023
  M2 session report". It was test 231 of 280, 27 min 15 s into the run. It ran after
  `testARightClickOnABackgroundTabOpensItsMenuAndCloseOtherTabsKeepsIt`. The rerun with `make test-app-select` passed
  it.
- Evidence: `UnitermUITestCase.swift:396`, the poll in `waitFor`, failed with "Lost connection to the application (pid
  79066)" and `mach_error=10000003`. The failing wait is the first one, for "CR:42:" in the new tab's terminal.
- Evidence: the app did not crash. The log says "Target app was terminated" for pid 79066 at 21:49:12.529. No uniterm
  crash report and no `ExcUserFault` file appeared in `~/Library/Logs/DiagnosticReports` between 21:21 and 21:53. The
  folder's only recent uniterm report is `unitermkit-manifest-2026-11-28-180843.ips`, from before the run.
- Evidence: at 21:49:10.062 a `keyDown` with `source_pid=0` reached the terminal. A window of class `_NSAlertPanel`
  became key 28 ms later. At 21:49:11.962 a `leftMouseDown` with `source_pid=0` hit the alert's `action-button-1`. The
  app was terminated 0.5 s after the mouse up. The `testmanagerd` events in the test ended with the Return at
  21:48:57.639. The test sent nothing after it. So the alert was opened and answered from outside the run. What the key
  was and which button it was are not in the log.
- Evidence: outside `testmanagerd`, the test had 7 `keyDown` and 7 `keyUp` records, 7 `flagsChanged`, 2 clicks, a drag,
  and 209 `mouseMoved`. The keys came at 21:49:03.9, 04.5, 07.1, 07.8, 08.5, 08.7, and 10.06. They reached uniterm's
  terminal.
- Evidence: the typing itself also stalled. Events 648776, 648777, and 648778 were "confirmed implicitly by confirmation
  delay timeout". They are Key 15 up, Key 41 down, and Key 41 up, that is R up and the semicolon. Key 15 down was
  recorded. None of the three has an `input-recording` line. The log holds no quarantine line for pid 79066. The
  frontmost lines show Messages at 21:48:42.155, 8 ms after the R up, then WezTerm, Chrome, WezTerm, Chrome, and WezTerm
  again. uniterm returned at 21:48:53.589.
- Suspected cause: the test run was not left alone. A person's keys and click closed the app under test. The stall in
  the typing has the same shape as the entries above, with other apps taking the front. Whether the person is the cause
  of those activations is not known.
- Checked: no entry names this test. The class has none. The result bundle's `frontmost-record.txt` matches the log.
- Status: unresolved.

### `WebContentProcessTests.testAKillLogsThePidPathAndFailuresButNotAGoneProcess`

- Seen: 2026-11-29, once, in the CI `package` job of PR #147, attempt 1 of run 46232105270. Its head was "Read the
  docked palette rows in one snapshot", which changes one UI test file and no browser code. The previous head's
  `package` job passed. Not a shard job.
- Evidence: `BrowserHungProcessTests.swift:142`, `144`, and `145` failed with "a kill by id was not logged", "an
  unreached process was not logged as an error", and "a refused process was not logged as an error". Each read an
  empty list of log levels. The rerun of the failed jobs, attempt 2, passed this test.
- Seen before: in full local `make test-package` runs on 2026-11-27 and 2026-11-28, with the same signature. The
  UTERM-041 M1-M2 and UTERM-069 M1-M2 session reports record them. Again on 2026-11-29, once in a full local run
  during UTERM-019 M4, with the same empty log read. It passed in the next full run and three times alone.
- Suspected cause: the same as `20261127-reaper-log-test-reads-no-entries-in-some-full-runs.md`. The unified log
  quarantines the test process for high logging volume and drops its records. The test reads its own process's log
  entries, as the reaper test does. Not checked: CI keeps no `log show` output for the run, so the quarantine line
  cannot be looked for.
- Fix: "Run the log store tests in a test process of their own", merged in #160 on 2026-12-01. The test is now
  `WebContentProcessLogStoreTests.testAKillLogsThePidPathAndFailuresButNotAGoneProcess`. `make test-package` runs the
  log store tests in a process apart from the rest of the suite, so the suite's logging no longer counts against it.
- Status: fixed, awaiting clean CI runs.

### `ExecDriverChannelTests.testAStalledStdinFailsWithoutBlockingTheEmitter`

Fixed by: "Measure stalled emits against the same emits to a reading driver"

- Seen: 2026-11-21, once, in the first CI `package` run of PR #81, which changes no exec driver code.
- Evidence: `ExecDriverChannelTests.swift:349` failed with "emitting blocked the main thread". 40,000 emits took
  5.15 s against the test's 5 s wall-clock bound. The rerun passed this test. Locally the same emits take about 0.5 s.
- Cause: the bound timed the emits themselves, which include encoding every event. A loaded runner slows that, so
  the bound tracked the runner's speed. The transport was right: its writes run on their own thread.
- Fix: the test times 10,000 emits to a driver that reads them, then 10,000 to the stalled one, and requires the
  stalled median cost per emit, over chunks of 1,000, to stay under twice the healthy one. Both runs' 2.6 MB stay
  under the 4 MiB retained bound. So a reader that falls behind cannot get the healthy driver cut off, and the stalled
  run is measured before it fails, while emits still take the backed-up path. Unmeasured emits then pass the bound
  for the failure check. The median keeps one runner pause from counting: a 1 s sleep in each run passed. A send made
  to sleep 200 µs while more than 64 KiB waited fails it, at 344 µs per emit against 13.5 µs. The test passed 30 of 30
  with a busy loop on each of 14 cores. The new `drain` driver mode reads and discards stdin. The stall's failure is
  found among the channel ends, so the healthy channel's close cannot stand in for it.
- Seen again: 2026-11-29, once, in the CI `package` job of PR #147, attempt 1 of run 46232105270. Its head was "Read
  the docked palette rows in one snapshot", which changes one UI test file and no exec driver code. The previous head's
  `package` job passed. Not a shard job.
- Evidence: `ExecDriverChannelTests.swift:435` failed with "an emit to a stalled driver took 5.472993850708008e-05 s,
  against 2.4493932723999023e-05 s to a reading one". The bound is twice the healthy cost, 4.9e-05 s. The rerun of the
  failed jobs, attempt 2, passed this test.
- Fix: "Measure stalled emits in pairs with emits to a reading driver". Each driver now hosts its own applet, and the
  test alternates chunks of 1,000 emits between them, ten pairs in all. It requires the median of the ten
  stalled-to-reading ratios to stay under 2. A runner whose speed shifts slows both chunks of a pair alike. A send
  made to sleep 200 µs while more than 64 KiB waited still fails it, at a median ratio of 10.3. The load shift itself
  is not reproduced in a test, so the test pins the fix, not the failure.
- Status: fixed, awaiting clean CI runs.

### `MessageHistoryUITests.testFocusMessageHistoryDrivesARowCursorWithRealKeys`

- Seen: 2026-11-29, once, in a local scoped `make test-app-select` run of 25 UI tests during the UTERM-047 M2
  work-queue run. It was the first test of the run. Rerun alone on the same tree, it passed.
- Evidence: `UnitermUITestCase.swift:471` failed to get a snapshot. No element matched `hasKeyboardFocus == 1`.
- Checked: the change under test reworked the status queue and budgets. It does not touch focus or the history
  panel's first responder. The test passed in the M1 run of the same class.
- Seen again: 2026-11-29, in the full local `make test-app` run of 281 tests for the UTERM-047 row review, mid-class.
  `MessageHistoryUITests.swift:208` found the cursor row nil where `pane two note 2` was expected. Every earlier
  assertion passed.
- Suspected cause: any status change while the history is open rebuilds its rows and drops the selection. Filed as
  `20261129-history-cursor-lost-on-a-status-change`.
- Seen again: 2026-12-05, in CI on the `uterm-025` branch, run 47485825289. It failed at
  `MessageHistoryUITests.swift:208`, Escape then Focus Message History then two Down presses. The cursor sat on the
  newest warning row, the first row, where the test expected `pane two note 2`. So the Down presses moved nothing, or
  a rebuild after them put the cursor back on the first row. The filed bug's rebuild would leave no cursor at all, so
  this sighting fits it only if a rebuild also resets the cursor to the first row. Not checked.
- Checked: the CI run's kept log shows both Down presses dequeued by the app, with `HistoryTableView` as first
  responder for each. So the keys reached the table, and the cursor still ended on the first row.
- Cause: every rebuild of the open history's rows cleared the table's selection, and any status change rebuilds them.
  A rebuild after both Down presses leaves no cursor, which is the 2026-11-29 sighting. A rebuild between the two
  presses clears the cursor after the first, and the second Down then selects the first row. That is the 2026-12-05
  sighting, with both keys reaching the table.
- Checked: `HistoryPanelTests.testAStatusChangeBetweenTwoDownPressesLeavesTheCursorTwoRowsDown` runs Down, a status
  change, then Down. Without the fix the cursor ends on the newest row, as in CI. Two more tests cover an arrival and
  a status change that adds no row, and each found no cursor without the fix.
- Fix: "Keep the history's row cursor on its message across a rebuild". The cursor follows its message by record ID
  after each rebuild. The bug `20261129-history-cursor-lost-on-a-status-change` is closed by it.
- Status: fixed, awaiting clean CI runs.

### `ExecPaneUITests.testASuspendedDriverAnswersNothingWhileTheUserTypesAndThenResumes`

- Seen: 2026-11-29, once, in the full local `make test-app` run of 281 tests for the UTERM-047 row review.
- Evidence: `UnitermUITestCase.swift:509`, "Return left the launcher". The trail shows each step's state staying at 4,
  from Run through Suspend Controller and Next.
- Checked: the row under test touched only the pending-request status line on this path. The line went under a
  30-second bound, with no keyboard or launcher effect.
- Status: unresolved.

### `WindowSlotUITests.testBothWindowSlotsAtEachEdgeForReview`

- Seen: 2026-11-29, once, in the CI `app (2)` shard job of PR #150, attempt 1 of run 46246492394. Its head was "Let
  programs name places by identities they were given", which does not touch the status bar or its slots. It ran first
  in its class, after `WindowChromeUITests.testWindowDragsByTopEdge`. The shard ran `QuestionsWireUITests
  ReplCapabilityUITests ReplUITests ScriptOpenUITests ScriptRunUITests ShortcutOwnershipUITests StatusBarUITests
  TabsUITests TerminalLinkUITests TerminalUITests TextViewerUITests WindowChromeUITests WindowSlotUITests
  WindowsUITests`.
- Evidence: `WindowSlotUITests.swift:271` failed with "(58.0, 661.0, 688.0, 16.0) runs into (109.0, 664.0, 18.0,
  10.0), light, bottom". The message area spanned nearly the whole bar, and the layout slot sat inside it. The frames
  were read about 0.9 s after the Bottom radio button was clicked and Settings closed.
- Evidence: the rerun of the failed jobs, attempt 2, passed it. A local `make test-app-select
  UI_TESTS='WindowSlotUITests'` on the same head passed all 3 tests.
- Suspected cause: the test reads the slot frames before the bar finishes laying out at its new edge. That would be a
  missing completion signal. It is not confirmed.
- Seen again: 2026-12-01, once, in a local full `make test-app` during the UTERM-032 M2 work-queue run. That change
  touches remembered approvals, not the status bar. The test failed at `WindowSlotUITests.swift:271` with "(410.0,
  752.0, 688.0, 16.0) runs into (461.0, 755.0, 17.5, 10.0), light, bottom". The other 288 tests passed.
- Status: unresolved. "Read the window slots again a second after they overlap" makes the failure carry a second
  read of every frame, a second after the first. The check still fails on the first read.
  - Frames that no longer overlap mean the bar was still laying out at its new edge, which is the suspected missing
    completion signal.
  - Frames that still overlap mean the bar settled with the message area across the slots, which is a layout bug.
- Seen again: 2026-12-06, once, in CI `app (2)` attempt 1 of #200, run 47623297673. That PR lands the slide alt-text
  refit in the text viewer, and touches no status bar code. It failed at `WindowSlotUITests.swift:282` with "(58.0,
  75.0, 688.0, 16.0) runs into (109.0, 78.0, 18.0, 10.0), light, top". The second read had the message area at
  (41.0, 75.0, 2.0, 16.0), with every slot in the same place as the first read.
- Checked: the slots did not move between the reads, so the bar was not still moving to its new edge. Only the message
  area changed. In the first read a message was showing, and its text frame kept the text's full width of 688 points,
  far past the area's room before the layout slot. A second later the message had cleared. All three sightings show
  the same 688-point width, which points at one message, not at the dock move.
- Suspected cause: a transient message shows while the test reads the frames, and its label's frame runs past the
  message area. It is not confirmed which message it is, or whether the label draws over the slots or is only
  clipped. "Name the status message that spans the window slots" makes the failure print the message's text, read in
  the same snapshot as its frame.
  - A message that the test's own steps post, such as one about the bar's position, would point at a missing wait for
    that message to clear.
  - A message the label draws over the slots with would be a layout bug in the message area.

### `BrowserNetworkControlTests.testAControllerContinuesMocksAndFailsHeldRequests`

- Seen: 2026-12-06, once, in CI `package` attempt 1 of #201, run 47627867431. That PR adds body transfer progress and
  an input method trace, and touches no interception code. It failed at `BrowserNetworkControlTests.swift:231` with
  the fourth fetch nil where "200:server-x" was expected, and at line 232 with 4 intercept events where 3 were
  expected. The test took 34 s. Locally it takes 0.5 s, and `make test-package-select` on the same head passed it.
- Checked: `InspectorNetworkControl.removeRule` drops the rule from the host's table and returns at once. The removal
  reaches WebKit later, through the control queue, and nothing reports when WebKit has applied it. Adding a rule has a
  ready notice, but removing one has none. So the fetch the test sends right after `remove-interception` can still be
  intercepted under the old rule. The host then reports it and holds it until the 30-second deadline continues it,
  longer than the test waits. The fourth intercept event and the nil fetch both fit this.
- Cause: a race between a rule's removal and the next request. `NetworkControlTests` reproduces it every time by
  handing the frontend a rule the host never added.
- Fix: "Continue a request held under a rule that was already removed". The host continues such a request at once and
  reports nothing, so a removal takes effect when its reply arrives.
- Status: fixed, awaiting clean CI runs.

### `ExecPackageDriverTests.testTheCopyLastsUntilTheDriversOutputEndsNotUntilItsProcessExits`

- Seen: 2026-12-06, once, in CI `package` attempt 1 of #201, run 47672865448. #201 adds traces and touches no exec
  code. It failed at `ExecPackageDriverTests.swift:494` with "the copy went with the process, not with the
  transport". The class passed locally on the same head.
- Cause: the fixture's `escaped-child` driver forked a child that calls `setsid()`, and exited at once. When the
  driver exits, the transport's wait thread sends SIGKILL to the driver's process group. A child that had not left the
  group yet died with it, its stdout ended, and the transport's end released the copy. With a 200 ms pause before the
  child's `setsid()`, the test failed the same way every time.
- Fix: "Let the escaped child leave the driver's group before the driver exits". The driver waits on a pipe until the
  child has called `setsid()`. With the same 200 ms pause, the test passed.
- Status: fixed, awaiting clean CI runs.

### `WebKitSmokeTests.testEveryCapabilityIsDrivenAndTheBuildIsRecorded`, debugger resume

- Seen: 2026-12-06, once, in a local `make test-webkit-smoke` while recording the build for the flake-traces batch. It
  failed at `DebugDrivers.swift:99` with "a resume runs the page again", and recorded `browser/debugger` as failed.
  The next run on the same tree passed.
- Cause: the driver's breakpoint sits before `count++` in the fixture's tick, and it stays set across the resume. The
  resumed tick counts once, and the next tick pauses again. The check read its baseline count after the resume, so
  when that one step had already happened, nothing moved past the baseline in the 3 s it waited.
- Fix: "Read the debugger smoke check's count while the page is paused". The baseline comes from the paused page, so
  the resumed step always counts.
- Status: fixed. The smoke suite runs only by hand, so no CI run will confirm it.

### Reopened inspector window read as the user's, in `InspectorContractTests` and `BrowserConsoleTests`

- Seen: 2026-12-06, once, in the same CI `package` job of #201, run 47627867431. Two tests in a row failed.
  `testASecondConnectDuringTheCloseOfAReopenedWindowFindsTheConnectionBusy` failed at
  `InspectorContractTests.swift:419` with "the user's Web Inspector is open on this tab" for both connects.
  `testAWindowRightAfterTheHostsOwnCloseIsClosedAgainAndTheConnectGoesOn` failed with "InvalidTransition", phase idle,
  target phase failed(deinit). `make test-package-select` on the same head passed both.
- Seen again: 2026-12-06, in attempt 2 of the same run. This time
  `BrowserConsoleTests.testManyRestartsAllComeBackReadyAndEveryStopRestoresTheExtras` failed at
  `BrowserConsoleTests.swift:727`, with restart 4 stopped for the reason `user-inspector`, and at line 738 with the
  page's extras not restored. It ran at 09:10, before `BrowserInputTests` installed the input method trace at 09:12,
  so the trace cannot have caused it. The full `make test-package` on the same head passed locally in suite order.
- Checked: `InspectorConnection.closeReopenedFrontend` decides by wall-clock time, read with `Date()` rather than the
  connection's injected clock. A window seen within two `closeSettle` periods of the host's own close, 500 ms at the
  250 ms default, counts as the host's and is closed again. Any later window counts as the user's, and the connect is
  refused with `userInspectorOpen`. WebKit shows the reused frontend's window again when its reload finishes. On a
  loaded runner that reload can finish past 500 ms. All three failures fit a reopen that came late.
- Cause: a slow runner moves WebKit's reopen past the two-settle window. A longer window would only be a longer wait,
  so the host needed a signal that tells WebKit's reopen of its own frontend from a window the user opened.
- Probe: 2026-12-06, locally, 12 failed connects in a row. In one, WebKit connected the inspector again 5 ms after the
  host's close, reloaded the kept frontend, and showed its window when the reload finished at 188 ms. In the other 11
  nothing reconnected. So the reconnect is prompt, and only the reload after it is slow.
- Fix: "Close the inspector WebKit shows again after the host's close, however late its reload ends". A guard holds only
  the reconnect to the two-settle window. The next connect waits out the reload and closes the window it shows.
  Nothing closes a window without a connect. The tests run on an injected time source.
- Status: fixed, awaiting clean CI runs.

### `ImageViewerUITests.testAScriptDrivenImagePaneShowsEachStepAndStaysUsableByHand`

- Seen: 2026-12-05, once, in CI on main, run 47476422624. It failed at `ImageViewerUITests.swift:1271` with the reply
  "step 6 done " where "step 6 done - -" was expected. Every other step matched.
- Cause: the test took the first line starting with the step's number, finished or not. The script writes each reply
  in parts, and the test read the file between them.
- Checked: with the script made to pause between the two halves of each reply, the old test failed every reply after
  the first in the same way. The pause stays in the test.
- Fix: "Read only the script's finished reply lines in the image pane test" takes only lines that end in a newline.
- Status: fixed, awaiting clean CI runs.
- Seen: a second symptom, once, in the review screenshots a tester judged on 2026-12-06. The test passed, and its
  `09-last` screenshot showed another app's window over most of uniterm's window. The other twelve were clean. A
  retake on 2026-12-05 was clean in all thirteen.
- Cause: unknown. A capture is of the screen, and no assertion reads it. A passing test dropped its
  `frontmost-record.txt`, so nothing says which app was in front.
- Tracing added 2026-12-06: `keepForReview` adds a "Review capture" line to the frontmost record, with the frontmost
  app at that moment. A test that kept a review screenshot keeps `frontmost-record.txt` when it passes. At the next
  covered screenshot, read that attachment in the run's `.xcresult`. A capture line that names another app says that
  app took the front. A line that names uniterm says a window covered it without becoming frontmost.
- Lead, not a cause: the covering window looked like a terminal's. In a full local run on 2026-12-06, the frontmost
  app at a test's start was WezTerm for 39 of the 331 tests and Chrome for the other 292. Whatever app the desktop
  last had in front is in front again between tests.
- Status: unresolved, with tracing.

### `MenuBarUITests.testChoosingARowWorksFromAnotherAppAndBringsNothingForward`

- Seen: 2026-12-06, once, in a full local `make test-app` run of 331 tests, mid-class. The change under test added
  the review capture line to `keepForReview`. This test never calls it. It failed at `MenuBarUITests.swift:646` with
  "the drop-down never opened over Finder". The other 330 tests passed.
- Evidence: the test's `frontmost-record.txt` shows Finder come forward as the test asks. uniterm came forward 4.9 s
  later, before the test's first click, and Chrome 2.3 s after that. XCTest brought Finder forward again for the
  click. uniterm came forward 3.5 s later, then Chrome 1.5 s after that, and Chrome stayed in front.
- Evidence: the kept log has four `type=flagsChanged` records with `source_pid=0` in this test, at 00:34:45.748,
  45.789, 55.622, and 55.795. Each pair came about 0.25 s after uniterm's window became key. Every modifier the run
  synthesized carries `testmanagerd`'s pid, 17272, on 1,975 records. The whole run holds two other `source_pid=0`
  modifier records.
- Suspected cause: keys pressed outside the run switched apps twice, as Command-Tab would. Not confirmed. The records
  give no key code that names Tab, and nothing says what pressed them.
- Checked: `make test-app-select UI_TESTS='MenuBarUITests PlaceholderPaneReviewUITests'` on the same tree passed all
  11 tests. That is one run, and it proves nothing about the cause.
- Seen again: 2026-12-06, once, in a full local `make test-app` run of 190 tests, 189 of which passed. The test ran
  past XCTest's 1-minute allowance and was restarted. It hung and asserted nothing.
- Evidence: Finder was activated by the test at 19:59:20.89. uniterm came forward at 19:59:29.371, 8.5 s later and
  before the test's first click, which was synthesized at 19:59:30.6. Chrome came forward at 19:59:32.10 and uniterm at
  19:59:34.40. Later activations were Finder 19:59:52.17, Chrome 19:59:53.69, WezTerm 19:59:56.61, Chrome 19:59:58.05,
  uniterm 19:59:59.71, and WezTerm 20:00:02.31.
- Evidence: each `click(at:through: finder)` cost about 20 s. It held two "Find the Application 'com.apple.finder'"
  steps of about 3 s each, then XCTest re-activating Finder and waiting for it to idle. The second click was still in
  "Wait for com.apple.finder to idle" when the allowance expired.
- Evidence: the kept log has 76 `flagsChanged` records with `source_pid=0` across the run, against 2,135 from
  `testmanagerd` (pid 17272). Two fall in this test, at 19:59:29.594 and 19:59:59.906. Each came about 0.2 s after
  uniterm became active, not before.
- Observation: in both sightings uniterm came forward on its own before the test's first click.
- Observation: the pid-0 records follow activation by about 0.2 s. They look like a modifier resync on activation.
  That weakens the outside Command-Tab suspicion above. The log line carried no key code or flags, so it could not
  tell which.
- Tracing added 2026-12-06: `flagsChanged` records now carry `key_code=N flags=0xHEX` whoever posted them. A new
  `app_became_active` line records each activation with the type of the event being handled. At the next sighting,
  read the kept log's `input-recording` lines. macOS consumes Command-Tab before any app sees the Tab, and the recorder
  logs only the runner's own key presses, so no Tab record will appear. A pid-0 Command press, `key_code=55` or `54`
  with the Command flag set, that comes before another app's activation points at a person's Command-Tab. A pid-0
  record that follows uniterm's own activation, with flags matching keys already held, is a resync. An
  `app_became_active` line with `current_event_type=none` before any such record says uniterm came
  forward with no event behind it. Compare its `at` with the frontmost record's activation times.
- Seen again: 2026-12-06 20:49, in `make test-app-select UI_TESTS='MenuBarUITests InputRecordingProofTest
  MapViewerUITests'`, the first run with the tracing. This test hung past its allowance again, and
  `testTheDropDownRendersLikeASystemMenu` failed at `MenuBarUITests.swift:455` with "the drop-down never opened". The
  kept log holds 1,465 `mouseMoved` records with `source_pid=0` between 20:48 and 20:51, some over the open drop-down,
  and pid-0 Left Command presses (`key_code=55 flags=0x100108`) at 20:49:44, 20:50:07, 20:50:36, and 20:51:19, plus a
  Right Shift. WezTerm and Chrome came forward between them. The user was typing to a session in WezTerm in those
  minutes.
- Seen again: 2026-12-06 20:53, in `make test-app-select UI_TESTS='MenuBarUITests InputRecordingProofTest'`. The kept
  log had no outside key presses and only 21 stray mouse moves. No app came forward after Finder at 20:53:25. The step
  log showed each Finder resolution taking 3.5 to 10 s. The first click finished at 32 s and the second was still
  running at 62 s.
- Cause: each `click(at:through: finder)` made XCUITest resolve `XCUIApplication(bundleIdentifier:
  "com.apple.finder")` about five times. That is the `frame` read, then "Find the Application 'com.apple.finder'"
  twice before and twice inside the synthesized click. Each resolution snapshots Finder's whole accessibility tree,
  desktop included, and took 3.5 to 10 s on this machine. That is about 26 s per click. Two clicks plus setup reach
  about 55 s against XCTest's 1-minute allowance, so the test hung out its allowance. The cost depends on how heavy
  Finder's tree is on the machine, not on the product.
- Cause, aggravating: in the 20:49 sighting a person used the machine. The mouse and the Command presses are hardware
  input, and they line up with the other apps' activations. That input only made a slow test slower. The quiet 20:53
  run disproves outside input as the main cause. The 19:59 sighting predates the key-code tracing. Its 20 s per click
  matches the same resolution cost.
- Fix: the test clicks through Calculator, whose accessibility tree is tiny, so every resolution is cheap. The claim
  and every assertion are unchanged. The test launches Calculator only when it is not running, and terminates it at
  teardown only when the test launched it. Commit subject: "Click through a light app in the menu bar test, not
  Finder".
- Status: fixed. Keep the input tracing for the other tests that still show uniterm coming forward on its own.

### `MessageHistoryUITests.testTheLossStripCountsWhatRetentionDropped`, now split by flood

- Seen: 2026-11-29, twice in local scoped runs during the UTERM-047 work-queue run. The first, "the shell never
  finished posting", came while another build ran on the machine. The second, "the shell never finished its notes"
  at `MessageHistoryUITests.swift:485`, was the test's first two-note step, which needs 3 seconds of a 30-second wait.
  Each passed in the next run, and alone.
- Checked: a post from a bound terminal session does dictionary lookups and builds a label, with no process
  inspection, so the status budget does not slow the posting step. A two-note step that never finishes points at
  the typed command not reaching the shell.
- Seen again: 2026-12-01, in CI `app (1)` attempt 2 of #155, which changes no UI or message history code. It ran past
  XCTest's 2-minute allowance and was ended as hung, after the loss strip had shown. Each element query took about
  5 s on that runner, from 82 s into the test onward. The other 42 tests in the shard passed after the restart.
- Seen again: 2026-12-04, in CI `app (1)` attempt 1 of #174, run 47420097000, which lands UTERM-030's slides and no
  message history code. It again ran past the 2-minute allowance after the loss strip showed, with element queries
  taking about 5 s each from 85 s into the test.
- Checked: 2026-12-05, locally, on an idle machine. One existence query took 0.04 s before the 450-post flood and 1.1 to
  1.4 s after it, in both appearances. So the flood's rows alone make each query about 30 times slower. A runner about
  4 times slower than this machine reaches CI's 5 s.
- Seen again: 2026-12-05, in CI `app (1)` of #180, run 47485825289. Both appearances ran past the 2-minute
  allowance, with element queries taking about 4.5 s each from 17 s into the test.
- Checked: 2026-12-05, locally. Walking the window's accessibility tree inside the app took 3 ms with 500 rows and
  built no extra row views. So the cost is XCUITest's snapshot of the rows, not the app. Queries made while a pane
  filter narrows the list ran in 0.05 s. The old test made about 24 queries across all 500 rows after its two floods.
  At CI's 4.5 s each, that alone is past the allowance.
- Cause: one test held both floods and read each element with its own query, so its cost scaled with the runner's
  snapshot speed times about 24.
- Fix: "Split the loss strip test by flood and read the flooded history in one snapshot". Each flood runs in its own
  launch, as `testTheLossStripCountsWhatAnInfoFloodDropped` and `testTheLossStripCountsWhatAnErrorFloodDropped`, each
  with a Dark twin. After a flood, the strip's text, Acknowledge's state, and the newest row come from one snapshot of
  the panel. Every assertion stayed. Locally each test now takes 29 to 33 s, against 56 s for the old one, and about
  14 s of an error test comes after its flood.
- The split exposed a race. The old test's info-flood checks took long enough for the bar to go idle before the
  errors came. Posted at once, the errors arrive while the bar still shows the info flood's last line. An error spends
  its budget turn only once shown, so no error finds the budget spent, and the limit notice the count expects never
  comes. The light test failed this way once, reading 54 others dropped where 55 were expected. The test now waits for
  the bar's message area to clear before it posts the errors. The wait took about 6 s.
- Status: fixed, awaiting clean CI runs. Each info-flood test prints the query timings from "Time the history's
  queries around the loss strip's flood".

### `FileOpenUITests.testOpenWithSavesAPickThatCommandOFollowsAndClearsIt` and `testThePanelStartsInTheShellsFolderOrHomeWhenTheFolderIsGone`

- Seen: 2026-11-29, once each, in local scoped `FileOpenUITests` runs during the UTERM-070 M1 work-queue run.
- Evidence: the Open With test failed at `FileOpenUITests.swift:554` with "Invalid parameter not satisfying: point.x
  != INFINITY", clicking the File menu's "Open With…" item, so the menu never opened. The panel test failed at
  `FileOpenUITests.swift:264`, "the rmdir never ran", and the runner restarted after the test timed out. No uniterm
  crash report appeared.
- Checked: the change under test touches no menu and no shell input. Both passed alone on the same tree.
- Seen again: 2026-12-04, the Open With test, once, in the full local `make test-app` run of 308 UI tests that closed the `/work-queue` run for UTERM-065, UTERM-066 M1, and UTERM-055 M1. That run changed no file-open or menu code.
- Evidence: `FileOpenUITests.swift:615` failed with "clearing the pick did not route the file to the map".
- Checked: it passed alone with `make test-app-select` on the same tree. A passing rerun proves nothing.
- Status: unresolved.

### `ProcessReaperTests.testTheReaperLogsThePidPathAndFailuresButNotAGoneHelper`

- Seen: 2026-11-29, twice in full local `make test-package` runs during the UTERM-047 and UTERM-070 work-queue run.
  Neither change touched the script host or its logging.
- Evidence: three OSLog assertions at `ProcessReaperTests.swift:133-136` found no entry, such as "a kill by process ID
  was not logged".
- Checked: the test passes alone, three times out of three. Reading the log store under the full suite's load is the
  suspect, not confirmed.
- Status: unresolved.

### `QuestionsWireUITests.testADeclaredScriptAsksAFormAndReceivesTheAnswer`

- Seen: 2026-11-29, once, in the full local `make test-app` run of 281 tests for the UTERM-070 row review.
- Evidence: `UnitermUITestCase.swift:297`, "Failed to synthesize event: Timed out while synthesizing event."
- Checked: passed alone on the same tree. The run's changes do not touch the Questions wire.
- Status: unresolved.

### UTERM-019 M3 scoped runs with the screen in use (several browser and consent tests)

- Seen: 2026-11-29, in two local scoped runs of `ControllerConsentUITests`, `BrowserRemoteUITests`, `MarkerUITests`,
  `BrowserUITests`, and `BrowserPageUITests` during the UTERM-019 M3 work-queue run. The first had 5 failures and
  the second 7, a different set each time.
- Evidence: Obsidian, WezTerm, Chrome, and Messages were frontmost at many test starts. The messages were input
  failures: "the page was never requested", a click at an infinite point, a synthesis time-out, and a review that
  never showed.
- Checked: every failing test passed alone right after, 17 tests in all.
- Status: cause found. The screen was in use during the runs.

### `TerminalUITests.testCommandQAsksWhileAProgramRunsAndCancelKeepsTheApp` and `testControlFReachesTheTerminal`

- Seen: 2026-11-29, once each, in the full local `make test-app` run of 282 tests for the UTERM-019 M4-M6 row review.
- Evidence: `TerminalUITests.swift:155`, "quit never asked", and `TerminalUITests.swift:258`, "the shell never ran
  the command". Both send a key to a terminal pane. WezTerm was frontmost at each test start, as at every other test
  start in the run.
- Checked: both passed alone right after, and the whole `TerminalUITests` class passed, 12 tests. The row changes the
  main window's key-equivalent route only for synthesized browser events, which a terminal key never is.
- Seen again: 2026-12-19, in a local run of `TerminalUITests` and `ReplUITests`, in
  `testCommandQAsksWhileAProgramRunsAndCancelKeepsTheApp` alone. The kept log shows a person typing. uniterm took three
  `keyDown` events with `source_pid=0` in the terminal, one of them between the keys of the test's `sleep 300`. So the
  shell did not get that command as typed, and Cmd-Q then had no running program to ask about. Pointer moves with
  `source_pid=0` and two activations of Chrome fall in the same test. It passed 6 of 6 reruns.
- Status: the 2026-12-19 sighting is outside input, not a flake. The 2026-11-29 sightings stay unresolved, since they kept
  no such log.

### `ExecPaneUITests.testWindowShortcutsWorkWhileTheDriverStalls`, quit by outside keys

- Seen: 2026-11-29, twice in a row during the run's final review: once in a scoped run of four classes, once alone.
- Evidence: the app went from running to "Not Running" mid-flow, with no crash report. The unified log shows a
  `keyDown` with `source_pid=0` each time, 8 ms and 16 ms before AppKit logged "App termination approved". The test
  runner's own events carry its pid. So the keys came from the machine's keyboard state, not from XCUI. The log does
  not name the key.
- Checked: the uncommitted fixes then in the tree add no termination path, and the first quit came before any driver
  started. The class then passed whole, 3 tests.
- Status: cause found. Keys from outside the test quit the app.

### `HelperClientTests.testAnOversizeImageFrameIsRefusedOnItsHeader`

- Seen: 2026-12-01, once, in CI `package` attempt 1 of #153. That PR changes the image helper client's open message
  and source eviction, not how the helper starts.
- Evidence: `HelperClientTests.swift:510`. The client ended `unavailable("The image decoder could not start
  (closed).")` where the test expects `misbehaved` naming `tooLong`.
- Suspected cause: a race in `ImageHelperClient.ensureRunning`. It starts the reader thread before it sends hello.
  The test's scripted helper writes its oversize header at spawn. The reader can refuse that frame and kill the helper
  before the main thread sends hello. The send then fails with EPIPE, which reads as `closed`, so the client reports
  the helper as unable to start. Traced from the code, not confirmed by a log.
- Checked: 50 of 50 local runs of the test alone passed on #153's head. The rerun of the failed CI jobs passed.
- Cause found: under full CPU load the test failed 1 of 300 runs, on the open send rather than hello. Any send can
  lose the race to the reader's kill, and the client then reported its own ending over the reader's.
- Fix: "Report a misbehaving helper even when a send loses the race to its kill", landed on main in #155. A failed
  send leaves the ending to the reader, in the image client and the document job. Its new test makes the open send
  lose the race every time, and failed before the fix.
- Status: fixed in #155. It moves to Fixed once its clean CI runs count.

### `BrowserEventsTests.testAThousandIframesNeverPushAReplyPastTheCapOrBlockTheMainThread`

- Seen: 2026-12-01, once, in CI `package` attempt 1 on #154's second head. That head changed only
  `ProgramCaptureTests`. The test passed on the PR's first head, which had the same product code.
- Evidence: `BrowserEventsTests.swift:715`, the longest main-thread gap was 2.49 s against its 1 s bound.
- Checked: it passed on the rerun of the failed jobs. On an idle machine the longest gap was 0.33 s, and the frame
  table spent 0.67 s handling 2003 frame reports.
- Cause found: each frame report scanned the whole frame list several times on the main thread, so the flood cost
  quadratic work.
- Fix: "Index a browser tab's frame table so a frame flood never holds the main thread", landed on main in #155. On
  the idle machine the gap fell to 0.029 s and the reports to 0.05 s.
- Seen again: 2026-12-01, once, in CI `package` attempt 4 of #158, on a head that holds the fix. The longest gap was
  3.13 s against the 1 s bound. The same job failed two other timing-bound tests, so the runner was likely loaded. The
  rerun passed.
- Seen again: 2026-12-04, in CI `package` attempt 1 of #173, run 47411023062, which changes only a palette test.
  The longest gap was 2.65 s against the 1 s bound. The same job failed a map capture test, so the runner was likely
  loaded.
- Status, superseded below: unresolved. The fix did not cover this sighting. "Name the main thread's own CPU time over
  the iframe flood's longest gap" makes the next failure say how long the main thread ran during the gap. On an idle
  machine it ran 0.030 s of a 0.030 s gap.
  - Run time near the whole gap means the main thread was busy. Either uniterm's handling of the reports or WebKit's
    own work for the new frames held it, and the test does not tell those apart yet.
  - Run time far below the gap means the thread was not running: descheduled on a loaded runner, or blocked on a
    wait. Then the 1 s wall-clock bound measures the runner, not uniterm.
- Seen again: 2026-12-05, once, in CI `package` of #185, run 47514724128. #185 changes no browser code. The main
  thread was held for 2.72 s and ran for 0.35 s of it, so it was not running for most of the gap.
- Tracing: "Sample the main thread's scheduler state across the iframe flood's longest gap". A thread samples the main
  thread's state every 5 ms, and the failure message counts the samples in the longest gap that found it runnable and
  waiting. On an idle machine, 5 of 5 samples in a 0.031 s gap found it runnable.
  - Mostly runnable means the thread was ready and the runner did not schedule it. The 1 s wall-clock bound then
    measures the runner, and the bound should move to the main thread's own run time.
  - Mostly waiting means the main thread blocked on a wait during the flood. That is a hang to find, and a backtrace
    of the wait is the next step.
- Seen again: 2026-12-05, in CI `package` of #185, run 47523388233, with the new tracing. The main thread was held for
  3.03 s and ran for 0.36 s of it. All 75 samples in the gap found it runnable, and none found it waiting. The sampler
  took 75 samples where an idle machine takes about 600, so it was starved too. The runner did not schedule a ready
  main thread.
- Cause found: the 1 s wall-clock bound measured the runner's scheduling, not uniterm's work.
- Fix: "Bound the iframe flood's main-thread work and waits, not the runner's scheduling". The test now fails when the
  main thread runs for a second in one turn, or waits for about a second in one gap by the samples' share. A ready
  thread the runner did not schedule fails neither. A probe that slept 1.3 s on the main thread failed on the wait, and
  one that spun 1.3 s failed on the run time.
- Status: fixed in #185. It moves to Fixed once its clean CI runs count.

### `SlideStyleTests` refit after a resize

- Seen: 2026-12-04, in CI `package` attempt 2 of #174, run 47420097000, which lands UTERM-030. Attempt 1 passed.
- Evidence: only the three tests that resize the pane and wait for a refit failed, each at its full wait:
  `testADragOfManySizesSettlesOnTheLastOne` ("no fit ran at the last size"), `testResizingThePaneRefitsTheSlide` and
  `testTypeFollowsTheSmallerOfTheWidthAndTheHeight` ("the page never refit"). The other 17 slide tests passed in under
  4 s each. So a resize sometimes produces no fit on a CI runner. Every resizing slide test failed in that attempt,
  at different points in the job, so the runner's state in that attempt is more likely than a bad order of events.
- Checked locally on 2026-12-04: the page's only refit trigger is its `resize` listener in `viewer.js`. It coalesces
  resizes into one `setTimeout(0)` that reads the current size, so a resize during a pending fit is never lost. A
  fit for an older slide is discarded. A hidden web view still got the `resize` event, and the timer fired within
  3 ms while the page reported itself hidden.
- Lead, unproven: something on the runner stopped WebKit's page updates, so either the `resize` event never fired or
  the page never learned the new size. Reporting the page's resize count, `clientWidth` and `clientHeight`, and the
  last fit's width in these tests' failure messages would tell those apart. If the page never learned the size or
  never got the event, the host could ask the page to refit after its frame changes.
- Seen again: 2026-12-05, in CI `package` attempt 1 of #174, run 47459965423, on the batch rebased onto main. The same
  three tests failed with the same messages, and no other slide test failed.
- Tracing: "Report what the page measured when a slide never refits", added to #174. A failure in these tests now
  prints the page's resize-event count, its window and root sizes, the pane's size, and the last fit's width.
- Seen again: 2026-12-05, in CI `package` of #174, run 47468997667, with the tracing. The page saw its resize events
  and refit every time. Each fit ran at the root's size, which was 17 points short of the window in both directions:
  795x547 in an 812x564 window, 623x343 in 640x360. A legacy scroll bar is 17 points wide.
- Cause found: the slide root keeps its scroll bars on purpose, so a Mac that shows legacy scroll bars fits the slide
  17 points short of the pane. CI's runners show legacy scroll bars, at least on some runs. The tests expected the fit
  at the pane's full size, which only holds with overlay scroll bars. The earlier lead, a stalled WebKit, was wrong.
- Fix: "Expect a slide's fit inside the page's scroll bars", in #174. Each test measures the page's scroll bar gutter
  and expects the fit at the pane's size less that gutter. This WebKit ignores custom scroll bar styles, so no local
  run can show legacy scroll bars without changing the Mac's own setting. The fix pins the behavior, not the bug.
  "Ask the page to refit a slide when the pane's size changes" guarded the wrong cause and is taken back in #174.
- Status: fixed, awaiting clean CI runs.

### `ControllerRunTests.testANativeEntryThatLoadsOutsideCodeIsRefusedBeforeItRuns`

- Seen: 2026-12-04, in CI `package` attempt 2 of #173, run 47411023062, which changes only a palette test.
- Evidence: `ControllerRunTests.swift:602`, `runFolders.isEmpty` was false. The run was refused, as it should be, but
  its snapshot folder was still there when the command had exited.
- Cause found: when the load check refuses a native package, the listener sends the refusal first, and a `defer`
  removes the snapshot folder after. The command can exit, and the test can look, before the folder is gone. Every
  refusal while a snapshot is being written has the same order.
- Seen again: 2026-12-04, in CI `package` of #172, #174 and #175, all before #176 merged.
- Fix: "Remove a refused native run's folder before the command hears of it", in #176. Its protocol test failed every
  run on main and passes with the fix.
- Status: fixed, awaiting clean CI runs.

### `MapCaptureTests.testAPinInTheImageIsTheLiveMarkerAtItsPlace`

- Seen: 2026-12-04, in CI `package` attempt 1 of #173, run 47411023062, which changes only a palette test.
- Evidence: `MapCaptureTests.swift:211`, no marker pixels in either the tab or the pane capture.
- Cause found: the same as `testAMapWithNoFileStillCapturesAProgramsOwnPins`. The test waited only for the marker view
  to join the window, and MapKit shows a new marker a moment after adding it hidden. The fix in #155 missed this test.
- Fix: "Wait for MapKit to show the marker in the live-marker capture test", in #175. The race needs a loaded machine,
  so the change pins the fix rather than reproducing the failure.
- Status: fixed, awaiting clean CI runs.

### `WindowChromeUITests.testWindowDragsByTopEdge`

- Seen: 2026-12-04, in CI `app (2)` attempt 1 of #174, run 47420097000, which lands UTERM-030's slides and no window
  chrome code.
- Evidence: `WindowChromeUITests.swift:51`, the window moved 52 points for an 80-point drag, outside the 20-point
  tolerance.
- Seen: 2026-12-27, in UI shard 2 on GetMac's paid Macs, in attempt 1 of #332, run 52184065680, job 161368931716. The
  window moved 56 points for the 80-point drag, and had not moved further a second later.
- Cause found: macOS holds a dragged window for a moment as its edge reaches the Dock. The window started 42 points above
  the Dock's edge. The kept log shows it held about 40 points down while the pointer went on by about 9 more. It then
  moved again, but stayed behind the pointer until the drag ended.
- Reproduced in the test VM with the old window, where the Dock's edge was 30 points below it. One of three drags at the
  test's own speed moved 62 points. Drags at 60 and 120 points a second moved 60 to 68. A window that crossed no edge
  moved 80 points down in all 8 drags, at the same speeds. A window that crossed the screen's side was held there.
- Fix: "Drag test windows clear of the Dock and the screen's sides". Both tests that drag a window by its top edge now
  start from a small window with room on every side. The other is
  `StatusBarUITests.testTopDockedBarClearsTheTrafficLightsAndTheWindowStillDrags`, which has not been seen to fail.
- Status: fixed, awaiting clean CI runs.

### `MapCaptureTests.testAMapWithNoFileStillCapturesAProgramsOwnPins`

- Seen: 2026-12-01, once, in CI `package` attempt 2 on #154's second head. The same head's attempt 1, and the PR's
  first head, passed it.
- Evidence: `MapCaptureTests.swift:407`, no pixel near the pin's blue in either the tab or the pane capture. The wait
  for the marker view to join the window had passed, so the test did not skip.
- Cause found: MapKit adds a new marker view to the window hidden and shows it a moment later. Under full CPU load
  the test failed 12 of 60 runs, and every failure had the marker hidden at the capture. The capture rightly leaves
  out a hidden marker. The test waited only for the view to join the window.
- Fix: "Wait for MapKit to show a marker before capturing it", landed on main in #155. It also fixes the same wait in
  `testAProgramThatMayNotReadTheMapsFileIsRefusedAndAReaderGetsTheFileLayer`.
- Status: fixed in #155. It moves to Fixed once its clean CI runs count.

### `PaneTreeUITests.testClickingAPaneFocusesIt`

- Seen: 2026-12-04, once in CI `app (1)` attempt 1 of #169, run 47395310386. #169 lands UTERM-024, which adds
  controller palette commands and delivers a controller's keys from the text viewer's Markdown page.
- Evidence: `UnitermUITestCase.swift:607`, "Return left the launcher", the same helper failure as the
  `ExecPaneUITests.testASuspendedDriverAnswersNothingWhileTheUserTypesAndThenResumes` and
  `PaneTreeUITests.testVerticalFocusKeysReachUnitermFromAFocusedTerminal` entries. Those two were seen on heads that
  did not change key handling.
- Seen again: 2026-12-04, attempt 2 of the same run, at the same point.
- Evidence from the kept logs of both attempts: after Cmd-D the launcher's field took focus. About 400 ms later a
  window turned key, at the same moment XCTest sent Return, and the app never dequeued the Return. XCTest then waited
  5 s for the app to go idle. In passing tests a window also turns key after Cmd-D, but 80 ms or more before the
  Return, which then arrives. uniterm opens no window there. The recorder named the window only by number, so the PR
  "Name the class of each window the input recorder sees turn key" adds its class. A likely suspect is the input source
  indicator macOS shows beside a newly focused text field. That is not checked.
- Seen again: 2026-12-05, in CI `app (1)` of #172, run 47458505040, in
  `LayoutUITests.testQuitAndRelaunchRestoreTheSplitLayoutAndTheShellDirectory`, at the same helper line. #172 adds the
  window's class to the recorder, so this sighting names the window: about 120 ms after Cmd-D, while the Return was
  being sent, an `SPRoundedWindow` turned key and the Return never reached the app. That class turned key 10 times in
  the shard. uniterm does not define it, so it is a system window shown in the app's process when the launcher's
  field takes focus. Its owner is not identified: it is not in the text input or Spotlight frameworks a probe could
  load, and a web search found nothing.
- Seen again: 2026-12-05, in a local run of `CommandPaletteUITests` for the palette walk, not a flake. The recorder's
  kept log names the owner: class `SPRoundedWindow`, bundle `SafariPlatformSupport.framework`, level 101, frame
  312 by 237. It turned key in every test with a web view in the layout, such as a browser pane or a loaded text
  viewer. In two hover tests with a browser pane, the pointer's `mouseMoved` events carried that window as
  `event_window` while the main window stayed key, so the palette's list never saw them. The same hover tests passed
  on layouts with no web content. It is not known whether this is test-only. A real user with a browser pane open may
  meet it too. The palette walk's M2 hand check asks the user to confirm that the pointer still selects rows with a
  browser pane open.
- Status: unresolved. "Record the bundle of each window that takes the keyboard" logs the bundle, level, and frame of
  each window that turns key. The bundle is now known to be `SafariPlatformSupport.framework`. What shows it and when is
  not yet known.
- Likely cause, found 2026-12-19: the window is macOS's AutoFill panel for one-time codes. The entry for
  `CommandPaletteUITests.testClearScreenFromABrowserClearsTheOutlinedTerminal`
  holds the evidence and the fix. These sightings match it, but were not traced to the same stack. The sightings
  before #172 named no window class.

### `PaneTreeUITests.testVerticalFocusKeysReachUnitermFromAFocusedTerminal`

- Seen: 2026-12-01, once, in CI `app (1)` attempt 1 on #154's second head. That head changed only a package test. The
  test passed on the PR's first head, which had the same product code.
- Evidence: `UnitermUITestCase.swift:509`, "Return left the launcher", the same helper failure as the
  `ExecPaneUITests.testASuspendedDriverAnswersNothingWhileTheUserTypesAndThenResumes` entry. The run's kept log was
  not read. It passed on the rerun of the failed jobs.
- Status: unresolved. Like the `ShortcutOwnershipUITests` entry, the key went out just as the launcher's field took
  focus. The next sighting's kept log names the class, and since "Record the bundle of each window that takes the
  keyboard", the bundle of each window that takes or gives up the keyboard. uniterm's own windows name
  the app. A window from a system framework names that framework, which says what showed it.

### `BrowserPageUITests.testReturnOnAFocusedLinkToAnotherAppIsRefusedWithANotice`

- Seen: 2026-12-04, once, in the full local `make test-app` run of 308 UI tests that closed the `/work-queue` run for UTERM-065, UTERM-066 M1, and UTERM-055 M1. That run changed no browser or status bar code.
- Evidence: `BrowserPageUITests.swift:199` failed with "the status bar never showed the refusal". uniterm was
  frontmost, and no element had keyboard focus.
- Checked: it passed alone with `make test-app-select` on the same tree. A passing rerun proves nothing. The kept log
  for the full run is `.build/DerivedData-test/ui-test-kept-log.txt.gz`, and it was not read.
- Status: unresolved.

### `CommandPaletteUITests.testATabThatClosesWhileThePaletteShowsKeepsItsRowUntilTheQueryChanges`

- Seen: 2026-12-04, once, in the full local `make test-app` run of 308 UI tests that closed the `/work-queue` run for UTERM-065, UTERM-066 M1, and UTERM-055 M1. That run changed no palette or tab code.
- Evidence: `CommandPaletteUITests.swift:394` failed with "the closed tab's row left the open palette".
- Checked: it passed alone with `make test-app-select` on the same tree. A passing rerun proves nothing. The entry for
  `testATabThatClosesWhileThePaletteShowsDisappearsFromTheList` covers a sibling test of the same feature.
- Status: unresolved.

### `MarkerUITests.testAnOverflowedTabBarScrollsByTrackpadAndShiftAndKeepsTheSelectedTabInView`, the Shift-wheel step

- Seen: 2026-11-27 at 21:08, once, in a local scoped run of `MarkerUITests` and `TabsUITests` during the UTERM-041
  M1-M2 row review. It was not a CI run. The report does not say whether the test ran first, and it names no kept log.
- Evidence: the assertion at `MarkerUITests.swift:384`, "a wheel with Shift held moved nothing". The step is unchanged
  since "Give every tab a marker slot and mark what a live grant can act on", the commit that added it. The activity
  log showed a 4.4 s pointer settle before the wheel. The test
  sends the wheel inside `XCUIElement.perform(withKeyModifiers: .shift)`, so Shift was held through that settle.
- Checked: the same test passed in the 20:17 and 21:02 scoped runs, in the full suite of 223 tests, and at 21:20 with
  `UNITERM_WHEEL_TRACE=1`. See `spec/reports/20261127-uterm-041-m1-m2-uniform-tab-marker-slot.md` near line 245.
- Suspected cause: not traced. The tab bar scrolls by a Shift wheel only when the event carries Shift, has no sideways
  part, and has an up-and-down part. See `AppletTabScrollView.scrollWheel` in `AppletTabBar.swift` near line 496. A
  wheel that lost Shift, or that the system turned sideways, takes another path.
- What would name it: the wheel's modifier flags and deltas as the tab bar received them, and whether it reached the
  tab bar's scroll view.
  - The kept log, `.build/DerivedData-test/ui-test-kept-log.txt.gz`, already shows the `flagsChanged` records for
    Shift, `key_code=56`, around the wheel. A `scrollWheel` record names its hit view, so it shows whether the wheel
    reached the tab bar. AppKit merges scrolls, so a missing `scrollWheel` record proves nothing.
  - Since "Record a wheel's modifiers and deltas in the input log", each `scrollWheel` record carries `flags=`,
    `delta=(x,y)`, and `precise=`. A Shift wheel that reached the bar reads `flags=0x20000` with only a y delta.
    The next sighting shows whether Shift was lost or the wheel went sideways.
- Status: unresolved.

### `ExecPaneUITests.testARestoredExecPaneRunsOnlyAfterValuesAndApprovalThenDrivesTheApplet`, the value line of the launch detail

- Seen: 2026-12-08 at 15:02, once, in a local scoped run of `ReplUITests`, `ExecPaneUITests`, `TerminalUITests`, and
  `ReplCapabilityUITests`, 39 tests. The run's tree added a child guard and changed no panel code. It was not a CI run,
  so it adds nothing to N. The test did not run first. The run kept a log at `.build/DerivedData-test/ui-test-kept-log.txt.gz`
  and this entry read none of it.
- Evidence: `ExecPaneUITests.swift:116`, the assertion that the detail holds `SYNTHETIC_TOKEN=<value>`, failed right
  after the wait for the `argv[0]` line had passed.
- Checked: the test passed alone with `make test-app-select` on the same tree. A passing rerun proves nothing.
- Suspected cause: the test waited for the `argv[0]` line, then read `detail.value` a second time without waiting. A
  refresh of the panel between the two reads can change the text. The second read then holds a different state than
  the first.
- Fix made, not yet proven in CI: one wait now needs the detail to hold both the `argv[0]` line and the value, and the
  assertion is on that same wait. It adds no retry and no longer timeout.
- Status: fix made, awaiting clean CI runs.

### `CanvasUITests.testAnExportedSVGDrawsAsThePaneDoesInLight`, Save Screenshot As read as disabled

- Seen: 2026-12-23, once, in a run of 54 review tests directly on a Mac. The four `CanvasUITests` methods ran after
  `BrowserBlockingUITests`, two `BrowserPageUITests` methods, and three `BrowserRemoteUITests` methods.
- Evidence: `ScreenshotReviewUITests.swift:34` failed with "Save Screenshot As is disabled for the focused pane". The
  dark twin passed in the same run. The light test passed in a run of six tests minutes later.
- Suspected cause: unknown. `saveFocusedTabScreenshot` reads the item's `isEnabled` once, right after the File menu
  opens. The read may come before the menu validates its items, or the canvas pane may not have held the focus.
- Checked: nothing beyond the log. The failure message names neither the focused pane nor the frontmost app.
- Status: unresolved. No tracing was added.

### `PaneInspectorUITests.testNoMotionScrollPressOrReleaseReachesAMouseReportingTerminalInPickMode`, the window did not narrow

- Seen: 2026-12-23, once, in the same run. The other 22 tests of the class passed.
- Evidence: `PaneInspectorUITests.swift:92` failed with "the window (384.0, 131.0, 885.0, 640.0) still reaches under
  the panel's place (1252.0, 50.0, 460.0, 644.0)". `openPanelClearOf` asked for a width of 860, and the window stayed
  at 885 for the whole 5 s wait.
- Suspected cause: unknown. The resize drag may not have reached the window's corner, or the window may refuse a width
  under 885 with this test's layout.
- Checked: nothing beyond the log. The test was not run alone.
- Status: unresolved. No tracing was added.

### `FileExplorerUITests.testADragOfManyPickedRowsLeavesTheAppRunning`, past the time a test may take

- Seen: 2026-12-28, once, in CI `app (1)` attempt 3 of #333, run 52209512326, on a GitHub runner. The job ran shard 1 of
  3, and the test did not run first. #333 changes how files open, and not the explorer's drags.
- Evidence: "exceeded execution time allowance of 1 minute" at 60 s, on the last wait of the test. No assertion failed.
  XCTest ended the runner and went on in a new one, so the last totals show no failure.
- Cause: the test's own cost. Each lookup of an element reads the whole listing of 501 rows. The test made two drags
  and about 25 lookups. A lookup took 2 s or more in this run, and about 1 s on the test VM. The whole test took 27 and
  36 s in two runs on the VM.
- Fix: "Split the test that drags every row of a long listing". One test drags 501 files and expects the refusal. The
  other drags 500 and expects the tabs. Every check stays.
- Measured after the split, in `app (1)` attempt 2 of run 52225863240, on a slower runner: the accepted drag took 52 s
  and passed. The wait for the new tabs alone took 18 s of it.
- Second fix: "Let a drag of 500 rows take two minutes". Both tests get 120 s, as the `MessageHistoryUITests` floods
  do for the same cost of a lookup over 500 rows.
- Also changed: the two `testARefusedDragShowsAPopover...` tests took 48 and 41 s in the same job. They now set the
  theme at launch, with no lookup in Settings beside the long listing.
- N is not counted yet.
- Status: fixed, awaiting clean CI runs.

### The image viewer package tests, stuck once held folder scans had every pool thread

- Seen: 2026-12-28, once, in CI `package (1)` attempt 4 of #335, run 52281207178, on a GitHub runner with 3 cores.
- Evidence: `ImageViewerControlTests.testEndingTheGrantLeavesAUsersReloadOfAFolderADriverShowed` failed with "the user's
  Reload never ended". Then 31 more tests of that class and `ImageViewerNavigationTests` timed out, and the process
  crashed on an index in a listing that never came. The crash report shows all 3 threads of Swift's cooperative pool
  waiting at the same line of `driverShowedPartlyListedFolder`.
- Cause: the tests. A held scan blocked its pool thread until a new `Task` signalled it, and that `Task` needed a pool
  thread too. The test before leaves one held scan, and this test holds two. With 3 cores that is every thread.
- Reproduced: on the test VM, which has 6 cores, with 3 pool threads taken up. The same 11 tests of
  `ImageViewerControlTests` failed as in CI. With the fix, all 283 tests of `ImageViewerAppletTests` passed there.
- Fix: "Let a test release a held folder scan without a pool thread". `ScanHold` is signalled by the test itself.
- N is not counted yet.
- Status: fixed, awaiting clean CI runs.

## Fixed

### `PatternTests.testACatastrophicPatternStopsAtItsLimitAndStopsUsingCPU`

Fixed by: "Stop sampling other threads' CPU after a stopped pattern match"

- Seen: 2026-11-22, in the first CI `package` run of the PR that added it.
- Evidence: the process used 0.43 s of CPU in the half second after the match stopped, against a 0.15 s bound. The
  match runs on the calling thread and ends when the search returns.
- Cause: the check read the whole process's CPU. The package suite runs in one process, and an earlier test's work
  can still be running there.
- First fix: "Check the stopped pattern match's CPU per thread". The test sampled each thread's CPU over a window
  before the search and an equal one after. It failed when one thread used half the window more than its baseline.
- Seen again: 2026-11-23, twice in CI `package` runs of the PR for the palette's Control-K and Control-A keys, on one
  head. One thread used 0.27 s and then 0.43 s over its baseline, against the 0.25 s bound. That PR touches only the
  palette's key route. A `workflow_dispatch` run on main passed the same job once.
- Cause of the second failure: `search` matches on the calling thread and returns when the match stops. The calling
  thread then sleeps through the after window. So that window could only see other threads, such as a background
  worker that an earlier test left with work.
- Fix: the test drops the CPU windows. It keeps the timed-out outcome and the bounded return, which are what it proves.
  The fix's CI run and the palette PR's run after it both passed.

### `MapViewerUITests.testCommandORoutesAGeoJSONFileToTheMapAndShowsItsPins`

Fixed by: "Answer the open panel through a file in UI tests" and "Size the real open panel's waits to its query cost"

- Seen: 2026-11-08, once, in a run of `TextViewerUITests` and `MapViewerUITests` together.
- Evidence: the shared open-panel helper at `UnitermUITestCase.swift:227` failed with "no go-to-folder sheet" after
  Cmd-Shift-G. The cg server restarted while that run was going. `MapViewerUITests` then passed 8 of 8 alone.
- Suspected cause: Cmd-Shift-G sent before the open panel took key focus, as in the pane-tree entries above.
- Next sighting: the failure message now names the app's state, the frontmost app, and the element with keyboard
  focus. UI runs also wait for each other now, so a run from another session cannot share the screen.
- Seen again: 2026-11-20, once, in a run of `MapViewerUITests` alone with 10 tests. The go-to field check at
  `UnitermUITestCase.swift:379` failed. The field held the path of the test that ran just before,
  `testARestoredFileLoadsAndClearingItSticksOverARelaunch`, not this test's. The go-to sheet remembers its last
  path, so the paste never landed. The same class order then passed 10 of 10, and the test passed 3 of 3 alone.
- Suspected cause of this sighting: the paste's Cmd-V went nowhere, as Cmd-D did in the next test. Both fit a key
  sent while the app or the sheet did not hold key focus. Autocomplete is not the cause, since the field held a whole
  earlier path.
- Reruns: the whole `MapViewerUITests` class then ran 5 more times in its original order, with 11 tests each. Every
  run passed. Counting the rerun above, the class order passed 6 times after the failure.
- Seen again: 2026-11-22, in two full local `make ci` runs and one run of the five classes up to
  `DataViewerUITests` on main. Each failing test passed alone, and the next full run failed another open-panel test. The messages were "the panel never selected sales.csv" at
  `UnitermUITestCase.swift:392`, "no go-to-folder sheet" at line 368, and "Timed out while synthesizing event" on
  Cmd-Shift-G at line 365.
- Cause: every accessibility query of an element in the main window takes 1.5 to 5 s while the system's open panel
  shows, and 0.03 s once it is gone. The panel runs in another process, and each query snapshots its whole tree. The
  helper's 5 s waits held one or two queries. A wait whose first query came before the panel was ready timed out
  before its second returned. On 2026-11-22, the selection wait queried at 7.9 s and 13.1 s and failed, and Cmd-Shift-G
  took 5.1 s just to synthesize. `DataViewerUITests` passed 60 of 60 alone on main. It failed on the third pass when
  the five classes before it ran first.
- Fix: the app's open panel now answers through a file in UI tests, so the tests about what uniterm does with a
  chosen file never show the system's panel. `OpenPanelUITests` and
  `DataViewerUITests.testLauncherOpensAnEmptyViewerAndItsOpenButtonLoadsAFile` keep the real panel for Cmd-O and the
  Open button. Their waits on the panel allow 20 s, which holds several queries at the measured cost. With the hook,
  the four viewer classes and `OpenPanelUITests` passed 98 of 98 over two passes.

### `TextViewerUITests.testAnEditedFileReloadsInPlaceAndByRename`

Fixed by: "Answer the open panel through a file in UI tests" and "Size the real open panel's waits to its query cost"

- Seen: 2026-11-15, once, in the second CI `app` run of PR #49, which does not touch the open-panel helper.
- Evidence: the shared open-panel helper at `UnitermUITestCase.swift:308` failed with "the go-to-folder sheet never
  closed". The other 157 UI tests passed. `TextViewerUITests` then passed 13 of 13 alone. The same message failed
  `DataViewerUITests.testCommandORoutesACSVFileToTheDataViewer` on PR #43's first CI run. It failed
  `DataViewerUITests.testCommandOOpensAWorkbookAndTheSheetPickerSwitchesSheets` on PR #53's first CI run, which does
  not touch the helper either. The rerun passed.
- Suspected cause: Return reached the go-to-folder sheet before it accepted the pasted path. Not confirmed.
- Seen again: 2026-11-21, in the first CI `app` run of PR #80, which does not touch the open-panel helper.
  `DataViewerUITests.testCommandORoutesACSVFileToTheDataViewer` failed at `UnitermUITestCase.swift:384` with "the
  go-to-folder sheet never closed". uniterm was frontmost, and no element in it held keyboard focus. The rerun passed
  this test.
- Next sighting: the failure message now names the app's state, the frontmost app, and the element with keyboard
  focus. UI runs also wait for each other now, so a run from another session cannot share the screen.
- Cause and fix: as for `MapViewerUITests.testCommandORoutesAGeoJSONFileToTheMapAndShowsItsPins` above.

### `MarkdownViewTests.testATwentyMegabyteDocumentNeverStallsTheMainThread`

Fixed by: "Prove the Markdown parse stays in the page by the bytes the host serves"

- Seen: 2026-11-18, once, in the CI `package` rerun of PR #68. That PR changes only the CI cache step.
- Evidence: the longest gap between main run loop turns was 0.54 s, against the test's 0.5 s bound. The first
  `package` run of the same head passed this test. Locally the longest gap is about 25 ms.
- Cause: a runner pause, most likely. The host hands the page the whole 20 MB in one `didReceive`, and that costs well
  under the 25 ms local gap, so the handoff does not explain 540 ms. The test timed run loop turns, which a paused
  runner stretches. It could not tell that from a parse on the main thread.
- Fix: the test drives the scheme handler with a recording task and requires the exact document bytes. A host that
  served anything it had parsed or changed fails it, as a handler made to append a comment did. The gap bound stays,
  at 5 s, to catch a gross stall such as a host-side parse of the whole document.

### `TerminalSessionIntegrationTests.testProcessStartedEventReportsTheDirectChildInProgramMode`

Fixed by: "Wait for the child's exec of login before reading its name"

- Seen: 2026-11-21, once, in the first CI `package` run of PR #79, which changes no terminal code. Its shell-mode twin
  `testProcessStartedEventReportsTheDirectChild` failed once on main's CI on 2026-11-18, found later in CI's logs.
  Both read the name through the same helper.
- Evidence: `TerminalSessionIntegrationTests.swift:1064` failed with "the direct child is not login". The child's
  name read as `xctest`. The rerun passed.
- Cause: the test read the child's name with `sysctl` as soon as `processStarted` arrived. A child that has forked but
  not yet run `exec` on `login` still carries `xctest`'s name. The event was right to name that child.
- Fix: the test reads the name until it turns to `login`, within 10 s, then asserts it. A child that is not `login`
  never takes the name, so it still fails. The race did not reproduce locally, so the test pins the fix, not the
  failure. Both `processStarted` tests passed after the change.

### `ExecDriverChannelTests.testAnOversizeClipboardWriteIsRefusedAloneAndOneAtTheBoundArrives`

Fixed by: "Join a driver's stderr line that arrives in pieces, and show a lone partial line after a pause"

- Seen: 2026-11-15, once in a full `make test-package` run during the UTERM-007 M5 work-queue run.
- Evidence: it timed out waiting on the channel. It passed alone and with its class, in 8.5 s, and in the next full
  runs. It launches a real perl driver, so a loaded machine slows it.
- Seen again: 2026-11-17, once, in a local full `make test-package` run during the UTERM-015 M5 work-queue run, which
  touches the script listener and its wire, not the exec driver. It timed out after 15.5 s "waiting until the channel
  ends or answers both writes and the command after them". It passed alone in 0.13 s, with its class, and in the next
  full run.
- Seen again: 2026-11-17, in full `make test-package` run KE15J2 during the UTERM-015 M6 work-queue run. The history
  held `"got error"` and `"bad-argument"` as two entries, where the wait looks for the one line
  `"got error bad-argument"`.
- Cause: a product bug, not load. The driver writes that line in pieces, and the stderr ingress keeps each read as
  whole lines. When the reader wakes between the pieces, the line splits in two. See
  `spec/bugs/20261117-stderr-line-split-across-reads-shows-as-two-lines.md`.
- Fix: the stderr ingress joins a partial line with the next read, and lets a lone one go after 250 ms of quiet. The
  fixture driver writes each line in one piece, so the test does not depend on that period. A unit test that offers a
  line in two pieces failed before the fix with two lines. A channel test with the tail check turned off timed out.

### `TerminalSessionIntegrationTests.testAPendingClipboardAnswerIsStaleAfterAPolicyChangeOrAClose`

Fixed by: "Give terminal sessions their clipboard, so tests use a private one"

- Seen: 2026-11-15, once, in a local `make test-package` run during a work-queue run that touches no terminal code.
- Evidence: the test asserted that the system pasteboard held `SECRET-STALE`. It held text another session had just
  written to it. The test passed alone, and the next full run passed.
- Cause: the terminal surface read and wrote `NSPasteboard.general`, and so did the tests. Any other program that
  copied mid-run changed what the test saw. The product's clipboard policy was right.
- Fix: the terminal engine takes the pasteboard its sessions use, and the app passes the system's. The integration
  tests make their own with `NSPasteboard.withUniqueName()`, so they no longer save and restore the user's clipboard.
  A thread that wrote the system pasteboard every 50 ms failed the old test with "a stale write landed". The fixed
  test passed with the same thread running.

### `FindTests.testSearchingTheDecodedCapNeverBlocksTheMainThread`, now `testATextSearchNeverRunsOnTheMainActor`

Fixed by: "Prove the text search runs off the main actor with a gate, not a turn count"

- Seen: about ten times between 2026-11-14 and 2026-11-17, in CI and in local full `make test-package` runs. It counted
  3 to 82 main-actor turns where it expected more than 100. It passed alone each time.
- Evidence: the search ran off the main actor all along. `FindMatching.searchOffMain` is `@concurrent`. Earlier test
  classes that warmed Foundation's case-insensitive tables shifted the count, so the count tracked timing.
- Cause: the test counted `Task.yield()` turns while the search ran. That measured how long the search took and how
  busy the main actor was, not where the search ran. The product was right.
- Fix: the pane's text search is now a `@concurrent` function property, so nothing assigned to it can run on the main
  actor. The test assigns one that waits at a gate, and the main actor opens the gate only after it sees the search in
  flight. A coordinator made to search inline on the main actor fails it, with "the search never reached the pane's
  searcher". The test now searches a short document. Laying out four million characters could hold the main actor
  long enough that the gate gives up, and the gate proof does not need the size.

### `LaunchOpenCoordinatorTests`, the batch and refused-package tests

Fixed by: "Wait for the launch-open coordinator's drain instead of yielding a fixed number of times"

- Seen: 2026-11-14 and 2026-11-15, once each, in CI's package job on branches that do not touch the launch-open code.
- Evidence: `testABatchOpensOnePanePerFileAndSummarizesFailures` saw 0 of 2 folder panes open, and no failure
  message. `testAPackageIsRefusedThroughTheLaunchServicesPath` found no failure message for the refused bundle.
- Cause: the fixture's `settle()` yielded the main actor 50 times. The router finds each path's type off the main
  thread, so yielding never waited for it, and a slow runner asserted first. Tests that check that nothing happened,
  such as `testAFailedWarmOpenWithNoWindowOpensNoShell`, passed without proof the same way. `LaunchOpenApprovalTests`
  had the same flaw, with up to 20,000 yields. The coordinator itself was right.
- Fix: the coordinator keeps its drain task, and `idle()` waits for it to end. Both fixtures' `settle()` await it.
  `testASenderThatAlreadyExitedTouchesNothing` had used `settle()` to let its watcher's end report run, so it now awaits
  that task. A 300 ms sleep in the coordinator fixture's type lookup failed three coordinator tests with the CI symptom,
  then crashed the run with an index out of range. After the fix, the coordinator class passed with the sleep in
  place. The approval fixture has no such hook, so a denial made to open its files checked those tests instead. Three
  failed, so they do not pass by default.

### `ScriptReplTests.testRestoredHistoryIsNeverEvaluated`

Fixed by: "Wait for the REPL's line event before checking what the restored history did"

- Seen: 2026-11-15, once, in the first CI `package` run of PR #53, which does not touch the REPL.
- Evidence: `ScriptReplTests.swift:554` found `events.lines` empty where `["(+ 20 22)"]` was expected. The test
  passed 20 of 20 alone, and the rerun passed.
- Cause: the test read `events.lines` as soon as `42` showed on the pty. The `.line` event comes over the host's
  socket, a separate path, so it can arrive after the output. The REPL itself was right.
- Fix: the test waits until the socket reports the typed line and the end of its evaluation. The socket keeps its
  order, so a restored line that ran would be reported before that. Delaying every event in the test's recorder by
  300 ms failed the old test with the CI message, and the fixed test passed with the same delay.

### `ExecPaneTests.testAStalledDriverNeverHoldsTheMainThread`

Fixed by: "Measure the stalled-driver flood against the same clicks with no driver"

- Seen: 2026-11-15, twice, in both CI `package` runs of PR #49, at 5.47 s and 8.62 s against a 5 s bound.
- Evidence: locally the 20,000 clicks took 1.61 s with no driver and 1.72 s with the stalled one. The main thread's
  turn came 11 ms after the flood.
- Cause: the bound timed the clicks themselves, which AppKit makes cost about 80 µs each. A CI runner is several times
  slower. The driver was right.
- Fix: the test times the same clicks with no driver first, and the flood must cost less than twice that. A send made
  to sleep 200 µs fails it, at 9.8 s against 3.2 s.

### `FileWatcherTests.testChangesToOtherFilesInTheFolderDeliverNothing`

Fixed by: "Assert that a folder watch notes no neighbor's change, not one note per write"

- Seen: 2026-11-14, four times in CI's package job, in the text viewer PR and the Janet scripting PR.
- Evidence: `FileWatcherTests.swift:112` counted 2 notes where it expects 1. The test passed 10 of 10 alone.
- Cause: the test expected exactly one note for the file's own write, and a write can make two. A folder event from the
  neighbor churn can be handled after the write, so it sees the file changed. The in-place write can also raise two file
  events. The coalescer merges them, so the viewer still reloads once. The watcher itself was right.
- Fix: the test drains the watcher's queue after the churn and asserts that the churn made no note. Then it asserts the
  write made at least one. A watcher made to note every folder event fails it, with 3 churn notes. After the fix, the
  file watching tests passed 30 of 30 alone.

### `BrowserRecoveryTests.testKillingTheSelectedTabShowsTheMessageAndReloadBringsBackItsHistory`

Fixed by: "Wait for the reloaded title in the browser recovery test"

- Seen: 2026-11-07.
- Evidence: it failed once in a full `make test-package` run. Run alone, it failed 1 of 3 times. The failure read
  "127.0.0.1" where "B" was expected. A later series of 12 isolated runs did not reproduce it, so the rate there is 0 of
  12 before the fix and 0 of 7 after.
- Cause: the test waited for the reloaded page to finish loading, then read the tab title once. Reload builds a new web
  view with no title. WebKit reports the page title a moment after the load ends. Until then the tab shows the host,
  which is `127.0.0.1` on the fixture server. The product is right to show the host while the title is unknown. The
  race is in the test, which had no signal that the title had arrived.
- Fix: the wait that follows Reload now includes the title, so the assertion runs after the title has arrived.

### `WindowsUITests.testCommandWClosesOnlyTheKeyWindow`

Fixed by: "Wait for the app to be frontmost before UI tests type, and paste open-panel paths"

- Evidence: alone, it failed 1 of 6 at the foreground assertion after Cmd-W. The app state read `runningBackground`.
- Evidence: in a full suite, it failed because `echo "K:$((6*7)):"` never produced output in 20 s after a click on the
  first window.
- Cause: the state read right after a window close can lag. The test read it once. Keys sent while the app was still in
  the background went nowhere. The product has no code that hides or deactivates the app.
- Fix: the foreground assertion now waits for the state to settle, without activating the app. The same wait replaces
  the one-shot read in `testClosingTheLastWindowKeepsTheAppRunningAndCommandNOpensAgain`. `waitForTerminal` activates
  the app before the first key.

### `LauncherUITests.testAShortPaneKeepsTheFilterBoxAndScrollsToTheLastEntry`

Fixed by: "Scroll the short launcher either way the machine's wheel goes", "Settle the pointer on the launcher list before the scroll test's wheels", and "Send every UI test wheel through one settled call"

- Seen: 2026-11-15, 2026-11-18, and 2026-11-19, once each in CI on PRs that did not touch the launcher. On
  2026-11-21 it failed 5 of 10 CI `app` runs, 2 of them on main.
- Seen locally: 2026-11-20, once in 5 runs of `LaunchServicesOpenUITests`, `LauncherUITests`, and `LayoutUITests`
  together, with the same message. That run changed only the map applet and map tests. On that machine the first
  wheel goes down, so the scroll direction does not explain this sighting. Its cause is not known.
- Evidence: `LauncherUITests.swift:199` failed with "the scroll wheel did not scroll the list", with uniterm frontmost
  and the launcher's filter box focused. The failure screenshot showed the list still at its top. Waiting for the list
  to settle did not help. Locally it passed 15 of 15, and 10 of 10 with legacy scrollers forced as CI shows them.
- First suspected cause, which proved partial: the test sent one wheel of -1000 to a list that starts at the top.
  Which way that moves the list follows the machine's scroll direction setting, and CI runners differ in it. When the
  wheel went up, the list could not move. Flipping the sign to +1000 on a local machine failed the first run with
  CI's message.
- First fix: "Scroll the short launcher either way the machine's wheel goes". The wheel goes the other way when the
  first one leaves the last entry out of view. A list that scrolls neither way still fails. After that change, the
  launcher tests passed 7 of 7 locally, and 3 of 3 with the two wheels swapped.
- Seen again after that change: 2026-11-21, at `LauncherUITests.swift:209`, the assertion after both wheels. It failed
  CI on the merge of #82 into main, which carried the change, and on the first `app` runs of #83 and #87. Neither PR
  touches the launcher. #83's rerun passed. So the scroll direction is not the whole cause.
- Evidence: #83's CI step log shows both wheels sent to the launcher's only scroll view, 80 pt tall. Its screenshot
  before the wheels shows the list at its top, as expected. No screenshot was kept after them.
- Seen again: 2026-11-22, in the first CI `app` run of #90, with the new report. The focused list's scroller read 0
  before and after both wheels, and its frames never changed. The screenshot after the first wheel shows the middle
  pane's launcher scrolled to its last entry, and the one before the wheels shows it at its top. The first wheel went
  to the middle pane's list. In #83, two of seven snapshots show the focused list moved 84 pt, so a wheel can also
  land partly on the right list.
- Cause: a wheel goes to whatever is under the pointer when it is delivered, and the pointer had not yet
  reached the focused list. A wrong-pane lookup does not fit, since the same lookup gave the focused list's frame just
  before and after the first wheel. A local run that left the pointer over the middle pane first still passed, so the
  race did not show on that machine.
- Recount through 2026-11-25T05:48Z, from the first sighting on: 2 failures in 22 CI attempts up to "Wait for the
  launcher's last entry to come into view after a scroll", 4 in 20 up to "Scroll the short launcher either way the
  machine's wheel goes", and 3 in 19 up to "Settle the pointer on the launcher list before the scroll test's wheels".
  All 9 failures are wheel failures, by their message "the scroll wheel did not scroll the list".
- The lowest rate is 2 in 22, so N is 11 and the count is 33. Since the pointer change, the test passed in 23
  consecutive CI attempts through 2026-11-25T07:27:48Z. 5 of them came before "Poll UI test waits every quarter second
  instead of XCTest's second". Four `app` jobs in that span were cancelled before the test started, and two were
  skipped, so they neither count nor break the streak.
- Method: the test's own `passed` and `failed` lines in every `app` job log, by attempt. A fix is held when the tree
  CI tested holds it, which for a PR job is the merge of its head into its base.
- Recount through 2026-11-26T05:25:54Z: 10 more clean CI attempts, in 9 runs, so the streak since the pointer change
  reached 33. Six ran the full UI suite in one `app` job, where the test was the 82nd of 215. Four ran it sharded, in
  shard 1 of 3, the second shard. There it ran fourth or fifth, after 3 or 4 other tests, and never first. Two of the
  six failed on `QuestionsUITests.testEveryAnswerTypeReturnsItsShape`, which is logged under its own entry, so the
  test's pass counts. Four `app` jobs were cancelled before the test could have started. 11 runs skipped the `app`
  job, the last of them after the last clean attempt, at 2026-11-26T05:33Z. One rerun attempt only carried its first
  attempt's shard jobs. None of those counts or breaks the streak. Every head held the pointer change. UTERM-044's
  shards landed inside this span.
- Fix: the pointer goes to the focused list's center, and the test waits until it is inside the list before any
  wheel. The report also gives the pointer's position. A later change skips the wait when a fresh read shows the
  pointer already inside. 33 consecutive clean CI attempts since the pointer change met the count, which the lowest
  window rate of 2 failures in 22 attempts sets.
- Moved back to Potential by "Send every UI test wheel through one settled call". The launcher's wheels left the
  element's own scroll, clean in 33 CI attempts, for a coordinate scroll at the hover point, with no CI history. A
  change to the aim restarts the count. The window from the pointer change to this change holds no failure, so it sets
  no N, and the count is still 33.
- Recount since the wheel change landed, at 2026-11-28T00:01:18Z, by the Rule's closing rule. The method is the test's
  own `passed` and `failed` lines in every `app` job log, by attempt, ordered by when the launcher's shard job
  finished. The test passed in 33 consecutive CI attempts, from run 46089426278 at 2026-11-28T00:53:54Z through run
  46249520976 at 2026-11-29T10:11:34Z. That meets the count. No attempt failed the launcher test.
- The 33 clean attempts, each in a different run and in attempt 1 except where noted: 46089426278, 46093075152,
  46095984944, 46104886517, 46106354004, 46120326191, 46121167543, 46121984385, 46122711624, 46123964526, 46125670787,
  46201999118, 46203835080, 46203879576, 46204779312, 46206344458, 46207530537, 46209489596, 46211942521 attempt 2,
  46215252240, 46216246342, 46219364096, 46220684608, 46224039563, 46224928977, 46226326782, 46228454805, 46228822571,
  46232105270, 46234964185, 46245341466, 46246492394, and 46249520976.
- In that span the test ran in shard 1 of 3, the `app (1)` job, in every attempt. It started 2 min 40 s to 7 min 40 s
  after its job did. Its order inside the shard is not in the saved evidence. In 46228822571 the shard's job failed on
  another test, so the test's pass counts. The `app (1)` job of 46207530537 was cancelled after the test passed, and
  its pass counts. Jobs of shards 0 and 2 never ran the test. Three of them were cancelled, with logs and no test, in
  46122711624, 46206344458, and 46207530537. All three jobs of 46211942521 attempt 1 failed within 22 s, before any
  test. A rerun that only carried an earlier attempt's passing job counted that job once, in the attempt that ran it.
  Runs that skipped the `app` job are not in the saved evidence and neither count nor break the streak. Every job in
  the span had a log.
- After the 33rd attempt the test passed in 43 more through 2026-12-05T01:36:23Z. It failed in none. Six `app (1)`
  jobs in that stretch were cancelled, and GitHub serves no log for them. Run 46709053149 attempt 1 ran 2 min, which
  is before the test started in its neighbours, 3 min or more into their jobs, so it is neutral. Run 46676665037
  attempt 1 ran 32 min. Run 47366038227 attempts 1 and 2 ran 15 min each. Run 47373524856 attempt 1 ran 19 min. Run
  47417494696 attempt 1 ran 8 min. Each of the other five ran to or past the time the test started in the neighbouring
  jobs, and the saved job record gives its test step no length. So those five are not judged here, and each counts as
  breaking in the figure that follows. The streak counted back from 2026-12-05T01:36:23Z is 11 attempts under that
  reading. The count was met before any of them, so they do not change it.
- Fix: the wheels go through one settled call. 33 consecutive clean CI attempts since "Send every UI test wheel
  through one settled call" met the count, which the lowest window rate of 2 failures in 22 attempts sets. A wheel
  failure after this moves the entry back to Potential with the sighting.

### `LiveReloadTests.testADeletedFileKeepsItsRenderShowsASegmentAndReloadsWhenBack`, a second warning as the file came back

Fixed by: "Warn once when a deleted file comes back"

- Seen: 2026-12-29, once, in CI `package (1)` attempt 1 of #338, run 52453090189, job 162263950863. #338 does not touch
  the code at fault.
- Evidence: `LiveReloadTests.swift:190`. The status bar had been told twice that the file was moved or deleted. Every
  assertion before it held, and the returned file showed.
- Cause: a fault in the text viewer. A reload starts the tab's notices over, and the tab counts its file as gone until
  the reload ends. The returned file has a new bookmark, which is renewed beside the read. When the renewal ended first,
  it brought the tab up to date, and the warning was posted again.
- Fix: "Warn once when a deleted file comes back". The warning is posted only while the watch sees no file. A new test
  holds the read until the bookmark is renewed, and failed the same way before the fix.
- N: 1 failure in the 4 CI attempts that ran the test from 2026-12-28 to 2026-12-29, counted from the jobs' logs. They
  start with the first head that holds "Find a viewer's moved file without waiting for a stuck drive", which brought
  the renewal.
- Count: `LiveReloadTests.testADeletedFileKeepsItsRenderShowsASegmentAndReloadsWhenBack` since "Warn once when a deleted
  file comes back", N 4.
- Clean runs: 14 consecutive clean CI runs since the fix, against a target of 12, counted by
  `make ci-waiting-evidence` on 2026-12-30. No attempt broke the streak. The 8 jobs whose logs GitHub would not serve
  were each cancelled with no runner and no step, so their tests never started.

### `CommandMarksUITests`, a stripe that scrolled away while the labels were read

Fixed by: "Read a window's command stripes from one snapshot in the UI tests"

- Seen: 2026-12-26, in CI `app (0)` attempt 1 of a push to `main`, job 160557870005, in
  `testTheJumpsMoveFromPromptToPrompt`.
- Seen: 2026-12-26, in CI `app (0)` attempt 2 of #324, job 160787180560, in `testAStripeFollowsItsCommand` and
  `testTheJumpsMoveFromPromptToPrompt`. #324 did not touch the terminal.
- No failed test was first in its shard. Each shard's selection was `BrowserBlockingUITests BrowserFullscreenUITests BrowserPageUITests
  BrowserRemoteUITests BrowserUITests CanvasUITests CommandMarksUITests CommandPaletteUITests`.
- Evidence: every time, `CommandMarksUITests.swift:631` failed with "No matches found" for `terminal-command-stripe`, at
  index 1. The test had typed `seq 100` or `seq 200` under 0.5 s before, and was waiting for that command's stripe. No numbered event is involved.
- Cause: the test's `labels(in:)` counted the stripes, then found each one again by its index to read its label. The output
  of `seq` scrolled a stripe out of view between the two. XCTest fails a test that reads an element that is gone.
- Fix: "Read a window's command stripes from one snapshot in the UI tests". `LayoutUITests` and `TabsUITests` read the
  stripes the same way, and now share the fix. A snapshot that cannot be taken counts as unread, never as no stripes.
- The failure was not reproduced. The runs in the VM show that the fixed read works, not that the failure is gone.
- N: 2 failed attempts in the 13 CI attempts that ran the tests from 2026-12-25 to 2026-12-26, counted from the jobs'
  logs.
- Count: `CommandMarksUITests.testAStripeFollowsItsCommand`,
  `CommandMarksUITests.testTheJumpsMoveFromPromptToPrompt` since "Read a window's command stripes from one snapshot in
  the UI tests", N 7.
- Clean runs: 45 consecutive clean CI runs since the fix, against a target of 21, counted by
  `make ci-waiting-evidence` on 2026-12-30. No attempt broke the streak. The 52 jobs whose logs GitHub would not serve
  were each cancelled with no runner and no step, so their tests never started.

### `BrowserFullscreenUITests.testAPageThatClosesInFullscreenWhileTheAppIsHiddenCrashesNothing`, the app's state read after it is shown again

Fixed by: "Wait for XCTest to see the app in front after it is shown again"

- Seen: 2026-12-25, once, in CI `app (0)` attempt 2 of #310, run 51704081272. #310 does not touch the browser. The
  test was not first in its shard. The shard's selection was `BrowserBlockingUITests`, `BrowserFullscreenUITests`,
  `BrowserPageUITests`, `BrowserRemoteUITests`, `BrowserUITests`, `CanvasUITests`, `CommandMarksUITests`,
  `CommandPaletteUITests`.
- Evidence: `BrowserFullscreenUITests.swift:1238`. The app's state read `runningBackground`, where the test expects
  `runningForeground`. The message says the app is gone, but its process still answered the test, and every check
  before that one passed.
- Evidence: the kept log `ui-test-kept-log-shard-0.txt.gz`. uniterm logged `app_became_active` at 02:25:19.827 and no
  loss of the front after it. `testmanagerd` logged uniterm as "running foreground" at 02:25:19.890 and 02:25:19.911.
  The failure came at 02:25:20.918.
- Cause: the test shows the hidden app again, activates it, and then reads XCTest's state for it once. That state can
  trail the app. The entry for `WindowsUITests.testCommandWClosesOnlyTheKeyWindow` has the same cause. Why it trailed
  by about a second here is not known, and the failure was not reproduced. In the VM the test passed once without the
  fix and 3 times with it.
- Fix: "Wait for XCTest to see the app in front after it is shown again". The test now waits for the app to say it is
  active, and then for XCTest to agree, before the checks that end it. An app that crashed or stayed in the back still
  fails.
- Next sighting: "the app did not come back" means uniterm never became active. "XCTest never saw the app in front"
  means uniterm was active and XCTest did not follow. The message then lists what the app says about itself. The kept
  log's "running foreground" lines from `testmanagerd` say whether the daemon knew.
- N: 1 failure in 14 CI attempts that ran the test from 2026-12-21 to 2026-12-25, counted from the jobs' logs. Three
  failures on 2026-12-21 are left out. They failed at another line, "the page is not fullscreen", before the test
  landed on main.
- Count: `BrowserFullscreenUITests.testAPageThatClosesInFullscreenWhileTheAppIsHiddenCrashesNothing` since "Wait for
  XCTest to see the app in front after it is shown again", N 14.
- Clean runs: 69 consecutive clean CI runs since the fix, against a target of 42, counted by
  `make ci-waiting-evidence` on 2026-12-30. No attempt broke the streak. The 79 jobs whose logs GitHub would not serve
  were each cancelled with no runner and no step, so their tests never started.

### `TerminalSessionIntegrationTests.testAClickOnAPromptWritesNothingWhileInputIsOff`, a prompt erased by the first resize

Fixed by: "Keep the clickable prompt fixture's prompt through a resize"

- Seen: 2026-12-19, in CI `package (0)` attempt 1 of PR #268's run 50429287644, at 02:25. The wait for the prompt ran
  out after 20 s, with only `login`'s "Last login" line on the screen. Seen again the same day, in `package (0)`
  attempt 1 of PR #272's run 50432122449, at 03:03, in `testATimedOutWaitWouldNameTheSessionsProcesses`. That test
  uses the same prompt fixture, `startClickablePrompt`.
- Evidence: the second sighting ran with the new process report. `cat -v` had run for 20 s. So the shell had already
  printed the prompt, and the terminal had lost it.
- Cause, reproduced: libghostty erases a marked prompt when the terminal resizes, and expects the shell to draw it
  again. The fixture's child draws its prompt once. The window sizes a new session as its child starts, so a fast
  child could print its prompt before that resize.
- Fix: "Keep the clickable prompt fixture's prompt through a resize". The fixture marks its prompt `redraw=0`, which
  tells libghostty to leave it. `testAResizeLeavesTheClickablePromptOnScreen` resizes after the prompt. It failed
  before the fix with the screen CI showed, and passes now.
- Also added: "Name the session's processes when a terminal test's wait times out". Each timed-out wait in the class
  prints the processes under the test from `ps`, with their state and the load averages.
- N: 2 failures in the 27 CI attempts that ran the fixture's tests from 2026-12-12 to 2026-12-19.
- Count: `TerminalSessionIntegrationTests.testAClickOnAPromptWritesNothingWhileInputIsOff`,
  `TerminalSessionIntegrationTests.testATimedOutWaitWouldNameTheSessionsProcesses` since "Keep the clickable prompt
  fixture's prompt through a resize", N 14.
- Clean runs: 150 consecutive clean CI runs since the fix, against a target of 42, counted by
  `make ci-waiting-evidence` on 2026-12-30. No attempt broke the streak. The 70 jobs whose logs GitHub would not serve
  were each cancelled with no runner and no step, so their tests never started.

### `CanvasWindowTests.testADriversCommandOverTheCanvasBoundIsRefusedAndTheDriverGoesOn`, the refusal's log read before it arrived

Fixed by: "Wait for the canvas driver's log before reading it in two canvas tests"

- Seen: 2026-12-18, in CI `package (1)` attempt 1 of main's run 50237962343, at 06:21. Seen again the same day, in
  `package (1)` attempt 2 of PR #268's run 50381614101, at 21:01. #268 changes only a browser tab's detach. Both times
  `CanvasWindowTests.swift:301` and `302` failed, and the status history held only `["driver ready"]`.
- Evidence: the wait for the commit passed, and so did the draw order check before the failed asserts. So the driver's
  commit had landed, and its log of the refusal had not.
- Cause: the test waited on the wrong signal. In script mode the driver sends every line before it reads an answer. It
  logs the refusal on stderr only once it reads the error, and the app reads stderr apart from the commands on stdout.
  So the commit can land before the log does.
- Fix: "Wait for the canvas driver's log before reading it in two canvas tests". The test now also waits for the
  refusal's `error message:` line. `testAClickOnAShapeReachesTheDriverAsAnEventAndItRedraws` had the same gap, never
  seen to fail. The driver logs the click on stderr and redraws on stdout, so that test now waits for the click's
  `event data:` line. The race cannot be forced without a seam in the product, so the change pins the fix, not the
  sighting.
- N: 2 failures in the 12 CI attempts that ran the test from 2026-12-13 to 2026-12-18.
- Count: `CanvasWindowTests.testADriversCommandOverTheCanvasBoundIsRefusedAndTheDriverGoesOn` since "Wait for the canvas
  driver's log before reading it in two canvas tests", N 6.
- Clean runs: 154 consecutive clean CI runs since the fix, against a target of 18, counted by
  `make ci-waiting-evidence` on 2026-12-30. No attempt broke the streak. The 70 jobs whose logs GitHub would not serve
  were each cancelled with no runner and no step, so their tests never started.

### `ListConverterJobTests.testAHelperPastTheFootprintCapIsEnded`, a footprint read after the kill

Fixed by: "Keep a failed conversion's note, and an ended helper's footprint" and
"Stop the list converter footprint tests' clock so only the footprint decides"

- Seen: 2026-12-09, once, in a full local `make test-package` of 6552 tests. `ListConverterJobTests.swift:170` failed
  with `XCTAssertGreaterThan failed: ("0") is not greater than ("157286400")` after 0.049 s. The line before it, which
  checks that the end is `overFootprint`, passed. It passed in two earlier full runs the same day. It did not run in
  CI, so it adds nothing to N.
- Cause, reproduced by a test that forces the order: after the cap ended the helper, the next tick read the footprint
  again. A killed helper that is not yet reaped can read as zero. That read replaced `lastFootprint`, so the test saw 0.
  The test's poll ticks every 5 ms, and the kill's exit event takes longer to arrive on a loaded machine. The product
  had the same gap. A tick after the end could overwrite the footprint that ended the helper.
- Fix: `tick` does nothing once the job has ended the helper. The new test
  `testATickAfterTheCapEndedTheHelperKeepsTheFootprintThatEndedIt` ticks twice back to back with injected reads of
  200 MiB and 0. It read 0 before the fix.
- Status: fixed locally, no CI sighting. Stays under Potential until the fix lands and CI runs are clean.
- Seen again: 2026-12-10, once in CI, in the package job of PR #237's run 48618900646, attempt 3. That head held the
  fix above. `ListConverterJobTests.swift:177` failed with `.helper(.overranTimeBound)` where `.helper(.overFootprint)`
  was expected, and line 178 read a footprint of 149013760 against the 157286400 cap. The test took 0.18 s. This is a
  second cause, not the first one returning.
- Second cause, reproduced: the injected clock moved one second at each 5 ms tick, so the 5 s time bound passed after
  a few dozen milliseconds of real time. The helper fills its 300 MB balloon in real time. On a loaded runner it had
  reached 149 MB, just short of the cap, when the time bound ended it. A wrapper script that starts the real helper
  0.5 s late made the new test `testAHelperSlowToPassTheFootprintCapIsStillEndedForItsFootprint` end as
  `unresponsive` at 82 KB before the fix. That is the pong grace, another limit on the same clock.
- Second fix: `runLimited` takes `clockStopped`, and both footprint tests use it. With the clock stopped, no limit on
  the injected clock can fire, so only the real footprint can end the helper. A helper that never passes the cap is
  cancelled once the loop's 4000 ticks run out, so the test fails instead of hanging. Both tests pass now.
- Seen earlier, found by the count below: 2026-12-10, in the package job of PR #232's run 48430579845, attempt 2.
  That head held the first fix and not the second. `ListConverterJobTests.swift:169` failed with
  `.helper(.overranTimeBound)`, and line 170 read a footprint of 132187456 against the 157286400 cap. It is the second
  cause, seen before run 48618900646.
- N: 4. Between the two fixes, 8 CI attempts ran the test and 2 failed. Two more attempts in that span have logs
  GitHub no longer serves. The clean-run target is about 12 runs. In the first count, on 2026-12-10, 6 attempts on
  heads that hold the second fix ran the test, and each passed.
- Count: `ListConverterJobTests.testAHelperPastTheFootprintCapIsEnded` since "Stop the list converter footprint
  tests' clock so only the footprint decides", N 4.
- Clean runs: 205 consecutive clean CI runs since the fix, against a target of 12, counted by
  `make ci-waiting-evidence` on 2026-12-30. No attempt broke the streak. The 84 jobs whose logs GitHub would not serve
  were each cancelled with no runner and no step, so their tests never started.
