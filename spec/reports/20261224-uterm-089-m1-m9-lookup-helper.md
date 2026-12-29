# UTERM-089 M1 to M9: Lookups in a Helper That uniterm Can End

<!-- session-report owner: 95f784b6-86c3-491b-8a63-8616cfccf1f2 -->

Work-queue run with one row. UTERM-089 moves folder and file lookups out of uniterm into a helper process for each
drive, so a drive that stops answering cannot hold back the others. This report carries the run state.

## Status

| Milestone | Run status |
|---|---|
| UTERM-089 M1 | DONE |
| UTERM-089 M2 | DONE |
| UTERM-089 M3 | DONE |
| UTERM-089 M4 | DONE |
| UTERM-089 M5 | DONE |
| UTERM-089 M6 | DONE |
| UTERM-089 M7 | DONE |
| UTERM-089 M8 | DONE |
| UTERM-089 M9 | DONE |

No row is held or blocked. The run is serial, with no row branch or worktree. The run and the row start from the snip
marker that follows "Schedule UTERM-089". The specs live in this repo, so the code commits are the specs commits.

`make ci-waiting-evidence` ran once at the start. Nothing it watches had fired. The pull request runs toward the next
first-try measurement stood at 22 of 50.

## Other work during the run

- The user approved deleting the `uniterm-ui` VM's symbolication cache, and a script change that keeps it small. "Delete
  the UI test VM's symbolication cache when it grows past 5 GB" holds the change. Its first run deleted a 40 GB cache,
  and the VM's disk image on the host went from 89 GB to 51 GB. It is not part of UTERM-089.
  macOS made the cache again. It held 0.70 GB at 11:01 UTC on 2026-12-25, and 1.63 GB at 12:17.
- "File the freeze on a dead network drive when the Apple menu fills" files a possible bug. macOS read a dead share on
  uniterm's main thread while it filled Recent Items. It is not confirmed for a user's own click.
- On 2026-12-25 the user asked for a rebase, and `develop` was rebased onto `upstream/main`. The run still starts from
  the snip marker that follows "Schedule UTERM-089". No run commit changed its content. The tree gained only upstream's
  own fixes to two UI tests and their notes. Commits that had already landed dropped out, with two redundant snip
  markers.

## The user's decision at the start

The local disk is never held back, even if a helper stuck behind a permission prompt cannot be ended. Stuck helpers may
then pile up on the local disk until the prompt is answered.

## Awaiting the user's ruling

1. **Answered 2026-12-25: the helper keeps its sandbox profile.** It stays on until tests show that it breaks a lookup.
   M10 tests folder permissions on a real Mac.

2. **Answered 2026-12-25: a lookup fails after 8 crashes, even when it may have done no harm.** The user also
   recommended an exponential wait between retries. After M4 a new helper starts at once after a crash. The wait is
   built after M5, in a commit of its own.

3. **Three deviations in UTERM-087 that the user accepted no longer describe the code.** They cover folder checks and
   listings, eight parked calls, and the end of a watch. Their text stays, with a pending override beside each. A stuck
   listing no longer holds back other drives, and uniterm keeps no thread for a watch. On the stuck drive itself,
   listings, folder checks, and link lookups now share 6 places, where listings and checks had 8 each. Six stuck ones
   block every later explorer lookup on that drive.

4. **A link of unknown kind sorts among the files.** UTERM-087 says that folders come first. The user's later decision
   on links in UTERM-089 leads to this, so the older text has a pending override.

5. **Folder watches differ from the user's decision on how panes recover, in four ways.** The pending override lists
   them. From a second crash in quick succession, watches are set up one at a time. A watch is given up when it is found
   to crash the helper, or after 8 crashes that nothing explains, which can take healthy watches with it. The focused
   pane recovers by itself, at most once in 60 seconds. New watches wait up to 8 seconds behind a lookup that is sent
   again.

6. **Answered 2026-12-25: a drag of many links may take longer than it did.** The half-second limit stays. M6 has a
   check on the one case that was still refused at times, a target whose path goes through another link.

7. **Answered 2026-12-25: the limit of 4 stuck drag checks is for each drive, and a drag whose files cannot be checked
   is refused.** Three smaller effects are still pending in UTERM-087. A repeat drag starts a second check. Drag checks
   share places with other lookups on their drive. A stuck drag check can end its drive's helper, and the folder watches
   there with it.

8. **Answered 2026-12-25: a link's target is looked up whole.** The helper still follows no link.

## Best guesses from the plan

1. The check on a real NAS becomes a milestone of its own, M10, since it needs a person.
2. "In one reply" in M3 means one open folder, sent as several messages.
3. Each drive gets 8 calls at once, with 2 kept for terminal folder checks. A withdrawn lookup counts as stuck after 2
   seconds. Viewers get 4 reads at once for each drive.
4. The notice for a waiting open appears after 0.5 seconds, as a banner in the window that would take the file. With no
   window, one opens to hold it. It never takes the focus.
5. A program's waiting open shows the same notice.
6. A mount point lists as a folder from the mount table, with no package lookup.
7. Test hooks for a stalled drive exist in debug builds only.
8. UTERM-087 and UTERM-050 are amended only where this work makes them untrue. Text that the user decided stays.

## Check scope

The project has no suite map, and its "Test Scope" rule governs. Each milestone runs `make fmt`, `make lint`,
`make check`, the full `make test-package`, and the UI classes its changes reach. Builds and tests run in the
`uniterm-ui` VM.

## M1: the helper and its messages

### What landed

Two commits. "Close every file descriptor a peer passes" fixes older shared code that the review led to. "Add a helper
process for folder and file lookups" holds the milestone. The app bundle has the helper, and nothing starts it yet.

### Checks

All ran on the final files. Builds and tests ran in the `uniterm-ui` VM.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,439 tests, 45 skipped, 0 failures |
| `make test-package`, with the socket fix alone | 8,395 tests, 45 skipped, 0 failures |
| `make test-helper-sandbox` | Pass, with the sandbox check on the built app |
| `make fuzz` | 37 tests, 0 failures |
| `ImageViewerUITests`, `TextViewerUITests`, `BrowserBlockingUITests`, `ScriptRunUITests` | 74 tests, 0 failures. No session opened outside the build |
| `proposals.py check` | The pending override above, and seven on other proposals from before the run |

- **Scope:** wider than the plan. The socket fix reaches every helper and the script host, so three UI classes were
  added. `docs/glossary.md` changed too. The change reaches a security boundary and a wire format, which was taken as
  given in place of a reach check. The full package suite, the fuzzers, and the sandbox tests cover it.
- **Crash reports:** four from the final package run and eleven from the run of the fix alone. Each one opened was a
  test's own injected fault. None was uniterm's.
- **Test cost:** the project has no `test-cost` target.

### Review findings

| Finding | Disposition |
|---|---|
| The profile let the helper write preferences | Fixed. All but three system services are denied too |
| Folder permissions under the profile were not shown, which the user's decision asks for | Pending override, as above |
| A lookup followed links inside one helper, which the user rejected | Fixed. A link is reported with its target |
| Three denials had no test | Fixed. The tests ask the kernel, and attempt nothing |
| Ends of watches had no limit | Confirmed. With 80 blocked ends a lookup timed out. At most 8 end at once |
| As built left out two failures for names that are not UTF-8 | Fixed |
| A file URL changes the bytes of a name (ADR-19) | Confirmed, and fixed. A bookmark that does not lead back to its file is refused |
| Extra descriptors from a peer stayed open in uniterm | Confirmed in shared code, and fixed in its own commit |
| A passed file is not checked to be a regular file | For M6 |
| An oversized saved bookmark would end the helper | For M8 |

### Best guesses

- The real permission prompt moved to M10 with the NAS check. The VM showed no prompt. Its System Integrity Protection
  is off, which is the likely cause and is not confirmed.
- Core Services' daemon stays reachable from the profile. Without it, a bookmark to another volume cannot be followed.
  What else it would do for the helper was not surveyed.
- A mismatched version gets a message that says it was refused.

### Left open

- A file watch closes its file on a serial queue, which might block on a dead mount. For M4 or M8.
- No test reaches the branch for a control message that was cut off.

## M2: starting, ending, and leaving helpers

### What landed

One commit, "Keep a helper for each drive and end one that is stuck". uniterm owns a pool of helpers, and no applet asks
it anything yet.

### Checks

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,496 tests, 45 skipped, 0 failures |
| `make test-helper-sandbox`, `make fuzz` | Pass |
| `ImageViewerUITests`, `TextViewerUITests`, `BrowserBlockingUITests` | 67 tests, 0 failures. No session opened outside the build |
| `proposals.py check` | The two pending overrides above, and seven on other proposals from before the run |

