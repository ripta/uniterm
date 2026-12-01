# UTERM-019 M1-M2: browser capabilities, permissions, and page events

Started 2026-11-29, as the third row of a `/work-queue next 6` run. The run's state is in
[the UTERM-047 M1-M2 report](20261128-uterm-047-m1-m2-rate-limit-status-per-source.md). Every commit is in this repo,
on `agent/petunia`.

The row's base is "Move UTERM-070 M1-M4's finished row to history, and queue M5 for the user's check". It has no
dependencies.

## Best guesses from the plan

- M1 adds the pane capture power to the descriptor, since it runs before UTERM-054 M5. Both proposals say whichever
  ships first adds it.

## Run conditions

- From UTERM-070 M4 on, UI test runs could not start: "Authentication canceled. System authentication is running."
  UI classes run once a run can start.

## UTERM-019 M1

### What was built

- A browser `capabilities` command, needing no power and no arguments, answers from the set the applet computed at
  startup and never waits on WebKit. It lists only capabilities this build implements, which is none yet. Each later
  milestone adds its names.
- A command whose capability is off gets `unsupported-capability`, checked after the permission check so a caller
  without the power learns nothing about the build.
- Four new permission kinds join the descriptor by name alone: browser script, browser input, browser cookies, and
  pane capture. A permission that names a version refuses the whole descriptor.
- A built-in `uniterm/browser` Janet module with a `capabilities` helper. It reads an older build's `:bad-argument` as
  an empty set. It resolves in a script, a controller package, and a declared file, and a packaged file cannot shadow
  it. The lint counts its calls as sent commands.

### The user's decision on review text

- The "Permissions" decision is the user's: "Each build's review text describes only what that build grants." The
  first build named page events, page settings, PDF output, find, and the new kinds' commands, none of which exist yet.
  The review fixed that.
- Browser read and browser navigation keep edition 0 and their earlier text. M2 moves browser read to edition 1 when
  it adds page events. M4 moves browser navigation to edition 1 when it adds page settings.
- Browser script, input, cookies, and pane capture say this build grants nothing for them yet. Each moves to edition 1
  with its full text in the milestone that first grants it: M3, M6, M5, and UTERM-054 M5. Pane capture moves again, to
  edition 2, at M4 for PDF output and find. Each move asks the user again.
- A Pending override beside the decision recommends the other reading: a kind means what its edition says, and the
  sheet names what the approval covers from now on. That reading would avoid the re-asks at M2 to M6. It needs the
  user's answer.

### Best guesses

- The capabilities command names the pane, not a tab, so a script can ask before it opens a tab. Amended.
- The capability check runs after the permission check. Tagged as an addition.
- A permission held at an edition other than the build's holds no command power. Tagged as an addition.

### Review

- Reviewer: the descriptor reading, the editions, the check order, and the Janet module's sandbox ordering and roots
  were confirmed clean.
  - Fixed, the user's decision: see above. The checks in M1 to M6 and UTERM-054 M5 that said otherwise are amended.
  - Fixed: the capabilities reply listed 11 capabilities, though only the command itself existed. A script that
    trusted it would be refused. It lists only implemented ones now.
  - CONFIRMED, fixed: the lint ignored `(import uniterm/browser)`, so a file calling `capabilities` was told it never
    used its pane control. `testTheBrowserModulesHelperCountsAsASentCommand` failed 7 of 9 cases first.
  - Found and fixed in the review round: the controller package loader did not resolve `uniterm/browser`, so the
    import failed in a package and a declared file. `testTheBrowserModuleResolvesFromAControllerPackage` and
    `testAPackagedBrowserFileCannotShadowTheBuiltInModule` failed first.
  - Fixed: a doc comment's width and its stale "schema 1.0", and a Decision Log citation of the superseded ADR-09.
- adr-impact: consistent with ADR-08, ADR-11, ADR-13, ADR-14, and ADR-18. No ADR candidates.

### Checks

- `make fmt-check`, `make check`, `make build`, `make fuzz`, and UI `build-for-testing` pass. Every external version is
  still 0.
- `caffeinate -dimsu make test-package`: 4021 tests, 3 failures, all in the known
  `ProcessReaperTests.testTheReaperLogsThePidPathAndFailuresButNotAGoneHelper` log-read flake. The run before it had
  none.
- `proposals.py check` reports the four earlier Pending overrides and the new one here.
- `ControllerConsentUITests`, `BrowserRemoteUITests`, and `MarkerUITests` could not run: "Authentication canceled.
  System authentication is running." The consent sheet's new wording has not been seen on screen.
- `make fuzz` took about 30 minutes, against about 5 on 2026-11-27. The slowest test, JSON chunking, went from 28 to
  935 seconds with the same seed and unchanged scanner code. Load from other sessions on the machine is the suspect.

### Left to the user

- The Pending override on the review-text decision.
- The consent sheet's wording for the new kinds. Once the user authorized UI runs again, `ControllerConsentUITests`,
  `BrowserRemoteUITests`, and `MarkerUITests` passed in a scoped run of 45 tests with 0 failures. No UI test declares
  the four new kinds, so their "grants nothing yet" lines have not been seen on screen.

## UTERM-019 M2

### What was built

- Controller-owned browser tabs buffer page events: navigation started, committed, finished, and failed, server
  redirect, content process lost, dialog opened, and frame appeared. Buffers are bounded per tab, per run, and per
  reply, and drop their oldest events, counting them for the next reader.
