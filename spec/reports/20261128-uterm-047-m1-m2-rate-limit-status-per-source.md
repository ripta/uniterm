# UTERM-047 M1-M2: rate-limit status per source

Started 2026-11-28, as the first row of a `/work-queue next 6` run. Every commit is in this repo, on `agent/petunia`.
This report carries the run's state. Later row reports link here.

## Run state

The run's base is "Deprioritizing CI-triggered checks that have not triggered in a while".

`make ci-waiting-evidence` reported every waiting row WAITING. The launcher scroll test was at about 29 of 33 clean
runs. The remapped shortcut test had no CI failure. No app job reached its 38-minute limit. GitHub would not serve two
app job logs, so those were not read. UTERM-060 M5, UTERM-060 M7, and UTERM-045 M4 are held for this run.

The run first finished the paused `next 8` run's carry-over: UTERM-064 M1's row review and finish, then that run's
final review. See [the UTERM-064 M1 report](20261128-uterm-064-m1-programs-name-their-targets.md) and [the UTERM-023
M1 report](20261128-uterm-023-m1-the-command-starts-clean.md).

After UTERM-064's finish, the branch was rebased onto `upstream/main` at "Merge pull request #147". One redundant snip
was dropped. Another session's uncommitted history fix had held the rebase until it committed.

| Row | Milestone | Run status |
|-----|-----------|------------|
| UTERM-064 M1 (carry-over) | M1 | DONE; row reviewed; UTERM-064 implemented |
| Paused run's final review (carry-over) | | DONE |
| UTERM-047 M1-M2 | M1, M2 | DONE; row reviewed; UTERM-047 implemented |
| UTERM-070 M1-M5 | M1, M2, M3, M4 | DONE; row reviewed; split, M1-M4 moved to history |
| UTERM-070 M5 | M5 | not built; the user's check, queued as its own row |
| UTERM-019 M1-M2 | M1, M2 | DONE; row reviewed; moved to history |
| UTERM-019 M3 | M3 | DONE; row reviewed; moved to history |
| UTERM-054 M5 | M5 | DONE; row reviewed; UTERM-054 implemented |
| UTERM-019 M4-M6 | M4, M5, M6 | DONE; row reviewed; UTERM-019 implemented |
| Run final review | | DONE |

Base of each row: UTERM-047 M1-M2 starts at "Mark UTERM-064 implemented and move its finished row to history", or at
the paused run's final-review fix commit if one lands.

## Best guesses from the plan

- The paused run's UTERM-064 row review, UTERM-064's finish, and its final review run first. Its recorded base was
  gone after an earlier rebase. The user chose the merge of PR #137 as that review's base.
- UTERM-070 M5 is the user's check alone. It stays open in a row of its own, and UTERM-070 stays `accepted`. If
  wrong, M5 would be marked DONE and UTERM-070 implemented.
- UTERM-019 M1 adds the pane capture power to the descriptor, since it runs before UTERM-054 M5.
- Another session's uncommitted edits stay out of every commit. A file shared with one would commit by hunk.

## UTERM-047 M1

### What was built

- A libghostty patch drops the app-wide one-per-second notification limit and the 5-second repeat drop. It bounds
  each terminal on its read thread, before the shared 64-message app mailbox: a bucket of 4 refilled every 250 ms,
  and at most 4 notifications in flight. One terminal at its cap holds a sixteenth of the mailbox, and main-thread
  work stays at 4 notifications a second per terminal. A notification that does not fit is dropped and counted.
- The drop count reaches uniterm as a count-only message once the bound eases. At close, the view pulls the count
  from libghostty before it clears its handler and frees the surface. The count is a history-only row under the
  pane's source, not a `uniterm` line.
- A script's status source is keyed by its terminal session, so a loop of runs in one tab is one source. A REPL and
  an approved external program each keep their own key and label.
- Labels come from the transport, through the same requester logic as the Questions pane. A self-reported name shows
  only marked "(unverified script)". The history label ends in "(source N)", so two sources never share one.
- A pane titled like the host reads with its pane kind. The check drops combining marks and default-ignorable code
  points, and treats blank-drawing letters as spaces.
