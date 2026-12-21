# UTERM-078 M1 to M2: A Page May Enter Fullscreen Under a Bound

<!-- session-report owner: 606115b8-aadf-45c6-90b4-f213985b9e2e -->

Work-queue run started 2026-12-19, row 1 of 2. A browser page can enter fullscreen once this row lands. A program's entries
are bounded by its budget, and a busy page cannot keep the screen.

## Run state

- The run's base commit is the snip after "Ask whether a launcher entry can be clicked only once it shows". The user rebased
  `develop` onto upstream after planning and before this base was recorded. No commit's content changed.
- The specs live in the code repo, so the code commits are the specs commits.
- The run is serial, on `develop`. It pushes nothing.

| Milestone | Run status |
|---|---|
| UTERM-078 M1 | DONE |
| UTERM-078 M2 | DONE |
| UTERM-080 M1 | QUEUED |
| UTERM-080 M2 | QUEUED |
| UTERM-080 M3 | QUEUED |
| UTERM-080 M4 | QUEUED |

No row is held or blocked.

### CI evidence for waiting rows

`make ci-waiting-evidence` ran right after the plan was approved, since plan mode refused it. Nothing has fired.

- The remapped shortcut test, which UTERM-060 M5 waits on: WAITING.
- The next first-try measurement: WAITING, 46 of 50 runs.
- All five flaky-test entries with a Count line: WAITING.
- GitHub would not serve the logs of 57 jobs. This run has not read why. The UTERM-082 M6 report found 57 such jobs earlier on
  2026-12-19, all cancelled.

## Best guesses in the approved plan

- **`AppletHost` gains a silent budget query.** The proposal's "needs no new host method" holds for the charge only.
- **Any mouse button the user presses clears the mark, the middle one included.** Scrolling does not.
- **Raw `emulateUserGesture` marks the tab for a worker target too.** The decision names the call with no exception.
- **Probes run in the `uniterm-ui` VM, on its macOS version.** A probe on the user's Mac would take over the screen.

## M1: A tab knows when a program acted last

Status: DONE. Commits, in order: "Read the smoke check's counter in the paused frame", then "Charge a program for what its
scripts open in a page". The second carries the proposal.

### What the probe found

The method and readings are in the proposal's As built block. In the VM, on macOS 26.6.2 (25G83), one run per case:

- A uniterm panel showed over a busy fullscreen page, and took a click and keys. So M2 builds the panel, not the fallback.
- WebKit's window was gone after the content process ended. The decision on ending a busy page does not reopen.
- With the web view removed and `closeAllMediaPresentations` sent in the same turn, the window left the screen while the page
  was still busy. `fullscreenState` went on reading in fullscreen until the process ended.

### Checks

| Check | Result |
|---|---|
| The 9 new and extended applet tests, on the unfixed code | all failed, for the reason each gap describes |
| `make lint`, `make check` | pass |
| `BrowserAppletTests`, `BrowserInspectorTests`, `ProgramBudgetDocsTests`, in the VM | 1184 tests, 21 skipped, 0 failures, 304 s |
| `BrowserRemoteUITests`, in the VM | 11 tests, 0 failures, 122 s |
| `test-webkit-smoke`, in the VM | pass, 84 s |

The scope was the plan's, and nothing widened it. The change reaches an access boundary, a program's budget, which calls for
the full suite by default. `CLAUDE.md` "Test Scope" overrides that. The tests that need the new inspector type could not run
on the unfixed code, since they do not compile there. The smoke fix was not run as a tree of its own. It was run with M1.

The UI run reached no process outside the build, and left no crash report. Each package run left one `ListConverterHelper`
abort report. `ListConverterJobTests.testACrashingHelperEndsTheConversionWithoutTakingTheAppDown` causes it on purpose.

### The compatibility record

M1 changes the inspector adapter, so the record had to be made again. The smoke run first failed at "a resume runs the page
again". The base commit failed the same way on 25G83. The cause was the check, which read the counter through a call WebKit
refuses on a paused page. Why the check passed on 25G342 is not known.

- The new record covers 25G83 only. All 14 capability results match the old 25G342 entry.
- The private capabilities, such as the debugger and the console watch, are off on 25G342 until `make test-webkit-smoke` runs
  there. The user's Mac runs 26A425, which neither record covers.

### Review

