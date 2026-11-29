# UTERM-018 M1-M2: open in the nearest capable pane

Started 2026-11-28, as the fifth row of a `/work-queue next 8` run. The run's state is in
[the UTERM-023 M1 report](20261128-uterm-023-m1-the-command-starts-clean.md). Every commit is in this repo, on
`agent/petunia`.

The row has no dependencies. Its base is "Move UTERM-054 M1-M4's finished row to history". M3-M5 are not in this
run.

## Best guesses from the plan

- M1 reuses `PaneTree.edgeDistances(from:)` for the metric. The tie rule is new: deeper shared split first, then the
  nearest child index, then reading order, then pane ID.
- The one shared entry point reports "origin not in tree" and leaves the fallback to each caller, since UTERM-061 and
  UTERM-064 want different fallbacks.
- M1 wires the scripts' nearest rule to the shared function. UTERM-064 M1 later moves that call into find-query
  ordering, when it removes `{:nearest}`.
- File checks use fixtures only, so Finder opens are not rewired before M3, which waits on UTERM-062.

## UTERM-018 M1

### What was built

- The pane model has one nearest rule, `PaneTree.nearestOrder(from:)` and `nearest(from:among:)`. It ranks by edge
  distance with groups transparent. Ties go to the deeper shared split, then the closer child index, then reading
  order, then pane ID. An origin outside the tree has no order, and each caller picks its own fallback.
- Scripts' `{:nearest}` calls it. With an origin outside the tree, it keeps the old reading-order fallback.
- Applet type declarations gain URL schemes with ranks, and the catalog audit checks them. The browser declares
  `http` and `https` at the owner rank.
- `RoutedOpener.route(_:from:caller:)` is the one entry point. It returns a pane, a new pane with its revalidated
  origin, a hand-off to macOS, a cancel, or a refusal.
  - The walk stays in the origin's window and skips controller-owned groups. A file is placed in a pane only when its
    applet replaces its source.
  - A saved per-type choice still wins. The origin is checked again after every wait.
  - A link with no capable pane asks once. `mailto:` opens without a question. A scheme no app handles is refused.
  - A program caller with no live anchor is refused, never given the user's focus (ADR-16 P3), and never handed off.
- No caller uses `route` yet. Finder and File > Open keep their placement until M3, which waits on UTERM-062.
- UTERM-004's nearest paragraph is marked "Superseded in part by UTERM-018".

### Implementer best guesses

- `SystemHandoff` duplicates the browser's `URLOpening` for now, since WindowKit cannot import BrowserApplet. M2
  removes `URLOpening` from the applets.
- The hand-off question reads "Open this link in <App>?", with the address cut at 200 characters.
- Two applets at one scheme rank: the first declared wins at run time, and the catalog audit is the guard.

### Review

- Reviewer: no correctness or security defects.
  - Fixed: the browser's scheme declaration had been deferred to M2 without plan approval. It is now declared, with a
    test that the shipped catalog passes the audit.
  - PLAUSIBLE, fixed: UTERM-004's entry was labelled a Correction of fact, but it records a behavior change. It is now
    "Superseded in part by UTERM-018".
  - PLAUSIBLE, fixed: a new-pane route carried no origin, so a caller could place it beside a stale pane. It now
    carries the revalidated origin.
  - Fixed: tests now cover a group between two splits, and a group member as both origin and candidate.
  - Fixed: the controller-owned-group filter is now shared as `userCandidates(appletTypeID:in:)`, so UTERM-061 can
    reuse it. Comment fixes.
- adr-impact: PLAUSIBLE ADR-16 P3 risk, fixed. The walk fell back to the user's focus for any caller. A program
  caller is now refused instead. Consistent with ADR-02, ADR-08, ADR-14, and ADR-17. No candidates.

### Checks

- `make fmt-check lint check`, `make build`, and UI `build-for-testing`: pass.
- Touched package classes: 142 tests before the review and 156 after it, all passing.
- `caffeinate -dimsu make test-package`: 3694 tests, 10 skipped, 0 failures, in 348 s.
- No UI test: no UI-visible behavior changed.

## UTERM-018 M2

### What was built

- Applets hand links to the host through `applet(_:openLink:)`, which carries a `LinkRequest` with its caller and a
  lifetime. The window walks from the clicked pane to the nearest browser, which opens the link as a selected tab and
  takes focus. With no browser, the window asks before handing the link to macOS. `mailto:` opens without a question.
- The text viewer's PDF, RTF, Word, and Markdown links go this way. `LinkPolicy` still filters schemes first.
- The browser's hand-offs to other apps go this way too. `URLOpening` is gone from every applet, and every hand-off
  goes through the router's `SystemHandoff`.
- A Cmd-click that WebKit delivers as a navigation opens a tab in the same pane. It needs a real mouse-up, a
  main-frame link, the command modifier, and an `http` or `https` address. A scripted click opens nothing.
- The hand-off question lives only as long as its origin. The browser ends it when the tab stops, closes, or loads
  another page, or the pane closes. The text viewer ends it on pane close or a document swap. A new `HandoffQueue`
  shows one question per window at a time. A queued question whose origin ended never shows.