- Script sources take no producer slot. At most 256 are kept, least recently used first, and a pane close forgets its
  own and drops their waiting lines.
- A script's post goes to the window that holds its pane. A source whose window is gone is refused, not routed to
  another window.

### Best guesses

- No code path grants a connection a pane. Only ancestry and a REPL bind a connection. So the grant check holds
  vacuously, and an approved external program is tested in its place. The user's decision "Key a script's posts by
  its terminal session" also says a connection with no binding cannot post. That is no longer true once an external
  program is approved. A Pending override beside the decision recommends the corrected wording. If a grant path is
  coming, its label needs a second pass.
- The close-time count is a call the view makes before the free, not a message. libghostty drops a closing surface's
  queued messages. The user's decision says the patch sends the count at close, so a Pending override beside it
  restates this. A drop after the close request is not counted.
- The history label's suffix is "(source N)" in place of "(script N)". The bar adds the number only when the name
  reads as the host.
- Window routing landed in M1, since without it a pane close in one window would drop another window's lines. M2
  still checks it with another window active.
- A quit closes no terminal views, so no close-time count is taken at quit. Status history is not saved, so nothing
  a person can see is lost.
- The braille blank, U+2800, still passes the host-title check. No Unicode property names it, so it is not
  hand-listed.

### Review

- Reviewer: no defect in the patch's thread safety, the close-time pull, or the source bound.
  - Fixed: the close-time wording in M1's checks was amended with markers. Every amendment's log entry now quotes the
    prior text. The As built names no files or commands.
  - Fixed: the run had amended the M1 check about "a connection the user granted a pane", which restates the user's
    decision. Its text is restored, and the change is a Pending override instead.
  - PLAUSIBLE, confirmed and fixed: a pane title led by U+3164, U+115F, or U+FFA0, or broken by U+034F, a variation
    selector, or a combining mark, passed as not the host while it could draw as `uniterm`.
    `testReadsAsHostThroughBlankAndInvisibleCharacters` failed 8 ways on the first fix and passes after.
  - PLAUSIBLE, confirmed and fixed: a source whose window was gone fell back to the active window with another
    window's pane number, so a later pane close there could forget the wrong source.
    `testAScriptSourceWhoseWindowIsGoneIsNotRoutedToAnotherWindow` failed first and passes after.
  - PLAUSIBLE, confirmed and fixed: an unbound external program's label read the executable path on every post, on
    the main thread. It is now computed once per connection.
  - Fixed: the checks that fail on today's code were never seen red. The tests cannot link against an unpatched
    libghostty, so a variant of the patch restored the old limit and repeat drop with the symbols kept. Against it,
    `testAFloodInOneTerminalNeverDropsAnotherTerminalsNotification`,
    `testTheSameNotificationTwiceReachesTheProtocolTwice`, and the new
    `testAFloodInOneWindowNeverDropsAnotherWindowsNotification` each timed out waiting for the dropped notification.
    The real patch was restored and rebuilt.
  - Fixed: tests added for two tabs in one pane, at the key step only, and for an external program's own source.
  - Fixed: long comment lines rewrapped.
- adr-impact: consistent with ADR-01, ADR-07, ADR-08, ADR-13, and ADR-14. Neither ADR candidate passes the bar. The
  notification bound applies ADR-14 P15 and ADR-08, and the transport key applies ADR-14 P13 and P9.

### Checks

- `make fmt-check`, `make check`, `make build`, and UI `build-for-testing` pass.
- `caffeinate -dimsu make test-package` passes.
- `caffeinate -dimsu make test-app-select` on `MessageHistoryUITests`, `ScriptRunUITests`, and `ReplUITests`: 16
  tests, 0 failures, in 247 seconds. It ran before the review fixes. Those changed only a UI-test comment.
- The history capture shows script rows as "<file>.janet (declared file), Terminal session in Pane 2 (source 1)".
  Long file names are cut in the middle. Script rows have no Focus Pane button, as before.
- `proposals.py check` reports the two new Pending overrides here and the two in UTERM-061.

### Test cost