- **Scope:** as planned. The reach check found a changed wire format and sandbox boundary, which the package, fuzz, and
  sandbox tests cover, and no UI class to add. The UI classes ran before the review fixes, which changed no code they
  reach.
- **Crash reports:** every one is a test's own injected fault. None was uniterm's.
- **Test cost:** the project has no `test-cost` target.

### Checks with frozen servers

These ran in the VM on loopback NFS and SMB. A lookup on the local disk answered at once beside a frozen share. A stuck
helper was killed 2 seconds after its lookup was withdrawn. On NFS it was gone about 2 seconds later. On SMB it stayed
until the server answered. uniterm's test host could quit in the meantime.

The first set of these results was dropped. It ran in a VM that another session's UI run was using, because the
implementer did not check that it held the VM's lock. Two UI tests of that session froze. The checks were run again
under the lock, and the script now confirms that it holds the lock.

### Review findings

| Finding | Disposition |
|---|---|
| A healthy lookup could fail beside one that crashes the helper slowly | Fixed, except for the rare case above |
| Every bookmark failure read as "the file is gone" | Fixed, for an unmounted volume too |
| A bookmark hint through a link could stick the local disk's helper | Fixed. No hint, or a file since moved to a share, stays open for M8 |
| A test could not fail for part of its claim | Fixed |
| A terminal's folder check could wait behind others after a crash | It did not lack a place, but it did wait. Fixed |
| The ADR-05 entry left out the local disk | Added |
| The idle helper of an unmounted drive is ended | Kept, as a correctness fix |

### Best guesses

- "The local disk" is the startup disk. An external disk is limited as a share is.
- uniterm walks links itself, and the helper has no message for that.
- A lookup that waits for a place counts as waiting, so it keeps a stuck helper from being ended. That follows the
  user's text. On the local disk, a fresh helper would have served it sooner.

### Left open

- For M3: a priority for the selected tab, and a listing that waits until its watch is set up.
- For M6: the pool follows links by itself. A read scope needs a way to approve each step.
- A possible ADR: a check that could not be done is never treated as a "no". It is a weak candidate, for the user to
  weigh.
- The new test with a disk image has not run on a CI runner.

## M3: explorer listings and folder checks

### What landed

One commit, "List folders for the File Explorer in the lookup helpers". The File Explorer lists and checks folders
through the pool. Watches still start in uniterm.

### Checks

All ran on the final files, except as noted.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,523 tests, 48 skipped, 0 failures |
| `make test-helper-sandbox`, `make fuzz` | Pass, before the review fixes, which changed nothing they cover |
| `FileExplorerUITests`, `DirectoryWaitUITests`, `FileOpenUITests` | 28 tests, 0 failures. No session opened outside the build |
| `proposals.py check` | Pending overrides only. One is new, on the order of rows in UTERM-087 |

- **Scope:** wider than the plan by `FileOpenUITests`. The reach check found that it opens a folder in the File Explorer
  through Open With. The change also reaches a wire format and a sandbox boundary, which the package, fuzz, and sandbox
  tests cover.
- **First full package run:** 4 failures, all from this change, and fixed. One test did not expect the new command. The
  others came from test helpers that outlived their tests.
- **Crash reports:** every one is a test's own injected fault. None was uniterm's. One is stamped before the last
  package run began, and which run left it is not known.
- **Test cost:** the project has no `test-cost` target.

### Measurements

Medians in milliseconds, before and after, from a debug build in the VM.

| Case | Before | After |
|---|---|---|
| 50,000 files listed | 241.8 | 184.1 |
| 45,000 files and 5,000 folders listed | 309.5 | 191.1 |
| 1,000 links listed | 22.0 | 33.4 |
| Every kind known among 1,000 links | 22.0 | 108.3 |
| Main thread held on leaving a folder with 10,000 waiting lookups, before and after the review fix | 266.8 | 4.3 |

With 40,000 files and 10,000 links, the main thread still has a gap of about 12 milliseconds. Moving the placing of
links off it did not change that much, and the cause of the rest was not found.

### Checks with frozen servers

These ran in the VM on loopback NFS and SMB, through explorer panes in a test host. A folder that holds both mount
points and a link to each share listed in 33 milliseconds. With 8 panes stuck on one share, a local folder listed in
under 25. The test clicked Try Again before the stuck panes listed. The review traced that they recover with no click,
and no check with a frozen server has shown it.

### Review findings

| Finding | Disposition |
|---|---|
| Links were placed among the rows on the main thread | Fixed |
| Leaving a folder with many waiting links took quadratic time on the main thread | Confirmed by measurement, and fixed |
| A link pointed elsewhere kept its old kind | Fixed |
| Two tests no longer proved that the selected tab lists first | Fixed, and shown to fail without the priority |
| Those tests could flake | Fixed |
| Three behaviors had no test | Tests added, each shown to fail under a deliberate fault |
| Two As built statements were false, and UTERM-087 had outdated text | Fixed |
| The run had replaced two entries that the user accepted (ADR-05, ADR-07) | Restored, with pending overrides, as above |
| A call that a closed pane leaves in a helper others wait on was not listed (ADR-05) | Entry added, as a best guess |
| Watch starts are counted by mount point, not by mount | Left, since M4 removes them |

### Best guesses

- One open folder is answered in several messages.
- A mount point shows no modified time.
- Opening a link of unknown kind is refused with a message.
- Reload Folder on Cmd-R is an addition.
- The interface guidelines have a new rule that binds every applet: a view that could not check something says so, and
  offers Try Again with a Reload command.
- After a crash, rows are replaced once the new listing holds more of them.

### Left open

- For M4: "Impacts" in UTERM-089 says that the UTERM-087 entries get narrower, which is not wholly true after M3.
- An ADR candidate is in the Decision Log: a lookup that could not be completed is neither a yes nor a no.
- The Image Viewer's Reload Folder has no key. `spec/bugs/20261224-the-image-viewers-reload-has-no-key.md` already says
  so.

## M4: folder watches

### What landed

One commit, "Watch folders for the File Explorer in the lookup helpers". A folder's watch starts in the helper, as part
of its listing. uniterm starts and ends none itself. Panes recover after a crash or after uniterm ends a helper.

### Checks

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,558 tests, 48 skipped, 0 failures |
| `make test-helper-sandbox`, `make fuzz` | 31 and 37 tests, 0 failures. They ran before the review fixes, which changed nothing they cover |
| `FileExplorerUITests`, `DirectoryWaitUITests`, `FileOpenUITests` | 29 tests, 0 failures. No session opened outside the build |
| `proposals.py check` | Pending overrides only |

- **Scope:** as planned, with `FileOpenUITests` kept from M3. The reach check found a changed wire format, which the
  package, fuzz, and sandbox tests cover, and no UI class to add. No UI class tests a recovery that depends on focus.
  The package tests cover it, with a stand-in for the key window.
- **Crash reports:** every one is a test's own injected fault. None was uniterm's.
- **Test cost:** the project has no `test-cost` target.
- **Listing cost:** unchanged from M3. Slower numbers appeared once after the review fixes. Four runs of each version,
  taken in turn, did not repeat them.

### Checks with frozen servers

These ran in the VM on loopback NFS and SMB, through panes in a test host.

- A stuck pane showed the waiting view, and recovered with no click once the server answered. M3 could not show that.
- With every tab closed, no thread of the test host waited in a file call or a watch.
- An SMB helper that was ended stayed until the server answered. It was gone 13 seconds after a freeze of about 70
  seconds ended, and 3 seconds after one of about 30. The cause is not known.

### Review findings

| Finding | Disposition |
|---|---|
| Healthy panes lost their watches after 8 unrelated crashes, however far apart | Fixed. 10 quiet minutes forget them |
| A healthy lookup could fail at its second crash because of a bad watch | Reproduced, and fixed |
| The user's own lookups waited up to 8 seconds for each watched tab after repeated crashes | Fixed. They wait for one turn at most |
| Leaving a pane did not let go of its helper during a follow-up listing | Fixed |
| Two test loops had no bound, and two cases had no test | Fixed |
| The run had reworded accepted M4 checks | Restored. As built lists where the build differs |
| Several statements in both proposals did not match the code | Fixed |

### Best guesses

- "Leaving the pane" means that it loses the keyboard, or its window stops being key.
- A running watch does not keep a stuck helper alive.
- A drive is told apart by its mount, not its path.
- A watch on an unmounted drive is lost, and its helper ends. This is recorded as a correctness fix.

### Left open

- For M8: a file watch reports a crash with no count, so a viewer that watches again at once would loop without end.
- After an eject, a folder below the volume's root keeps its rows until a focus or another lookup.
- A bad watch is found later if the user keeps opening new folders on its drive. The limit of 8 still holds.

## M5: drag checks

### What landed