- `next-events` waits as a pending reply for up to 30 seconds and completes exactly once on every way a wait can end.
  One caller can hold 16 of a window's 64 pending replies. `list-frames` returns the live frames.
- A frame reporter in uniterm's isolated controller world announces each document with a parent link. A parent accepts
  a link only from its own direct child window, at most 8 per child. A page restored from the back-forward cache
  announces itself again. The reporter is installed only on tabs a controller owns.
- A reply shows only the kinds the asking command's powers cover. Recording happens only under powers that stand for
  the run, so a read allowed once records nothing after it. A drop counts only if the reader could have seen it.
- `open` answers with the buffer's starting cursor, so a reader made from it sees the load `open` began.
- Browser read moves to edition 1, with review text naming page events and frames, so an earlier approval asks again.
  The capabilities reply now lists `browser/events` and `browser/frames`.
- The `uniterm/browser` module gains `events`, `wait-for`, and `each-event`, with deadlines in milliseconds and
  failure kinds the script can match.

### Best guesses

- Kinds whose sheet says they grant nothing hold no command power, enforced where the window maps a held permission to
  a command power. UTERM-054 M5 and this proposal's M3, M5, and M6 each take their kind out of that set. Tagged as an
  addition.
- A child frame's link to its parent is made by a one-time nonce the parent's reporter relays, since WebKit's frame
  object names no parent.
- `open` answering with a cursor was chosen over a reader that silently starts at a fresh tab's first event, since
  "Helper names" rules out hidden per-tab state.

### The user's decisions

- "Widened browser read and browser navigation" is the user's. It says browser script unlocks frame appeared and
  list-frames, and dialog events. This build gives browser script no power, since its sheet says it grants nothing. A
  Pending override beside the decision says so, and M3 restores the power with its sheet.

### Review

- Reviewer: nothing blocking. Exactly-once completion and the dispatcher caps were confirmed.
  - CONFIRMED, fixed: a parent page could relay one child's nonce to another frame, and a child could flood its parent
    until its siblings went unannounced. Both new tests failed first.
  - PLAUSIBLE, confirmed and fixed: a page restored by a back navigation listed no frames.
    `testAPageRestoredByABackNavigationListsItsFramesAgain` timed out first.
  - PLAUSIBLE, confirmed and fixed: the reply budget counted raw bytes, so escaped dialog text could pass the 63 KiB
    reply cap.
  - PLAUSIBLE, confirmed and fixed: a read allowed once started a standing record of the tab's addresses, and hidden
    kinds counted as dropped.
  - Fixed: the load `open` began could never be observed.
  - Fixed: a text cut could split a combining sequence, and the reporter ran on every tab, the user's own included.
  - Fixed: UTERM-054 M5 now says it takes pane capture out of the set that grants nothing.
  - Fixed: doc comment shape, wrapping, a marker splitting a sentence, and a paraphrased Decision Log quote.
- adr-impact: consistent with ADR-05, ADR-07, ADR-08, ADR-11, ADR-13, and ADR-14. No ADR candidates.

### Checks

- `make fmt-check`, `make check`, `make build`, and UI `build-for-testing` pass. External versions stay at 0.
- `caffeinate -dimsu make test-package` passes after the fixes. The first run had one `ImageZoomTests` failure under
  load, which passed alone and did not recur.
- `caffeinate -dimsu make test-app-select` on `ControllerConsentUITests`, `BrowserRemoteUITests`, `MarkerUITests`,
  `BrowserUITests`, and `ReplUITests`, before the review fixes: 44 tests, 0 failures.
- The same classes plus `ScriptRunUITests` after the review fixes: 46 tests, 0 failures.
- `proposals.py check` reports the five Pending overrides and this row's finish.

### Left to the user

- The new Pending override on browser script's events.
- A Ctrl-C typed into the REPL during `next-events`. The package tests cover the stop request, not a real key.

## Row review

The range runs from "Move UTERM-070 M1-M4's finished row to history, and queue M5 for the user's check" to "Let a
controller wait for its browser tabs' page events and list their frames". "Stop the browser controller tests' web
server once its shell is gone" in that range is another session's. The fixes are in "Count a stale reader's dropped
events without walking the tab's whole history".

- Reviewer: M1 and M2 fit together and honor the user's two decisions as written. The code moves only browser read to
  edition 1, keeps the four kinds that grant nothing powerless, and lists only capabilities whose commands work. Later
  milestones carry the checks that move each kind.
  - PLAUSIBLE, fixed: counting a stale reader's dropped events walked every sequence number the tab had ever had, on
    the main thread. Drops below the retained window are now counted arithmetically.
    `testAStaleCursorLooksOnlyAtTheRetainedWindowOfDroppedKinds` examined 29,998 kinds before the fix and at most
    8,192 after.
  - Fixed: a stale Decision Log line about UTERM-054 M5, and two comment wraps.
- adr-impact: consistent with ADR-05, ADR-07, ADR-08, ADR-11, ADR-13, ADR-14, and ADR-18. One item for M3: when browser
  script moves to edition 1, its review text must name the frame and event coverage it unlocks, per ADR-14 P8 and P10.

### Checks

- Full `caffeinate -dimsu make test-app` on the row, with the user authorizing UI runs: 282 tests, 0 failures.
- `make fmt-check`, `make check`, and `make build` pass after the fixes. The touched event classes pass, 42 tests.
- `caffeinate -dimsu make test-package` after the fixes: 4083 tests, 10 skipped, 0 failures.