The flood tests take 0.2 to 1.2 seconds each; the bounded-flood test waits 1 second for quiet. The new status,
window, and source tests each take under 0.1 seconds.

### Unowned failures

- `testShellSeesTheScrubbedEnvironmentAndUnitermsIdentity` crashes when run alone through make. Any scrubbable
  variable in the environment does it. The likely cause is the test scrubbing after libghostty captured the
  environment. Filed as `20261129-scrubbed-environment-test-crashes-with-an-extra-variable`.
- `ProcessReaperTests.testTheReaperLogsThePidPathAndFailuresButNotAGoneHelper` failed once in a full run, with three
  expected log entries missing. It passed alone and in the next full run. It was not reproduced.

### Left to the user

- A real terminal flooding notifications beside another, read on the bar and in the history.
- Whether a grant path is coming, and the two Pending overrides.
- How the long script labels read in the history.

### Found along the way

- `.cg.yaml` holds an edit this run did not make. It is left out of every commit.

## UTERM-047 M2

### What was built

- The waiting area keeps one entry per source and kind, and gives sources turns in rotation. A source's error goes
  before its non-error, and the source then moves to the back. An error folds only into an error from the same
  source. A waiting line is never replaced by its source's later line of a lower level.
- Each source but `uniterm` has a six-turn bucket refilled every 10 seconds and a one-turn error bucket refilled every
  30 seconds. A turn is spent when a line shows, not when it arrives. Records and attention-only posts spend nothing.
- An over-budget post is held as its source's waiting entry. It raises its unseen mark at once and shows when its
  bucket refills. On an idle bar it shows at the refill. When the limit notice is still waiting, it shows after the
  notice's dwell.
- uniterm posts one info notice per limited stretch, naming the source's full label. When the stretch ends, or the
  source ends while limited, the held-back count is a history row under the source. A stretch that held nothing back
  records no row.
- Past the waiting bound, other sources' non-errors leave first. Then other sources' errors join one cross-source
  tally line from `uniterm`. Then uniterm's own non-errors leave, and uniterm's own errors join the tally last. No
  error is lost from the history.
- "Pending request:" lines and every refusal line each post at most once per 30 seconds, counting what they folded.
- A session source ends when its session root goes away. That covers a closed tab or pane and a replaced shell.

### Best guesses

- A stretch that held nothing back records no row. The check was amended with a marker.
- The held-back count is an info row under the limited source, as M1 did for a terminal's drop count.
- The tally is one error-level line from `uniterm` with no history row of its own. Its counted errors keep their
  records and unseen marks.
- Past the waiting bound, errors join the tally before uniterm's own non-errors leave, since a tally loses nothing.
- A repeat of waiting text counts as held back, since it never gets a turn of its own. A repeat of the line on the bar
  does not count, since it showed.
- A held error that joins the tally counts in its source's stretch, folded errors included.

### Review

- Reviewer: no CONFIRMED defect. The bucket sizes and refill periods match the settled decision.
  - Fixed: no test ran an applet source through the budget.
    `testRetiringALimitedAppletDropsItsHeldLineAndRecordsTheCount` failed twice with the retire path's source-end call
    commented out, and passes with it.
  - PLAUSIBLE, confirmed and fixed: repeats of a held post were not counted as held back.
    `testRepeatsOfAHeldPostCountAsHeldBack` failed with 7 where 10 was expected.
  - PLAUSIBLE, confirmed and fixed: a held error moved into the tally left its source reading nothing held back.
    `testAHeldErrorThatJoinsTheTallyCountsAsHeldBack` failed with no row.
  - PLAUSIBLE, not confirmed: the tally line as the current message breaks no bar action.
    `testTheTallyOnTheBarDismissesAndLeavesTheUnseenMarksToTheirRecords` pins it.
  - Fixed: the As built's timing for a held post, the amended check's wrap and its prior meaning, and a doc comment.
- adr-impact: consistent with ADR-08, ADR-11, and ADR-14 P15 and C1. ADVISORY: proposed ADR-15 says a program's
  action is not delayed, and a held post is delayed. ADR-14 P15 is the accepted bound, and the proposal's risks
  already name the tension. No ADR candidates.