- A program's navigate, a remote open, or a layout seed passes the program caller, so it never hands off.
- UTERM-005 and UTERM-007 carry "Superseded in part by UTERM-018" markers with Decision Log entries.

### Implementer best guesses

- A Cmd-click opens its tab directly, not through `route`, since the origin browser always wins. The decision text was
  amended. The new-window case keeps WebKit's path.
- A background tab's Cmd-click posts a warning instead of opening a tab, matching the hand-off guard.
- A live reload doesn't end the text viewer's question. Only a document swap does.
- With the window gone, a nil host posts nothing, since there is no status bar to post to.

### Review

- Reviewer:
  - CONFIRMED, fixed: the implementer's first build let the window's hand-off sheet outlive its tab, so a late "yes"
    opened another app for a page that was gone. That brought back the defect UTERM-005 M3 designed out. The question
    is now tied to its origin, as above, with tests for a stop, a pane close, a late yes, and a queued sheet.
  - CONFIRMED, fixed: UTERM-005 still said the hand-off question never blocks other panes. A window sheet does block
    them, so those lines are now superseded.
  - PLAUSIBLE, fixed: a controller's navigate and a layout seed reached the walk as the user. A script's `mailto:`
    would have opened Mail. They now pass the program caller and are refused a hand-off.
  - Fixed: silent Cmd-click drops now warn. New gate tests cover subframes, no target frame, `file:`, and `https`.
    Proposal formatting was fixed, and one unused stream was removed.
- adr-impact: consistent with ADR-05, ADR-07, ADR-08, ADR-11, ADR-15, and ADR-16. No candidates.

### Checks

- `make fmt-check lint check`, `make build`, and UI `build-for-testing`: pass.
- Touched package classes: 345 tests before the review and 350 after it, all passing, 2 skipped.
- `make test-app-select UI_TESTS='TextViewerUITests BrowserUITests'`: pass before the review fixes. After them,
  `BrowserUITests/testTheFileMenuOffersFullPageScreenshotsForABrowserOnly` failed once at its launcher step ("no browser
  pane"). The whole class passed on rerun. The launcher keystrokes it uses are untouched here. The cause is unresolved,
  and a passing rerun proves nothing.
- `caffeinate -dimsu make test-package` after the review fixes: 3720 tests, 5 failures in two tests.
  - `BrowserLazyRestoreTests/testARefusalAfterARealClickInARestoredTabReachesTheBar`: caused by this milestone. The
    browser now hands an `ftp://` click to the window, and the router posts the refusal on the window's bar. The test's
    recording host has no router, so nothing was posted. The test now checks that the click reaches the host as the
    user's and the pane posts nothing of its own. Product code did not change. Then `BrowserAppletTests` and
    `WindowKitTests` passed, 1071 tests. The row review checks that a window-level test still pins the refusal as a
    message turn on the bar.
  - `ProcessReaperTests/testTheReaperLogsThePidPathAndFailuresButNotAGoneHelper`: unowned. The UTERM-063 report records
    the same failure with its cause unresolved. This run does not touch the reaper.

### Left to the user

- A web link in a PDF or Markdown with a browser beside it opens a tab there. With no browser, it asks first.
- A Cmd-click in a browser pane opens a selected tab in that pane.

## Row review

- Reviewer, over the row's range: no correctness or security defect. UTERM-061 and UTERM-064 can build on the shared
  rule.
  - CONFIRMED, fixed: no test proved that a router-refused link from a pane click posts a normal message turn on the
    window's bar. New `LinkDeliveryTests` cover all five window-posted link messages. Each checks the history entry,
    the warning level, and that the message is shown, not only marked unseen.
  - Fixed: M1's As built still said nothing calls `route`. M2's said every link is routed as the user's. Both now match
    the code.
  - Noted for UTERM-064: `userCandidates` filters controller-owned groups, and the script path filters by authority.
    UTERM-064 must choose one on purpose.
- adr-impact, over the range: PLAUSIBLE ADR-14 conflict, fixed. A program caller still ran the walk, so its open could
  land in a pane the user made. UTERM-018's "Scripts and controllers" says a program's open never walks. A program's
  open now goes only to its own anchor pane, or is refused by name, with no hand-off. The new test failed with the walk
  restored. A program's file open with no capable pane still opens a new pane beside its own. That follows the user's
  2026-11-22 exception that a script open may make a pane.

### Row checks

- `caffeinate -dimsu make test-app`: 234 tests, 2 failures, both in `LaunchServicesOpenUITests`. The UTERM-054 row
  review hit the same failures. They reproduced in filtered reruns, even after the first hand-check instance exited.
  - Root cause: a test-harness bug, found along the way. The tests sent their open to the first running app with the
    bundle ID `dev.uniterm.app`. The user's hand-check build, `.build/hand-checks/_app/uniterm.app`, was running too, so
    the event reached that app. The app under test logged no open event. The product path was unchanged.
  - Fixed in its own commit, "Send the Launch Services UI tests' open to the app under test". The tests now pick the
    instance launched from the test build's own bundle. Both pass with the hand-check instance still running.
- After the row fixes: `caffeinate -dimsu make test-package` passes 3726 tests, 10 skipped, 0 failures, in 352 s.