- Fixed: inner inspector calls defaulted to no activation, so a forgotten one failed only at run time. The defaults are gone.
- Fixed: the As built block drew wider conclusions than one run per case supports.
- Fixed: overlong lines in `docs/scripting.md`.
- Dismissed: `programInput` is readable inside the module. M2's charge reads it.
- Left as is: a command the bridge refuses after the send still leaves the mark. The proposal sets the mark at the send.
- `adr-impact`: consistent with ADR-14 and ADR-13. No conflict, deviation, or uncovered decision.
- The smoke check's fix came after the review, so the row review covers it.

### Best guesses

- **Raw activation marks only when the message asks for it and the controller holds browser input.** Without the permission
  the message is refused, so it gives the page nothing.
- **A history mouse button clears the mark.** The decision says any mouse button the user presses.
- **M2's panel still appears after a tab switch, even when the screen is already free.** The proposal says only the page
  leaving fullscreen ends the 10 s. If this is wrong, M2 drops the panel for that case.

## M2: Fullscreen works, and neither a program nor a busy page can keep the screen

Status: DONE. Commits, in order: "Keep a program's keys out of the app menu", then "Let a page fill the screen, and bound who can
hold it". The second carries the proposal and this report.

### Awaiting the user

- **A closed page inside WebKit's window.** The user decided on 2026-11-08 that no closed view is held, since that crashed
  WebKit on macOS 26.7.2 in CI. uniterm holds none. WebKit keeps the view until its own exit ends: 10 to 90 ms, about 0.6 s
  after a lost process, and up to 1.1 s while entering. A page too busy to finish entering is closed after 5 s. One that
  answers later keeps its view until its process ends. No run covered 26.7. The run asked the user whether this is
  acceptable, and went on.

### The crash, and how it was settled

The app died in most runs of a test that closes a busy fullscreen page. No macOS crash report was left, only exit status 1.

1. The first fix held the closed view for up to 5 s. It was rejected. It broke the user's decision above, and a page busy for
   longer could still crash.
2. A fresh agent ran the old behavior with zombies on. The log names the freed object: `-[BrowserApplet.BrowserWebView
   nsli_layoutEngine]: message sent to deallocated instance`. Eleven dumps show three forms of the same fault: 5 on a saved
   constraint, 4 on a null pointer, and 2 on a dropped answer.
3. The fix gives WebKit no constraints of the pane's to save, and no longer pulls the view out of WebKit's window.

| Run | With the fix | Without it | New layout alone |
|---|---|---|---|
| Zombies on | 28 closings, no message to a freed object, 28 views freed | 8 of 21 runs crashed | 1 of 18 crashed |
| No debugger or zombies | 30 of 30 tests passed, 80 closings | 3 of 15 passed | 12 of 15 passed |

### Checks, on the final tree

| Check | Result |
|---|---|
| `make lint`, `make check` | pass |
| `test-package`, in the VM | 7643 tests, 45 skipped, 0 failures, 924 s |
| `BrowserFullscreenUITests`, `BrowserUITests`, `BrowserPageUITests`, `BrowserRemoteUITests`, in the VM | 63 tests, 0 failures, 924 s, no process reached outside the build |

The scope was the plan's, and nothing widened it. After the full runs, one phrase changed in `docs/scripting.md` and in the
proposal, and lint and check ran again. The menu-key commit was checked on a copy of HEAD plus its six files: lint, check, 82
package tests, and its UI test.

An earlier UI run reached one process outside the build, `DictationIM`, pid 1561, inside the VM. A program's typed "d" had
started Dictation. The menu-key fix ends that.

### Reviews

- **First review:** three bugs, all fixed. A closed busy tab left its process spinning, End Page could claim success, and the
  limit line could name the wrong program.
- **Second review:** eleven findings. All are fixed, or gone with the code they were about. The main one let a program with no
  turn show a fullscreen.
- **Third review:** two blockers, fixed. A dialog open for more than 10 s raised the panel over a healthy page. The native
  full screen test had never entered full screen. Its smaller findings and notes are fixed too.
- A design critique found that a page loses its fullscreen function when the preference is off as its prototypes are first
  touched. The macOS build was not the cause.
- `adr-impact`: no conflict. It ran on the first version of M2. The row review covers the final one.

### Best guesses that most need review

- **A load after a program's refused input may get no fullscreen until a reload.** It gets fullscreen only once the old page
  is seen to hold no activation. On a macOS build the compatibility record does not cover, that is never seen. The user's
  Mac, on 26A425, is one. Pages no program drives are not affected.
