# UTERM-019 M4-M6: capture and page settings, cookies, and trusted input

Started 2026-11-29, as the sixth row of a `/work-queue next 6` run. The run's state is in
[the UTERM-047 M1-M2 report](20261128-uterm-047-m1-m2-rate-limit-status-per-source.md). Every commit is in this repo,
on `agent/petunia`.

The row's base is "Mark UTERM-054 implemented and move its finished row to history". It has no dependencies beyond
UTERM-019 M3 and UTERM-054 M5, which finished earlier in this run.

## Carried from earlier rows

- The user's decision "Each build's review text describes only what that build grants" holds. M4 moves browser
  navigation to edition 1 for page settings, and pane capture to edition 2 for PDF output and find. M5 moves browser
  cookies to edition 1, and M6 moves browser input to edition 1. Each move takes its kind out of the set that grants
  nothing where it is still there, and an earlier approval asks again.
- UTERM-019 M3 built the handles, read-result, byte carrier, result store, and exec read hold. UTERM-054 M5 built the
  program capture path, its caps, and the `<reason>: ` message prefix. M4 builds on both.
- The run-end rebuild from M3 runs after M4's settings reset.

## UTERM-019 M4

### What was built

- `pdf` and `find` act on a controller's own browser tabs under the pane capture power. Each answers at once with a
  handle in M3's result store. A `capture-finished` event names it. A PDF is read in chunks with `read-result`, and a
  find answers whether it matched. Both count toward the tab's handle cap and the byte caps, and run end, revocation,
  and tab close free them.
- `set-page-settings` sets the user agent, zoom, and print-media emulation on a controller tab under browser
  navigation. The settings live on the tab, reach a web view rebuilt during the run, and are never in the layout. Run
  end and revocation reset them before M3's run-end rebuild.
- Browser navigation moves to edition 1 and pane capture to edition 2. Each review text names only what this build
  adds, and an earlier approval asks again. The capabilities reply adds `browser/pdf`, `browser/find`, and
  `browser/page-settings`.
- The `uniterm/browser` module gains `pdf`, `find-text`, `page-settings`, `await-bytes`, and `await-find`. Each await
  helper waits for one finished kind and fails at once with `:hidden-kind` when the caller cannot see it. `:capture`
  joins the failure kinds.

### Best guesses

- Command names and limits: zoom from 0.25 to 5, a printable-ASCII user agent up to 512 bytes with empty restoring
  the default, and find text up to 1024 bytes with case, direction, and wrap options.
- The event is `capture-finished`. M5's cookie events follow it.
- `find-text`, not `find`, since `find` would shadow a Janet core function the module uses.
- The PDF covers the page's full content size, since WebKit's default is the view bounds. Only the byte caps bound it.
- Pane capture alone gates the finished event, so a holder of pane capture alone can wait for its PDF. Events are
  still filtered per kind at record time.
- "PDF encoding happens off the main thread" is amended. WebKit encodes the PDF in its web content process, so the app
  has no encoding step.

### Review

- Reviewer: no blockers. Scope, event gating, header validation, and the reset order were confirmed.
  - CONFIRMED, fixed: a discarded pending PDF or find left its record until run end.
  - CONFIRMED, fixed: an interrupted call's event named its command as "output".
  - PLAUSIBLE, fixed: `await-bytes` on a handle whose event the caller could not see waited out its deadline instead
    of failing at once. A failed find raised the script failure kind. Find handles now go to `await-find`.
  - Fixed: the failure-kind list in "Helper names", a test name that claimed more than it proved, two over-wide
    comment lines, and a one-element test loop.
- adr-impact: no confirmed conflict with ADR-05, ADR-07, ADR-08, ADR-09, ADR-11, ADR-13, ADR-14, ADR-15, ADR-16,
  ADR-17, or ADR-18. PLAUSIBLE under ADR-14 P8: find lets pane capture probe the page's text. The user's decision
  "Widened browser read and browser navigation" puts find there. The sheet says so, and the edition move asks again,
  so it is not silent. No ADR candidate passes the bar.

### Checks

- `make fmt-check`, `make check`, `make check-external-versions`, and `make build` pass. External versions stay at 0.
- `caffeinate -dimsu make test-package` after the fixes: 4268 tests, 10 skipped, 0 failures. Before the fixes, one run
  had a `WebContentProcessTests.testAKillLogsThePidPathAndFailuresButNotAGoneProcess` failure, with its OSLog read
  empty. It passed in the other full run and three times alone.
- `caffeinate -dimsu make test-app-select` on `ControllerConsentUITests`, `BrowserRemoteUITests`, and `BrowserUITests`,
  before the review fixes: 25 tests, 0 failures. The fixes touch no UI.

### Left to the user

- Find selects its match and scrolls the page, from scrollY 0 to over 3000 in the test, and WebKit has no public way
  to clear the selection. Restoring the scroll and selection after a find is possible, but it would stop a repeated
  find from walking to the next match. The command text, the sheet, and the docs say a find moves the page.
- No UI test shows the new sheet text, a PDF, or a find on screen.