Four commits. "Look at dragged files in the lookup helpers" holds the milestone. A drag from a healthy drive starts
while drags from a dead one are stuck. Three commits before it fix tests that failed now and then: "Change a file the
folder watch test can hear", "Wait for each listing to start before a test frees a place", and "Wait for a linked
folder's kind before a test opens it".

### Checks

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,600 tests, 49 skipped, 0 failures |
| `make test-helper-sandbox` | 32 tests, 0 failures |
| `make fuzz` | 37 tests, 0 failures. It ran before the last round of fixes, which changed nothing it covers |
| `FileExplorerUITests` | 12 tests, 0 failures. No session opened outside the build |
| `CommandPaletteUITests`, `BrowserFullscreenUITests` | 48 tests, 0 failures, after the rebase and before M5 |
| `proposals.py check` | Pending overrides only |

- **Scope:** as planned. The reach check found nothing to add. The two extra classes ran because the rebase changed
  them.
- **Crash reports:** in the VM, each is a test's own injected fault. On this Mac, three reports named `xctest` date from
  14:58 on 2026-12-25. A shell script had aborted each process, and none holds `XCTAutomationSupport`, so they do not
  count. They look like the watchdog tests in `scripts/test-ci.sh`. Who ran them is not known. One more,
  `unitermkit-manifest`, came from a `swift test` that the implementer ran on this Mac by mistake.
- **Test cost:** the project has no `test-cost` target.

### Failures on the way

Two full package runs each failed one test. Neither came from M5's code. Both were test races, and a third turned up in
a smaller run. Each was reproduced with an added delay, fixed at its cause, and entered in `spec/flaky-tests.md`.

### Review findings

| Finding | Disposition |
|---|---|
| A drag of 500 links with deep targets could be refused | Confirmed: 17 of 100 on a busy Mac. Fixed. None is refused now |
| M5's first check was not met, and only As built said so | Fixed, with a pending override |
| A removed test was the only one for a returned check giving its place back | Fixed |
| A read error on one file blamed the whole folder | Fixed. The popover names the row |
| The popover and the pane worded the same failure differently (ADR-17) | Fixed |
| A target under an automount could reach a new share through the wrong helper | Fixed, also for paths with no link |
| Entries under "ADR Deviations" and two comments did not match the code | Fixed |

### Best guesses

- A drag names all its files in one message, and only links and mount points are looked up one by one.
- Drags share the 4 background places of a drive. A fifth stuck drag is refused at once.
- A drag goes ahead of lookups that are sent again, and of watches that take turns.
- A repeat drag looks again, and a refused drag has no Try Again button.

### Left open

- For M6: the slow case in item 6 above.
- The one lookup that mounts an automounted share still runs in the automount's own helper. No real automount was tried.
- On NFS, an ended helper stays until the server answers. Drags on that share are refused until then.

## M6: opening files

### The wait before a new helper

"Wait longer before each new lookup helper after repeated crashes" landed first. It is the exponential wait that the
user asked for. The first crash in a row has no wait. The second waits 0.5 seconds, and each further one doubles that,
up to 8 seconds. The count starts again after 10 seconds of healthy running.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,614 tests, 49 skipped, 1 failure, in a browser test this work does not touch |
| `BrowserPageWaitTests`, after its fix | 20 tests, 0 failures |
| `FileExplorerUITests`, `DirectoryWaitUITests` | 14 tests, 0 failures. No session opened outside the build |

- **The failure:** a known flaky test, seen once before. Its tracing showed the cause, and "Read a held click only after
  it arrives" fixes it. The full package run was not repeated after that fix, which changes only that test.
- **Crash reports:** three, from the image, document, and list helpers. Tests abort those helpers on purpose. Which
  tests made these three was not checked.
- **Review:** no defect. Four pieces of wording were corrected.
- **Best guesses:** a drag during a wait is refused at once. Reload Folder and Try Again end the wait, and keep the
  count. The local disk waits too.
- **Limits:** a lookup that starts on a drive that is already crashing can wait up to 56 seconds in all before it fails.
  A helper that runs for 10 seconds or more before each crash never waits.

### The groundwork in the helper