- **A call that timed out or was cancelled does not count as answered.** The page may still run it. This can deny fullscreen,
  and never allow one.
- **The panel still shows after a tab switch when the screen is already free.** It then takes no keyboard.
- The rest are in the proposal's Decision Log, tagged as work-queue best guesses.

### Bugs found

- A program's keys could run menu items. Fixed, in its own commit. It predates this row.
- A crash of uniterm leaves no macOS crash report. Filed as `20261220-a-uniterm-crash-leaves-no-macos-crash-report`.
- Two flaky package tests, not caused by this row. Both are in `spec/flaky-tests.md`.

### Agents

The first implementer ran for about six hours over two rounds. A fresh one took over for the crash and the second review's
findings, since the first fix broke a user decision.

### Left to the user

- VoiceOver on the panel.
- Fullscreen on real hardware, with uniterm's window in native full screen and without, on macOS 27.
- Whether Replace Page closes a WebKit window that a tab switch left up.

## Row review and finish

The row review found two more ways the panel could name a healthy page: an Esc typed beside a page that fills another
Space, and a tab switch while the page waited for the user's own answer. Both are fixed, with tests that failed first, in
"Ask about a stuck page only when it holds the screen". The same round fixed an older bug, a dialog card left over a new
tab, in "Show the right dialog card when a new tab opens". `adr-impact` found no conflict. Its one plausible finding, on
ADR-05 P4, was traced: the watch of a closed page ends as soon as WebKit's window is gone, and the proposal now says how
it meets P4.

Checks on the final tree: `make lint` and `make check` pass, `test-package` ran 7649 tests with 45 skipped and 0
failures, `BrowserFullscreenUITests` and `BrowserRemoteUITests` ran 35 tests with 0 failures, and the smoke run passed.
The first smoke run lost `browser/profiler` to a crash inside WebKit's JavaScript compiler, and a second run passed.

### Newer macOS builds

The user asked why macOS 26.7 could not be tested. The UI test VM could not update in place, since its image has no
recovery volume. A copy of it gained the 5.4 GB recovery container from Cirrus Labs' `macos-tahoe-vanilla` image, about
1.3 GB of download, and then updated to macOS 26.7.4 (25G429). A copy of another account's macOS 27.3 VM gained the pinned
Xcode.

| Build | Fullscreen UI tests | Browser package tests |
|---|---|---|
| 26.7.4 (25G429) | 17 passed, 5 failed at the controller step | 1040 run, 21 skipped, 0 failures |
| 27.3 | 17 passed, 5 failed at the controller step | not run |

- Every closing and process-ending test passed on both builds, with no crash of uniterm. The crash that made the user rule
  out holding a closed view came from macOS 26.7.2 in CI. 26.7.4 may have a fixed WebKit, so this does not prove 26.7.2.
- The five failures were a test fault. On a build the compatibility record does not cover, the private capabilities stay
  off, and the scripts stopped at their first check. Their skip sat inside an assertion, so it read as a failure. Fixed in
  "Skip the fullscreen controller tests where WebKit's record says no". Programs themselves worked on both builds.
- The user asked whether WebKit may briefly hold a closing page. They answered by asking for these tests, and gave no
  further ruling. The results are what the run has to offer them.

## Status

Both milestones are DONE, UTERM-078 is implemented, and its row is in `history.md`. Nothing is pushed.

## Final review

- Reviewed the whole run, including an ADR review. The range adds or edits no ADR, and nothing violates one.
- Four findings, all fixed in "Record that the fullscreen bound now spares another tab's dialog" and "Name what the image zoom lease holds when its budget check fails":
  - UTERM-078's bound decision is marked superseded in part by UTERM-080, and its Impacts line about `cancelOperation` is corrected.
  - `docs/scripting.md` says when a page waiting in its own dialog is asked about.
  - The flaky `ImageZoomTests` entry gained tracing that names the extra 8192 bytes at its next failure.
  - Long comments were rewrapped.
- Checks: `make lint`, `make check`, `ImageZoomTests` (29 tests, no failures).
- Left for the user: freeze hunks in UTERM-003, 017, 042, 058, 072 and 075, all with origin `other`. They predate this run.

## Run state

The run is done. Every milestone of both rows is DONE. UTERM-080 stays `accepted` until the user answers its two pending overrides.