### Checks

- `make fmt-check`, `make check`, `make build`, and UI `build-for-testing` pass.
- `caffeinate -dimsu make test-package` passed after the code fixes. The later edits were tests only, and
  `StatusKitTests` passed after them.
- The first scoped UI run built while the implementer was still editing, and failed 7 tests:
  - Both loss-strip tests. The dark one was caused by M2: an error flood now brings one limit notice, which pushes one
    more row out of the other pool. The test's expected count now includes it. The light one, "the shell never
    finished posting", had no M2 cause the trace could find. It passed on the rerun.
  - The REPL find test and the history recall test, after an input synthesis timeout restarted the test runner.
  - Both terminal link tests, matching the known flaky entry. Chrome and WezTerm were frontmost at several test
    starts.
- Rerun of `StatusBarUITests`, `MessageHistoryUITests`, `PendingRequestsUITests`, `ScriptRunUITests`, `ReplUITests`,
  and `TerminalLinkUITests` on the finished tree: 25 tests, 1 failure, in 339 seconds.
  `testFocusMessageHistoryDrivesARowCursorWithRealKeys` failed to find a focused element as the run's first test. Alone
  it passed. Logged as a potential flake in `spec/flaky-tests.md`, with a sighting added to the terminal link entry.
- `proposals.py check` reports the four Pending overrides and UTERM-047's finish.

### Test cost

The new tests each take under 0.1 seconds. The 10- and 20-minute clock simulations take under 0.02 seconds.

### Left to the user

- How the limit notice and a held line read on a real bar with a looping script.

## Row review

The range runs from "Rewrite ADR-02 into principles, and restore UTERM-061's decisions with pending overrides" to
"Share the status bar fairly between sources, and budget each one's turns". "Say when a change needs the full UI
suite" in that range is another session's. The fixes are in "Record a terminal's drop count at quit, and end an
evicted status source at once".

- Reviewer: nothing blocking.
  - Fixed, the complete option: M1's check says a terminal flooding until the app quits still gets its whole drop
    count. M1 had left the quit case out, in its As built only. A quit now asks each terminal applet to pull every
    live tab's count before teardown, so the check holds as written. The applet's quit-save event reaches only a
    window that saves the layout, so a separate quit hook carries it. `testAQuitRecordsEveryLiveTabsDropCountOnce`
    failed with the hook stubbed, and passes. So does
    `testAQuitPullReportsTheWholeCountOnceAndKeepsTheSessionOpen`.
  - CONFIRMED, fixed: a pane close that only recorded a held-back row told no observer, so an open history missed it.
    `testClosingThePaneOfALimitedSourceNotifiesWhenOnlyTheCountIsRecorded` failed first.
  - PLAUSIBLE, confirmed and fixed: a source the center forgot at its 256 limit kept its held line, budget, and stretch
    in the queue. Its session's end never reached them. Forgetting now ends them.
    `testForgettingALimitedSourceEndsItsQueueState` failed three ways first.
  - Fixed: nothing tested routing a session's end to its own window.
    `testEndingAScriptSourceReachesOnlyItsOwnWindow` failed with the routing stubbed. It checks producers, not stretch
    rows, since the window set's centers take no injected clock.
  - Fixed: long proposal lines rewrapped.
  - Traced, not confirmed: a stretch that ends on a timer always reaches observers, since every wake notifies.
- adr-impact: no conflicts with ADR-01, ADR-07, ADR-08, ADR-11, ADR-13, or ADR-14. ADVISORY: proposed ADR-15 says a
  program's action is not delayed. The budget delays posts under ADR-14 P15, as the proposal's risks say. No ADR
  candidates.

### Checks