"Pass an opened file with the facts read from it" is the second of four parts of M6. Nothing in the app calls it yet.
The coordinator split M6 this way so that each part gets a review of its own. Routing, the notice, and the viewers come
next. Scoped opens, terminal links, and saved tab files come last.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package` | 8,643 tests, 49 skipped, 0 failures |
| `make test-helper-sandbox` | 33 tests, 0 failures |
| `make fuzz` | 37 tests, 0 failures, before the review fixes, which change no message |
| `make folder-listing-cost` | 4 tests, 0 failures, before the review fixes |
| Five UI classes | 81 tests, 0 failures, before the review fixes |
| `FileExplorerUITests`, `DirectoryWaitUITests`, on the final code | 14 tests, 0 failures. No session opened outside the build |

- **Scope:** `FramedSocket.swift` is shared with the image, document, and list helpers. So `ImageViewerUITests`,
  `TextViewerUITests`, and `BrowserBlockingUITests` joined the planned classes.
- **Slow links:** dragging 500 links whose targets lie behind another link took 291 ms, and now takes 123 ms. With every
  core busy it took 432 ms, with 3 of 50 past the limit. It now takes 192 ms, with none past it.
- **Review:** two rounds. The first confirmed that a hung check of a passed file hid a helper's end, so its drive got no
  new helper. A test reproduced it, and the check now runs on a queue for each drive. It also found two false
  statements, two tests that passed with their guard removed, and text to correct. The second round found wording only.
- **Found in the fixes:** `O_EVTONLY` asks for the right to read a folder. Folders are now opened for search.
- **Best guesses:** a folder is answered with facts and no file. A passed file must match its reply by kind, drive, and
  inode. Files close on one queue for each drive. The mode for scoped opens treats every name of the given path as
  approved. Each is in the Decision Log.
- **Crash reports:** only helper aborts. The three that were read are ones the tests cause on purpose.
- **Open for the next part:** checks that wait behind a hung one have no limit, and each holds an open file. The soft
  limit on open files is 256 by default. Whether opening a file that is only in the cloud starts its download is not
  known.

### Routing, batches, and the waiting notice

"Open files without waiting for a stuck drive" is the third part of M6. It turned out too large to review with the
viewers, so M6 now has five parts. Viewers reading the checked file come next. Scoped opens, terminal links, and saved
tab files come last.

| Check | Result |
|---|---|
| `make fmt`, `lint`, `check` | Pass |
| `make test-package`, on the final code | 8,694 tests, 49 skipped, 0 failures |
| `make test-helper-sandbox` | 33 tests, 0 failures, before the review fixes, which change nothing it covers |
| 21 UI classes, after the first review | 252 tests, 1 failure, in a new test. It opened `.txt` files, which no viewer opened |
| 5 UI classes, after the second review | 78 tests, 0 failures |
| `FileOpenUITests`, `WindowsUITests`, `WindowChromeUITests`, `LayoutUITests`, on the final code | 46 tests, 0 failures |

- **Scope:** the plan's classes, plus `TabsUITests`, `TerminalUITests`, `PaneTreeUITests`, `PaneCommandUITests`,
  `WindowsUITests`, `LayoutUITests`, and `WindowChromeUITests`, since focus and layout changed.
- **Reach and crash reports:** no UI run opened a session outside the build, and none left a crash report. The package
  runs list only aborts of the build's own decoder and converter helpers. Not every one was read.
- **First review:** 11 findings, all fixed. The worst let a late file take the keyboard from a user who was typing, and
  opened a file in a window that was already closed. Four tests passed with their behavior broken, and were made
  stronger.
- **Second review:** one more way to lose the keyboard, during the read of a saved tab file, and one wrong sentence in
  the guidelines. One note, on layout before placing, did not hold, and its test was kept.
- **Third review:** the window that grows for the banner saved its grown size, and could jump back after a move. Both
  are fixed. The fixes were tested and not reviewed again.
- **Changed choice:** the banner first lay over the panes. It now has space of its own, since it hid terminal prompts
  and the buttons of other banners for as long as a drive was dead.
- **Best guesses:** late files open in the order they answer. One banner and one Cancel serve a window. A window grows
  for the banner when its panes would not fit. A question waits in the banner once the user has moved on. Each is in the
  Decision Log.
- **Gaps left:** a question that follows an Open With choice is asked at once, even after a slow read. A full-screen
  window can still cut off a very cramped layout while the banner shows. VoiceOver was not tried by hand.
- **Regression test:** it could not run on the old code, since the types it uses did not exist. It pins the fix.

### The viewers

- **What it does:** the text, data, image, and map viewers read the file that the helper opened and passed, and no
  longer open the path again. At most 64 passed files are held for tabs that wait. Past that, a file is let go and
  looked at again when its turn comes.
- **Added:** the text, data, and map viewers have Try Again when a file could not be checked. Data and map gain a Reload
  command on Cmd-R, which is on only while Try Again shows.
- **Checks:** `make fmt`, `make lint`, and `make check` pass. The full package run had 8,740 tests, 49 skipped and no
  failures. It ran before the last fix, which changed only the map viewer. After that fix, `MapViewerAppletTests` had
  341 tests, 4 skipped, and `MapViewerUITests` had 26, with no failures. Before it, the five viewer and file-open UI
  classes had 118 tests and no failures.
- **After the full run:** `CheckedFile.swift` was broken on purpose to prove a test, then restored. The implementer
  compared its hash with the tested one.
- **First review:** a wrong count for a drop of several files, no Try Again in three viewers, and a second look that
  held a place in the load queue. All are fixed.
- **Second review:** Try Again could drop unsaved map pins without a question. Reload could show an earlier file under
  the name of the current one. A script that reloads a text tab could skip the wait between helper restarts. All are
  fixed.
- **Third review:** after Save As, a map's Try Again could still ask for the old file. It is fixed and tested, and the
  fix was not reviewed again beyond the coordinator's own read.
- **Best guesses:** the second look runs before the load queue. Reload in data and map is on only while Try Again is
  offered. A script's reload keeps to the restart wait.
- **Gap left:** past the limit of 64, a drive that dies between the second and the third look still holds a place in the
  load queue. The bug file on opening files says so.
- **Flaky test:** `OpenWaitBannerTests.testAWindowOpenedBehindIsNamedInTheFrontOne` expected one order of two late
  answers. Its fix is a commit of its own.
- **Older bugs found:** both are on `main` too, and each fix is a commit of its own. A map whose file could not be read
  was saved over that file without a question, when the file still could not be read. macOS refuses the write for files
  with plain permissions, so only a file whose access list denies the read was replaced. Separately, Overwrite replaced
  a folder that sat at the map's path, with everything in it.
- **Left as it is:** a later Save over a file that still cannot be read asks again, since the map cannot tell that the
  file is unchanged.
- **Crash reports:** `xctest` reports on this Mac came from an `sshd` session, and the tests of this part ran in the VM.
  The three inspected do not hold `XCTAutomationSupport`, so they do not count.

### Scoped opens, clicked paths, and tab files

- **What it does:** opens that a read scope limits are approved one name at a time, and the helper looks at each name
  without following links. A path clicked in a terminal is checked and opened once. Saved tab files are read from the
  checked file. One way of routing files is left. The lookup messages are now version 7.
- **Checks on the final files:** `make fmt`, `make lint`, and `make check` pass. The full package run had 8,777 tests,
  49 skipped and no failures. The UI run of six classes had 61 tests and no failures.
- **Checks before the last review fixes:** ten more UI classes, `make test-helper-sandbox` with 33 tests, and `make
  fuzz` with 37, with no failures. The fixes after them did not touch the helper or its messages.
- **What widened:** the reach check over all of M6 added `PresentationUITests`, since slides and PDF pages under a run's
  folder grant go through the changed file code. It passed twice.
- **Review of the scope:** by trace, no way was found for a program to make uniterm or a helper open or read anything
  outside its scope. Nine smaller findings came with it. The worst let a script that had ended keep its lookup and its
  banner, and let two questions of one open come up at once.
- **Second review:** files of one open could land in a new window while a late file asked its question. The fix has a
  test that checks each window. The last fixes were tested and not reviewed again.
- **ADR check:** three confirmed conflicts and four possible ones. A program's late question now waits in the banner, as
  a user's does. The image viewer says Try Again. An ended script's lookups are withdrawn. The other four are new
  entries under ADR Deviations, each a run best guess.
- **Flaky tests:** `OpenWaitQuestionTests.testAMoveDuringTheReadOfAQuickFileCountsAsMovingOn` let a quick read run out
  of patience on a slow machine. Its fixture now keeps the read quick. It is part of this commit, since it needs the new
  fixture.
- **Checks of M6 not met as written:** a clicked path past its lookup can still hold a thread, until M8 and M9. The home
  folder is looked up even when it lies outside the scope. The user has not ruled on either.
- **Gap in a test:** the test that records each lookup of a scoped open sees only what is sent to the helpers. That
  uniterm makes none itself rests on reading the code.
- **Still open:** a clicked file that is swapped for a link after its check can be loaded again by the text and map
  viewers. Whether a clicked file should follow its path is the user's call. The bug file lists the choices.
- **Crash reports:** the package runs list aborts of the build's own decoder and converter helpers, as earlier runs did.
  Which tests cause them was not traced. None names uniterm.
- **Test cost:** the project has no `test-cost` target.

## M7: folder checks for terminals and other applets

### Terminals, panels, layouts, and scripts

- **What it does:** a folder check answers a folder, not a folder, or could not be checked, with a reason. It runs in
  the lookup helper, and ends when whoever asked is gone. A terminal whose folder could not be checked waits, says why,
  and offers Try Again and Start in Home Folder. Save Screenshot and Save Tabs no longer check their folder on the main
  thread.
- **Checks on the final files:** `make fmt`, `make lint`, and `make check` pass. The full package run had 8,814 tests,
  49 skipped and no failures. Five UI classes had 55 tests and no failures. Before the review fixes, 13 UI classes had
  138 tests and no failures.
- **Owed:** `OpenPanelUITests` covers the pane's own Open, which the last fixes touched. It runs with the next part.
- **Failure on the way:** the first full run failed one test, which lists the browser commands that may wait.
  `save-tabs` now waits for its folder, so the list gained it.
- **First review:** no security problem. A click into a waiting terminal could start a shell in the home folder once the
  drive was gone. It now starts one only in the folder itself. A failure in a pane without the keyboard was never read
  to VoiceOver. A picked or dropped path was still checked inside uniterm. All are fixed.
- **Second review:** a click on the blank part of the waiting view may take the keyboard without a new check. It was
  traced and not run. It is fixed in a commit of its own after this one, with a note on a canceled replacement.
- **Older bug fixed apart:** the File Explorer had the same VoiceOver fault.
- **Bugs closed:** the closed tab's waiting check, and two waiters on one path.
- **Best guesses:** the automatic check on focus is spaced by 1, 2, 4, then 8 seconds. An unchecked dropped file opens
  no tab. A terminal gains Reload Folder on Cmd-R, on only while Try Again shows. Each is in the Decision Log.
- **Limits:** a drive that dies between the check and the shell's start can still give a shell in the home folder,
  through the terminal library. When stuck lookups fill all 8 places of a drive, a new terminal there waits too.
- **Not done:** the check with a frozen NFS and SMB server in the VM was not repeated for this part.
- **Pictures for the user:** `m7a-review--terminal-unchecked-view--light.png` and `--dark.png` in the session's
  scratchpad. They do not show the later heading "This folder is gone".

### Read scopes, launch folders, and remembered approvals

- **What it does:** every folder that decides what a program may read, where it may start, or which remembered approval
  covers it is looked up in the lookup helper. A folder that could not be checked matches no approval and is never
  remembered. The launch prompt names the folder's real path, which is also what the approval covers.
- **Small fix committed apart:** a click on the blank part of a waiting terminal checks its folder again.
- **Checks on the final files:** `make fmt`, `make lint`, and `make check` pass. The full package run had 8,851 tests,
  49 skipped and no failures. Four UI classes had 31 tests and no failures on the final files. Before the last fixes, 14
  UI classes had 161 tests and no failures. That run held the classes the reach check asked for, and `OpenPanelUITests`
  ran in the round before.
- **Failures on the way:** one full run showed that the click fix let a shell take the keyboard unasked. The code was
  fixed. Another failed the test that reads the source of the launch code, since a signature had changed. Its two
  strings were updated, and the guard is as strict as before.
- **Frozen servers in the VM:** with a frozen NFS and a frozen SMB server, a terminal on the share waited, and one on
  the local disk started in 27 and 14 milliseconds. On NFS the stuck helper was gone 4.0 seconds after its terminal let
  go. On SMB it stayed until the server answered.
- **First security review and ADR check:** four gaps, all fixed. A revoked program could still start while its folder
  was looked up. A folder replaced by a link in that time could start a program outside its approval. A linked home
  folder could widen a remembered approval in one path. A restored program could start later without a new press.
- **Second security review:** one approved folder on a slow drive reopened the second gap. The launch folder is now the
  last lookup before the start. The coordinator read the final launch code. No third review ran.
- **Found by the implementer:** a folder swapped for a link while it is judged, and swapped back, passed too. It is
  closed.
- **Not tested:** a run that joins a review while its choice is being saved keeps waiting, by the code alone. The guard
  for a connection that has already closed has no test either.
- **Saved approvals:** the helper's real path differs from `realpath` for paths under `/System/Volumes/Data`, and for an
  unsearchable folder named in another letter case. Such an approval asks again. No saved-state version changed.
- **New entries under ADR Deviations, all best guesses:** `save-tabs` answers later, a program's `open-tab` fails where
  the user's New Tab waits, and a driver's start changes folder on the main thread.
- **Bugs filed:** a drive that stops just before a driver starts freezes uniterm. A remembered approval to read a folder
  follows that folder when it becomes a link. The second one is older than this work, and its four choices are the
  user's.
- **Crash reports:** the VM listed aborts of the document decoder, image decoder, and list converter helpers. None names
  uniterm. Their cause was not checked.

## M8: viewers' watches, bookmarks, and folder listings

### Bookmarks and the Trash

- **What it does:** the four viewers find a moved file, and learn whether a file is in the Trash, through the lookup
  helpers. A file that could not be checked is its own answer, with Try Again, also for a restored tab. A map never
  follows its bookmark on such an answer. A file on a healthy drive opens at once, and its bookmark is renewed after
  that.
- **Checks:** `make fmt`, `make lint`, and `make check` pass. The full package run on the final files had 8,893 tests,
  49 skipped and no failures. The sandbox run had 34 tests, the fuzz run 37, and five UI classes 118, all with no
  failures. Those three ran before one test file's last edit, and no product file changed after them.
- **First full run after the rebase:** this part's first package run was also the first on the rebased branch, and it
  had no failures.
- **Probe:** in the VM, `getRelationship` in the helper's sandbox told a file in the Trash from an ordinary one, on the
  startup disk and on a disk image. The VM has System Integrity Protection off, so a Trash that macOS protects from the
  helper was not tried.
- **Review:** no way was found for a map to take on a path that the user did not open. Five problems were fixed. A URL
  built without its kind looked at the disk on the main thread. A replaced map load was reported as a failure. A closed
  map tab kept a stuck helper alive. A damaged bookmark offered a Try Again that could not work. One As built line was
  wrong.
- **New check:** `scripts/check-file-url-kind.sh` runs in `make check`, and refuses a file URL built without its kind in
  the viewers, WindowKit, and SourceAccess.
- **Best guesses:** a bookmark is asked of the drive that it names while that drive is mounted. This was not tried with
  a frozen share. A bookmark is kept unless it is known to name another file. The rest are in the Decision Log.
- **Still open:** `appendingPathComponent` can look at the disk in the same way, and those calls were not swept.

### The helper's watches of files

- **What it does:** a lookup helper can watch one file by its name. It holds the file and its folder, watches again
  after a rename or a replacement, and reports a change of mode or owner. Nothing in the app uses it yet. File and
  folder watches now share one set of crash rules.
- **Measured:** the helper raises its own open-file limit to 10,240. A helper that was started with a limit of 256 then
  held 5,118 watches.
- **Checks on the final files:** `make fmt`, `make lint`, and `make check` pass. The full package run had 8,923 tests,
  49 skipped and no failures. The sandbox run had 36 tests and no failures. Fuzz had 37 tests and `FileExplorerUITests`
  12, with no failures, both before the review fixes. No message changed after them.
- **Signal 11 on the way:** four package runs crashed in one text viewer test, while clean builds passed. Five test
  targets built a type of `LookupServing` through a default argument without naming that module, so an incremental build
  kept their old objects. `Package.swift` now names it, in a commit of its own. The crash was reproduced on purpose, and
  is gone with the fix and no clean build. CI builds from scratch, so it could not meet this. Other default arguments of
  the same kind were not looked for.
- **Review:** one bug, in a watch that is lost while it is asked for again. The helper kept a watch that uniterm did not
  know of. It is fixed. Four statements and comments were corrected.
- **Best guesses:** a file that macOS refuses to open is looked at again, at waits that double from 0.5 to 5 seconds,
  for as long as the watch lasts. One bad file can end healthy watches on its drive, which return in turns. This is a
  new entry under ADR Deviations.

### Text and map viewers' watches

- **What it does:** a text or map tab follows its file through the drive's lookup helper. uniterm itself makes no file
  call for it, and holds no descriptor. Each link on the path is watched, and so is the final file. A change of
  permissions or owner now counts, which closes the bug on permissions.
- **When following stops:** a tab says "Not following changes" when its helper kept crashing, or when it may not open
  the folder. Reload brings the watch back. After uniterm ended a helper, the shown tab of the focused pane recovers by
  itself, at most once in 60 seconds. A hidden tab recovers when it is selected or its pane gains the keyboard.
- **Frozen NFS server in the VM:** with a text tab and a map tab on the share, a change to a local file showed after
  0.19 seconds. The two tabs closed in 0.03 seconds, and the share's helper was gone after 4.0 seconds. This was before
  the review fixes and was not repeated. SMB was not tried.
- **Checks on the final files:** `make fmt`, `make lint`, and `make check` pass. The full package run had 8,967 tests,
  49 skipped and no failures. `MapViewerUITests` and `TextViewerUITests` had 60 tests and no failures. Before the last
  two small fixes, those two classes with `FileExplorerUITests`, `ImageViewerUITests`, and `DataViewerUITests` had 113
  tests, the sandbox run 36, and fuzz 37, with no failures. The scope widened to the image and data viewers, since they
  share the tab container.
- **Reviews:** two. Neither found a way to lose a map edit or to save over a foreign change. Fixed after them: hidden
  tabs that recovered by themselves, a script's reload that reset the crash count, a skipped wait that an automatic try
  took over, a map with no way to ask for its watch, and a folder that can be searched but not listed.
- **An older fault, fixed:** the map's message and its buttons had no panel behind them, since the box had no height.
- **A flake, fixed:** a browser scroll test read the page's log before the page had heard of the wheel. It failed once,
  in a full package run. The fix is a commit of its own, with an entry in `spec/flaky-tests.md`.
- **Best guesses:** only permission errors give a watch up at once. Other failures are tried again, at waits up to 5
  seconds, and the tab says nothing meanwhile. After a refusal, access that returns is noticed only on Reload. The
  keyboard that arrives at a pane counts as the user's arrival, even when a program moved it there.
- **The check of file URLs:** `scripts/check-file-url-kind.sh` now sees a call inside a string interpolation. One call
  in the image viewer is corrected. This is a commit of its own.

### Images, and the end of M8

- **What it does:** the image viewer lists its folder, steps, prefetches, and opens images through the drive's lookup
  helper. uniterm holds no descriptor for the folder. A step that could not be checked keeps the shown image and offers
  Try Again. After half a second of waiting, the status bar says which image is being opened.
- **Frozen servers in the VM:** with a text tab, a map tab, and an image folder on the share, a step in a local folder
  and the closing of each tab were taken at once. uniterm quit in 0.2 seconds on NFS and on SMB. On NFS the share's
  helper was gone within 8 seconds of the last close. On SMB one ended helper stayed until the server answered, and was
  gone 7 to 14 seconds after that. The first runs were before the review fixes. The waiting step and a slideshow were
  repeated on NFS after them.
- **Checks on the final files:** `make fmt`, `make lint`, and `make check` pass. The full package run had 9,014 tests,
  49 skipped and no failures. `ImageViewerUITests` and `PresentationUITests` had 30 tests and no failures. Before the
  last round, those two with `FileOpenUITests` had 47 tests, the sandbox run 36, and fuzz 37, with no failures.
- **Reviews:** two, and an ADR check over all of M8. No way was found for a program to read more than before. Fixed
  after them: a program's folder that was renamed emptied the listing, a script's step that failed never ended its
  handle, a failed new listing left the wrong name, a step during a new listing was overridden, and Reload did not try
  an unchecked image again.
- **An older bug, fixed:** an image that loads aside could be asked for twice, and a refused one crashed uniterm. One
  test failed under load and led to it. The fix is a commit of its own.
- **Accepted check not fully met:** "steps through a folder's images as before". As built lists the differences. The
  user has not ruled.
- **Not built:** the image viewer watched neither its folder nor its image before, so there was no watch to move. Adding
  one is the user's decision.
- **Questions for the user:** whether the image viewer should watch its folder and image, and whether the messages of a
  restored tab should show on the status bar once the user acts in it.
- **ADR candidate:** something that could not be checked is an answer of its own. It is never read as missing, empty,
  allowed, or refused. It started before M8.
- **A false alarm:** a text file on the SMB test share showed a wrong last byte. The test server had written it so, as a
  comparison of the bytes shows.
- **M8 is done.** The commits are the ones under the headings above, and "Open and step through images in the lookup
  helpers".

## The rebase before M9

- The user asked for `develop` to be rebased onto upstream again before M9. It was done after M8, with a clean tree, and
  not pushed. The run still starts from the snip commit after "Schedule UTERM-089".
- 21 commits that had already landed dropped out, and so did one snip marker that had become redundant.
- One conflict: both sides had added an entry at the same place in `spec/flaky-tests.md`. Both entries stay. "Wait for
  the wheel in the page's log in the browser scroll test" is the only commit whose content changed.
- **Checks on the rebased tree:** `make lint` and `make check` pass. The full package run: Executed 9015 tests, with 49
  tests skipped and 0 failures (0 unexpected) in 1232.088 (1232.748) seconds. The reach check over M8 named three UI
  classes that had not run, `ExecPaneUITests`, `ScriptRunUITests`, and `WindowsUITests`. They ran with
  `MapViewerUITests`, `TextViewerUITests`, `DataViewerUITests`, `FileExplorerUITests`, and `FileOpenUITests`: 134 tests,
  no failures, no session outside the build.

## M9

M9 is built in six parts.

### The limit

- **What it does:** `DriveReads` gives reads of file contents 4 places for each drive. Each place has its own thread
  queue, and returns only when its read has returned. No viewer uses it yet, so a user sees no change.
- **Probe in the VM, with the server frozen:** a file's device number matches the mount table on NFS, SMB, APFS, HFS+,
  ExFAT, and FAT. `fstat` blocks on NFS and SMB. The last `close` blocks on SMB. `F_GETPATH` returns at once. A new NFS
  mount takes a new device number.
- **Checks on the final files:** `make fmt`, `make lint`, and `make check` pass. The full package run had 9,044 tests,
  49 skipped and no failures. No UI class ran, since nothing uses the queue. No helper or message changed.
- **Review:** no way was found to lose a place, return one early, or run more than 4 reads on one drive. Fixed after it:
  a source read again opened its file twice, a second take gave no file and no reason, a refused file lost its reason, a
  cancelled look counted as unchecked, and the result of a cancelled read was let go on the main thread.
- **Run best guesses:** one of the 4 places never goes to a table load, a prefetch, or a renewal. Waiting for a place
  has no time limit. One load that was stopped for low memory runs again at a time on each drive, where it was one for
  the whole app. A prefetch, a renewal, and such a load never go ahead of a view.
- **Deviations:** no early return of a place is built, since nothing calls for it. A device that no mounted volume has
  counts as a drive of its own.
- **Limit left:** a share mounted again under the same device number would share its places with reads still stuck on
  the old mount. NFS took a new number in the probe. A disk image on APFS took its old one.
- **Filed:** a driver package on a drive that does not answer holds a shared thread. The fix needs a design call.

### Tab files, PDFs, Markdown, and documents

- **What it does:** saved tab files, PDFs, Markdown, RTF, Word files, and the page index of a program's PDF take turns,
  4 for each drive. First opens, reloads, and Try Again all do. The older queues for saved tab files are gone.
- **What a user sees:** a viewer that waits for its turn says after half a second: Waiting for "Share". Other files on
  it are still being read. A document that cannot be copied because the local disk is full says so.
- **Frozen NFS in the VM:** with four PDF reads stuck, a fifth tab showed the waiting text, a local PDF showed at once,
  and each stuck tab closed in under 0.15 seconds. Four threads went on reading after the closes, as designed. A small
  proxy held back only the reads, since a server that drops everything holds the opens themselves. This run was before
  the review fixes. Markdown and saved tab files were not tried there.
- **Checks on the final files:** `make fmt`, `make lint`, and `make check` pass. The full package run had 9,076 tests,
  50 skipped and no failures. The sandbox run had 37 tests, fuzz 37, and `TextViewerUITests` with `FileOpenUITests` 51,
  with no failures. Before the review fixes, `PresentationUITests`, `MapViewerUITests`, `ScriptRunUITests`, and
  `ExecPaneUITests` passed too. No UI run opened a session outside the build.
- **Review:** no deadlock, no blocking call on the main thread, and no wider read scope was found. Fixed after it: a
  file without read permission lost its reason, a cancelled read of a tab file ran to its end, one stuck close could
  keep every later local copy on the disk, a file that ended early read as damaged, scrolling during a waiting reload
  was undone, and the waiting text could name a drive that nobody was waiting for.
- **Found by a package test and fixed:** a map tab closed while it waited gave back a decode slot that it never held.
  This part had caused it.
- **Run best guesses:** the document decoder gets a local copy of a file that is not on the startup disk. The copy has
  no name and only the user can read it. The waiting text is one shared piece. A document keeps its drive's place until
  it may decode, so the local copies stay bounded. A reload that a file watch starts ranks as a renewal.
- **Limits left:** the four tabs whose reads are stuck say only "Opening...", and do not name the drive. A saved tab
  file that waits shows the banner with Cancel, which does not name the drive either.

### Tables

- **What it does:** every read of a table's file takes a turn on its drive: CSV and the other text formats, workbooks,
  sheet changes, a restart, Try Again, and a load that resumes after low memory. The app-wide limit of four table loads
  is gone. Each drive runs at most three, and the memory ceiling stays.
- **What a user sees:** a table that waits for its turn names the drive after half a second. A load that stopped for low
  memory, and whose file cannot be checked when it resumes, keeps its rows, says why it stopped, and offers Try Again.
- **Measured in the VM, on its local disk, with an optimized build:** with three CSV files of 200 MB loading, a small
  fourth table showed after 0.84 to 0.91 seconds. One of the large files alone took about 0.8 seconds. A slower drive or
  larger files would take longer. That was not measured, and no rule was added for it.
- **Checks on the final files:** `make fmt`, `make lint`, and `make check` pass. The full package run had 9,096 tests,
  50 skipped and no failures. `DataViewerUITests` had 19 tests and `ImageViewerUITests` 22, with no failures and no
  session outside the build. `FileOpenUITests` passed before the review fixes. No helper or message changed.
- **Reviews:** two. Fixed after them: Try Again could bring back a filter that the user had cleared, a resumed load that
  could not be checked waited for ever with no way to try again, a closed tab with a stuck read kept its rows in memory,
  and a file that was replaced while its table waited went unnoticed.
- **An older bug, fixed:** Try Again dropped a saved sort and filter when only the open of the file had failed. Its test
  needs this part's code, so the fix is in the same commit.
- **Run best guesses:** a table load holds its place while it parses. The app-wide limit is dropped. The row notice of
  the image viewer is now a shared piece.
- **Filed:** a refresh of a table clears the highlighted rows. It is older than this work, and the fix needs a design
  call.

### Maps

- **A bug of its own, fixed first:** a save over a named pipe never ended, and later saves to that path waited behind
  it. The save now refuses a path that holds no regular file. It is its own commit.
- **What it does:** every read of a map's file takes a turn on its drive: open, reload, revert, the read before a save,
  and the checks after a change on disk. The read before a save and the checks have five answers: the bytes, missing,
  unreadable, could not be checked, and withdrawn.
- **What a user sees:** a save is refused when its file could not be checked. A bar above the map says so, says that the
  edits are kept, and offers Try Again. A map that waits for its turn names the drive after half a second. Reload is on
  when a check of the file could not be done.
- **Checks on the final files:** `make fmt`, `make lint`, and `make check` pass. The full package run had 9,138 tests,
  50 skipped and no failures. `MapViewerUITests` had 26 tests with no failures and no session outside the build.
  `CanvasUITests` and two browser save tests passed before the last fixes, which changed only the map viewer. The crash
  reports in the VM were the helpers' own deliberate test crashes.
- **Reviews:** two, with data safety first. Neither found a path that loses an edit, writes over a change that nobody
  saw, or reports a save that did not happen. Fixed after them: a check that came to be owed during a reload was lost,
  the user's own Reload waited without a word, a clean map counted as unsaved when its reload could not be checked, a
  file that never stops growing was read without end, and three messages or states of a save were wrong.
- **An older bug, fixed here:** after a Save As got past a save that was stuck, the next Save joined the stuck one and
  wrote nothing.
- **Run best guesses:** a save whose file could not be checked is refused. A check that could not be done stays owed,
  with no timer, and is silent unless the user asked. The read before a save goes first in its drive's line. A save
  compares the whole file, whatever its size.
- **To know:** a direct call of Save As while restored pins still load would write an empty map. No command or script
  reaches it, since Save As is off until the map has loaded. Code that offers Save As there must block it.
- **Accepted:** up to four files for each drive may hold their bytes while they wait to be parsed.
- **Not covered by a UI test:** screenshots are saved through the same code as change A. Only package tests cover that.

### The user's decisions of 2026-12-27

- The four rules on how folder watches recover are accepted. The pending override is gone from the proposal.
- An approval given through a link follows the link. An approval of a real folder that later becomes a link asks once
  more, and so does each approval saved before that change. It is built as a commit of its own.
- Every viewer follows its file in the same way. Tables and images will reload by themselves. That is UTERM-090, a draft
  with four open questions.
- Highlighted rows of a table follow the rows. A waiting open names its drive.

### Remembered approvals and links

The user's three rules of 2026-12-27 are built. An approval records which parts of a folder's path were links. A part
that was a link is followed wherever it leads later, with no question. A part that was real, and is a link now, asks
once. An approval saved before this change asks once. Remembered approvals to start programs in a folder had the same
gap, and follow the same rules.

Three review rounds and a last look, all for security, changed the design. The first version recorded one kind for the
whole path, so a real folder under /tmp could become a link with no question. A drive that stops answering behind an
approved link asked again, and so did a parent folder that was missing for a while. A record of one folder's link could
reach another folder's approval. Each has a test that failed first.

Best guesses, which the rules do not settle: a part that does not exist at the approval counts as real. A link that a
new target brings in at a written part asks once. When the link itself cannot be seen, uniterm asks. Allow for This Run
on a folder that could not be checked follows it. An older build keeps an entry with links as it is, and grants nothing
from it.

UTERM-004 is implemented, so its text stays. Three of its lines say that an unchanged request reuses its approval, which
is no longer always so. A correction of fact there is the user's call.

Checks: 9,184 package tests on a clean build, with 50 skipped, and 16 UI tests in the consent, run, and pane inspector
classes. Two small fixes came after that. For them, 174 package tests and the 14 consent UI tests ran. The next change
runs the full package tests over them. The crash reports all came from faults that tests inject into helpers.

Bugs: the missing module names in Package.swift, which crashed the canvas tests on an incremental build, are fixed. A
driver's live read grant follows a link that moves during the run. It is filed, and the change that lets drivers and
input folders follow approved links covers it.

The 36 UI tests that part 2 of M9 still owed passed after its commit: 2 for files opened by other apps, 26 for maps, and
8 for presentations.

### Images, and naming the drive

Every image off the startup disk takes its turn for its drive. It is then copied to an unnamed local file before the
decoder gets it, so the decoder never holds a file of a dead drive. The limit is 1 GiB. An image on the startup disk
takes no turn, since the decoder maps it. Markdown and run-folder images are read inside turns too, with their checks
unchanged.

An open that waits or is stuck now names the drive, as the user decided on 2026-12-27. The name comes from the mount
table in memory, or from the drive that the lookup has reached. When it is not known, the words stay without one.

The review found one regression before the commit. A step onto a neighbor whose copy was under way threw the copy away
and started again. The step now takes over that copy. A prefetch also never takes the last place of a drive.

Measured on a disk image mounted in the VM, in a debug build, over three rounds each. A 201 MB picture showed after 0.18
to 0.24 s, against 0.55 to 0.66 s before this part. Ten steps through 50 MB files took 0.58 to 0.62 s, against 1.49 to
1.62 s. A network drive was not measured.

Known gaps, also under As built: a lookup that reaches the drive only after half a second leaves a viewer's opening
words as they were. A link from one share into another can show the first share's name for a moment. The text for a PDF
page index that fails to read has no test, since nothing can inject a failed read there.

Best guesses: USB disks are copied too. The waiting folder view asks for the name again a few times over about 7.5
seconds, then stops. A failed prefetch says nothing. A name longer than 40 characters loses its middle.

Checks: 9,211 package tests on a clean build, with 50 skipped, 37 helper sandbox tests, and 84 UI tests. The last fixes
to the drive names came after that. For them, 2,557 package tests, with 12 skipped, and 76 UI tests ran. The screenshot
review class passed before the review fixes, and did not run again. The crash reports all came from faults that tests
inject into helpers. No UI run reached a process outside the build.

### Driver and input folder approvals

Approvals of driver packages and of input folders now follow links by the rules the user set for controllers on
2026-12-28. A driver's read grant holds its links while it runs, which fixes the driver bug filed that day. The user
also settled what happens when the input file itself is a link. The approval is then for the real folder of the file,
and another folder asks again. At the user's request, `docs/scripting.md` shows the rules in a table with examples and
reasons.

The command now sends the input folder as it was written, next to its real folder, under message tag 23. Tag 18 is
refused by name.

The review found one hole before the commit. When uniterm could not check that the written folder leads to the real
folder a program sent, it took the program's word. The sheet could then name one folder while images came from another.
uniterm now uses the real folder only after its own lookup confirms it. The first full package run also caught an image
served from a folder that differs by case alone. Both are fixed, with tests that failed first.

The driver read panel now lists the folders right after its first sentence, with a count when there is more than one.
The launch prompt shows why it asks again, and that a trust choice follows links, right under the package name. The
controllers' sheet shows these after its identity lines, so the two differ in order. The sentence that a listed link is
followed when it moves during a run still needs scrolling in the read panel.

Best guesses: a real path without links is covered while it lies where an approved link leads now, outside the protected
places. This holds for drivers and input files, and controllers have no such case. A relative path starts at the real
path of the working directory, so `cd ~/slides` and then `deck.md` records the real folder. An input folder that could
not be checked is followed wherever it leads for a run the user allows, as a controller's path read is. A driver that
names another spelling of a folder behind an approved link asks once more.

Not reproduced: a mount folder whose name differs by case from the volume's own name. The VM answered with the folder's
name on APFS and HFS+. The test supplies the other answer itself, so it pins the guard and not a real mount.

Checks: 9,246 package tests on a clean build, with 50 skipped, and 79 UI tests. After the last two small fixes, 3,374
package tests, with 5 skipped, and 15 UI tests ran. The 37 fuzz tests passed before the review fixes, which changed only
a comment in the wire files. The crash reports all came from faults that tests inject into helpers. No UI run reached a
process outside the build.

### The frozen servers

The app ran in a VM against an NFS export and an SMB share of its own, both on loopback. The SMB server was impacket's.
The NFS mount used `port=12049,actimeo=600` through a proxy that holds back READ calls. A freeze either dropped every
packet or held only the reads. Probe tests and rig scripts are not in the repo.

| Item | NFS | SMB |
| ---- | --- | --- |
| 4 places filled, by viewer: text, Markdown, PDF, table, workbook, map, image, step, slideshow, saved tab file, program's open | 4 drive threads in `pread`, no shared or main thread | The same. A slideshow filled 3, and a fifth read 4. Some runs had one more thread closing a lookup |
| Local opens while frozen | 0.1 to 0.3 s. A first Markdown view 1.2 to 1.71 s | 0.1 to 0.29 s. A first Markdown view 1.2 to 1.7 s |
| 20 tabs opened and closed | 4 threads blocked | 4, or 5 with a lookup's close |
| Words | Name the drive | Name the drive |
| `statfs` or `getattrlist` on the share for the names | None, over the text, image, program, tab file, and reload runs | None, over the viewers' runs |
| Decoder's descriptors of the share, and bytes of a cancelled copy | 0 and 0 | 0 and 0 with reads held. Not measured with packets dropped, where `lsof` hangs |
| Reload of text, Markdown, PDF, image | Waits and names the drive | The same |
| Reload of table, workbook, map | Off, so nothing waits | The same |
| Edited map: save and Revert | Waiting words, edits kept, file unchanged, the save lands after the thaw | The same |
| After the thaw | New opens in 0.2 s | 0.06 to 0.2 s. After one short drop, 4 reads were still stuck 10 s after it and the first new open failed |
| Remount while reads are stuck | `umount -f` ends them. A new read took 0.15 to 0.17 s | A new mount, with the second mount of the same server name gone, read in 0.2 s |
| 200 MB image on a healthy share | 1.18, 1.18, 1.26 s. Before the image part 0.88, 0.88, 0.91 s | 1.77, 1.71, 1.98 s. Before it 1.70, 1.51, 1.55 s |
| Quit with 4 reads stuck | Ends in under 0.4 s. One stuck lookup helper can stay until the server answers | Does not end. See below |

The Markdown time was the same before M9, 1.69 and 1.22 s for a first view, and 0.03 s with another Markdown view open.
It is WebKit starting.

With the SMB server, a shell's read of a second mount of the same server name was held too, since both mounts share one
session. So a remount check there needs the second mount gone.

#### Quit on SMB

With one or four reads stuck, Cmd-Q closed the windows within 2 s, and Finder came to the front. The Dock kept uniterm's
tile with its dot. uniterm and one lookup helper showed as exiting and stayed until the server answered, about 112 s in
the runs that waited. `kill -9` had no effect. A click on the Dock tile started nothing, and `open` failed with error
-600. The layout was written during the quit with every tab, and its locks were free.

macOS showed "Server connections interrupted". Disconnect All ended the old process while the server stayed silent. So
did `umount -f`. uniterm then started, restored its windows, and said of an unreachable file that it could not be
checked. A stuck lookup helper with no stuck read did not hold uniterm.

#### Saves and Apple's SMB server

impacket wrote a zero byte in place of the last byte of a 491-byte map. A plain write and rename from the same mount did
too, so the fault is that server's. Apple's SMB server wrote all 491 bytes, as did NFS.

On Apple's server, a save over another user's file of mode 644 was refused, in a folder the mounted user may write.
`FileManager.replaceItemAt` refuses a target that the user cannot write, with errno 13, before it renames. A plain
rename is allowed there. The call predates this work, so it is filed and not changed.

#### Defects found and fixed

A reload of text, Markdown, PDF, or an image, a map's save, Revert, and reload, and the data viewer's Try Again each
waited with no words. Each has a test that failed first.

#### Not run

A restore while reads were stuck, and anything on real hardware or a real server.

#### Checks

On the first tree of this part: the package tests in a VM ran 9,255 tests, with 50 skipped and no failure. The UI
classes of the five viewers and of file opens ran 118 tests with no failure, and reached no process outside the build.
The 12 crash reports of the package run all came from faults that tests inject into helpers.

#### After the review

The review's findings were fixed, each with a test that failed first where a test can show it: the words of a map's
save that outlived it, words that blamed the drive for a decode or a parse, a Save As that said nothing, and a save
that said its wait twice. A table's Try Again was traced and left: it reads and parses its file in one pass, so it has
no point where the drive's part ends before the rows do.

The same change set holds three things beside this part. A local copy now leaves at least 10 GB free on the disk, which
the user set. A file whose copy would leave less opens without one, and the decoder gets the file itself, so with a full
disk and a dead drive together a decoder can wait on the drive. This replaces what the parts above say of a full disk
and of a decoder that never holds a dead drive's file. A launch removes the names an ended uniterm left in the copies'
folder. A save flushes the new file and checks its size before the swap. Escape cancels a close question.

A second look at these changes found three more, fixed with tests that failed first where a test can show it. A volume
with no flush saves as it did before. Copies under way count each other's bytes against the reserve. A closed map tab's
save says nothing of a drive.

On the final tree, `make lint` and `make check` passed. The full package run before the second look ran 9,274 tests,
with 50 skipped and no failure. After it, the test targets of the changed files ran 1,363 tests, with 11 skipped and no
failure. The UI classes of the map, image, and text viewers, the browser, the remote browser, and the canvas ran 126
tests with no failure, and reached no process outside the build. Every crash report came from a fault that a test
injects.

#### Triage by the coordinator

The first review had 5 findings and the second 4, all low, and all were accepted. The ADR check over the whole milestone
asked for two ADR-07 deviations, which the proposal now records: reads stay in uniterm, and the places of a drive are
shared by all panes. Its ADR-14 concern was dismissed, since the user decided the link rule and the approval sheet
states it.

Limits that stay: on a disk with no room for a copy, one stuck decode can make a healthy image report that it took too
long. The 10 GB reserve counts one uniterm's own copies, not what other programs write meanwhile.

Test cost: the project has no `test-cost` target.

### Table highlights

The user decided on 2026-12-27 that a highlight follows its rows. The data viewer now keeps it by each row's number in
the file, through a sort, a filter, and a load that adds rows or ends. "Keep table highlights on their rows" holds it.

Best guesses:

- A highlighted row that a filter hides is highlighted again when it shows. Once the user clicks in the table or changes
  the highlight, the hidden rows are forgotten. So nothing that the user cannot see is ever selected.
- A new read drops the highlight: another file, a sheet change, Try Again, or a restart after memory pressure. Finding
  rows again in a changed file is UTERM-090's work.

Measured with an optimized build on 5 million rows, in a window that was not shown. Select All and then a sort costs a
few milliseconds. During a load slowed to 103 seconds, with half the rows highlighted, each result held the main thread
for 48 to 77 ms, against 7 to 11 ms with no highlight. That was 4.4% of the load. VoiceOver was not tried.

The review had one low finding, which is fixed. When highlighted rows traded places in a sort, the arrow keys went on
from another row.

A second defect was found and fixed in "Say a sorted table as soon as it takes effect". A sorted result took effect up
to 250 ms before the view heard of it, so opening a cell could show another row's value.

Checks: 344 package tests with 1 skipped, and 20 UI tests of the data viewer, with no failure. Other fixes were in the
tree while they ran.

### The reach check of M9

It found no defect and three UI classes that had not run since the code they reach last changed. They then ran on the
tree with the table highlight fix in it, with no failure: `PresentationUITests` 8 tests, `ExecPaneUITests` 10, and
`DirectoryWaitUITests` 3.

## Row review

Two reviewers and an ADR check read the whole range. Neither reviewer found a loss of data, a deadlock, a leak, or a
security defect that this work brought in.

- Fix: the old walk for scoped opens has no caller in the app, but most of its safety tests still run it.
- Fix: a way to open a document by its path is used only by tests. A doc comment sits on the wrong method. The
  proposal's Updated date and this report's status table were behind.
- Fix: the proposal lacks a deviation from ADR-15 P1 for the image folder that a program's tab does not find again. Two
  deviations no longer matched the code in full.
- Trace: a tab that a program opened may show a file outside its scope after the file is replaced with a link. This is
  older than the work.
- Trace: the browser looks for a finished download's file on the main thread.

ADR candidates: "a question that could not be answered decides nothing" passes the bar, with two open points in the
Decision Log. "A remembered approval names the path as written" would be an amendment to ADR-14 P10, not a new ADR.

### What the fixes did

- "Test scoped opens through the walk the app uses" deletes the old walk and moves its tests to the real one. The rules
  were broken in 14 ways in a scratch copy, and each break failed tests. No moved test found a fault in the real walk.
- "Judge a program's view of a tab by the files it really read" closes gaps that are older than this work. Tests
  confirmed each before its fix.
- The map save race test pressed Stop Saving before the save's first question. Nothing was written, and the save did
  stop. This run's fix was dropped in the rebase, since upstream had its own: "Hold a map save's read only after its
  first question is answered".
- "File the download check that can hang on a stuck drive" files the browser's check on the main thread. It is traced,
  not run.

### What a program could see

A program with read access to a folder and to panes could open a file there, replace it with a link to a file outside,
and have the tab read it again. Captures, searches, titles, and lists then told it about the outside file. This held for
text, maps, and tables, and for the names in an image folder. A Markdown file in the folder could also show an image
from outside it in a capture.

Each read now records the real path of the file it opened, and a program must be allowed every one.

Best guesses:

- A tab stays hidden from the program for that path, even after the file is put back. A data tab is told again once the
  path is loaded again, since its old rows are gone.
- The user still sees an image from outside the folder. The program's capture is refused, and stays refused for that
  document in that tab. Its text and title stay readable. The other choice was to hide such images from the user too.
- A file whose real path the system cannot name is refused. So can a hard link be, when its other name lies outside the
  folder.

### The final review

The run has one row, so the last review took the row's fixes, with the ADR check of the same range. Its first pass found
the Markdown images. Its second pass found no security or data safety defect, two sentences in `docs/scripting.md` that
said too much, and two rare cases in captures. All are fixed.

`proposals.py freeze` lists older edits in UTERM-003, 017, 037, 042, 058, 062, 071, 072, and 075. This run did not make
them.

### The last full run

The first full `make test-package` on the reviewed code failed one of 9,310 tests,
`testAHelperStartedWithALowLimitHoldsHundredsOfWatches`. The test process held 271 descriptors, and the test had set its
limit to 256. Before the row review's fixes it held 159.

- 95 of the new ones came from the in-process lookup doubles this run added. Nothing ended them. An ended pool closes
  its sockets, so the pool was not at fault.
- Most others were older tests that kept their sockets.
- One was in uniterm. A script's connection outlived its listener while an event stayed unread. The app lets a listener
  go only as it quits, so no user effect was found. "Release a script's connection once its listener is gone" fixes it.

At the same point the process now holds 20. About 12 closed sockets still stay to the end of a run, and were not traced
to their tests. The final run passed 9,312 tests, with 50 skipped. It left no crash report on the Mac. The VM's folder
has four, all from faults that tests inject. Whether two of them are from this run was not checked.

### Test runs and VMs

The user asked that no run wait for a VM while another is free. "Give every VM test run the first free VM in the list"
ignores `UNITERM_UI_VM`, and drops the preference for the VM used last. `make test-ci` passes.

### The rebase

The user asked for `develop` to be rebased onto `upstream/main` once the work was done. 154 commits had landed there
already and were dropped. The one conflict was the map save race test, where upstream's fix stays. Two redundant snips
were dropped.

On the rebased branch, `make check` passes. `make test-package` passes 9,312 tests, with 50 skipped.
`ScriptOpenUITests`, `ScriptRunUITests`, and `ControllerRunUITests` pass 13 tests, and reached no process outside the
build.

Three `xctest` crash reports on the Mac, from 17:04 to 17:05 on 2026-12-28, match the time of a `make test-ci` run,
whose fixtures abort a stand-in for the test process on purpose.