- `make fmt-select`, `make check`, `make build`, and UI `build-for-testing` pass.
- `caffeinate -dimsu make test-package` passes after the fixes.
- Full `caffeinate -dimsu make test-app` on the M2 tree, before the fixes: 281 tests, 2 failures, in 31 minutes.
  - `testFocusMessageHistoryDrivesARowCursorWithRealKeys` lost its cursor row mid-class. The trace found no M2 cause:
    the test posts too little to start a stretch. Any status change while the history is open drops the cursor. Filed
    as `20261129-history-cursor-lost-on-a-status-change`, and logged in `spec/flaky-tests.md`.
  - `ExecPaneUITests.testASuspendedDriverAnswersNothingWhileTheUserTypesAndThenResumes`: "Return left the launcher".
    The row touches only the pending-request status line on that path. Logged as a potential flake.
- Scoped `MessageHistoryUITests`, `StatusBarUITests`, and `TerminalUITests` after the fixes: 22 tests, 1 failure.
  `testTheLossStripCountsWhatRetentionDropped` never saw its first two notes finish. Alone it passed. Its failures
  in this run are logged as a potential flake, with the posting path traced clear of the budget.

### Found along the way

- `20261129-history-cursor-lost-on-a-status-change`, filed, needs a design call on where the cursor goes when its row
  leaves the filter.

## Final review of the run

The range runs from "Deprioritizing CI-triggered checks that have not triggered in a while" to "Mark UTERM-019
implemented and move its finished row to history". Seven commits in it are other sessions': "Mark a closed pane in an
open message history", "Trace the split nudge to weights that ignore the new divider", "Name the split nudge fix's
open choice between split and close", "Say when a change needs the full UI suite", "Log a window slot layout flake from
the landing run", "Stop the browser controller tests' web server once its shell is gone", and "File a bug: an
unresolved host clears the browser's address bar". The fixes are in "Count every program's results in one budget for
the whole app, and post a failed capture's notice under the program's own source".

- Reviewer: no blocking problem. Capture during an aside load shows the old file and checks its read scope. The
  edition table matches both proposals. Every user decision keeps its wording. The proposal, index, queue, and history
  agree.
  - CONFIRMED in code, fixed: the 32 MiB per-run cap and the 16 handles per tab were counted inside each result store.
    A window kept one for captures and each browser pane kept its own, so one grant could keep a cap's worth in each.
    The docs promise one program's results together at most 32 MiB. One app-wide budget now sums every store. Driver
    owner numbers were unique only per window, so the window set now issues them, and two windows' drivers never
    share a cap. Each new test was shown red against split budgets.
  - PLAUSIBLE, fixed: a failed program capture posted its notice as uniterm's own line, which UTERM-047's per-source
    budget never limits. It now posts under the program's own status source.
  - Fixed: a Pending override in UTERM-019 said browser script unlocks dialog and frame events only from M3. M3 built
    them, so the work honors the user's decision as written, and that line is removed. The other override under the
    decision stands.
- adr-impact: no conflict beyond the recorded ADR-14 P15 deviation.
  - ADVISORY: ADR-16's Consequences say `send` answers with nothing and listings do not say who made a place. Both
    stopped being true with UTERM-064. ADR-16 is proposed, and only the user amends it.
  - ADVISORY: ADR-15 is proposed, yet UTERM-019, UTERM-047, and UTERM-054 rest decisions on it.
  - PLAUSIBLE under ADR-14 P1: a controller's cookie write changes the user's own tabs on that site. The cookies sheet
    says so. UTERM-019's ADR Deviations section does not list it.
  - UTERM-019 still cites ADR-09 for rules ADR-14 now holds. Those citations predate the run.
  - The bug on the missing bound gained a note: its focus option weakens a program's action, against ADR-15. The
    budget option fits both.
- No ADR candidate passes the bar.

### Checks

- `make fmt-check`, `make check`, and `make build` pass after the fixes. External versions stay at 0.
- `caffeinate -dimsu make test-package`: 4317 tests, 10 skipped, 0 failures.
- Scoped `caffeinate -dimsu make test-app-select` on `BrowserRemoteUITests`, `BrowserUITests`,
  `ControllerConsentUITests`, and `ExecPaneUITests`: 28 tests, 1 failure. That test failed again alone. Both times
  the app quit cleanly right after a key that did not come from the test runner. The class then passed, 3 tests.
  Logged in `spec/flaky-tests.md`. The full suite was not rerun, at the user's request to scope UI runs.
