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

## UTERM-019 M5

### What was built

- `get-cookies` and `set-cookie` act on an origin loaded in a tab the controller opened, HttpOnly cookies included.
  Each answers at once with a handle. A `cookies-finished` event, gated by browser cookies, names it. Another origin,
  another controller's tab, and the user's own tab are refused.
- Every write is host-only. A write that names a `Domain=` is refused, since such a cookie reaches hosts the
  controller's tabs never loaded. A Secure cookie on an http origin and an expiry in the past are refused too.
- Browser cookies moves to edition 1 and leaves the set of kinds that grant nothing, so an earlier approval asks
  again. Its review text says it returns session cookies, HttpOnly ones included, that it reaches every site when held
  with browser navigation, script, or input, and that a written cookie stays after the run.
- The capabilities reply adds `browser/cookie-store`. The Janet module gains `get-cookies`, `set-cookie`, and
  `await-cookies`, with a `:cookies` failure kind.

### Best guesses

- A controller's writes go to the browser's one persistent store, which the user's tabs share, and stay after the run.
  Undoing them would need a record of what each write replaced, and would also remove cookies a page set in the run.
  Tagged as an addition. The user decides.
- The calls take an `origin`, not a tab's address. A read ignores path, within the origin. A write defaults to path
  `/`. `same-site` is `lax` or `strict`, since Foundation has no `none`. There is no delete command.
- The M5 check on parent `Domain=` writes is amended: every such write is refused.

### Review

- Reviewer:
  - CONFIRMED, fixed: a parent `Domain=` write stored a domain cookie the browser sends to every sibling host, which
    no controller tab loaded. The user's "Cookies" decision limits cookies to the origins loaded in the controller's
    tabs. Every write is now host-only. The RFC 6265 storage code and the public suffix check it needed are gone, with
    their OS-dependent tests. The new test was shown red by disabling the refusal.
  - Fixed: the build had added two bullets to the user's "Cookies" decision. The decision reads as before, and the facts
    sit in the As built block and the Decision Log.
  - Fixed: duplicate amendment markers, over-wide proposal lines, and two dense comments.
  - Checked: no test touches the user's real cookie store. Origin rules, handle lifetime, and the edition move hold.
- adr-impact: consistent with ADR-03, ADR-05, ADR-07, ADR-08, ADR-09, ADR-11, ADR-13, ADR-14, ADR-15, ADR-16, ADR-17,
  and ADR-18. Neither ADR candidate, persistence into the shared store or the OS public suffix list, passes the bar.
  ADR-15 already says what a program leaves behind is what the user would leave behind.

### Checks

- `make fmt-check`, `make check`, and `make build` pass. External versions stay at 0.
- `caffeinate -dimsu make test-package` after the fixes: 4288 tests, 10 skipped, 0 failures.
- `caffeinate -dimsu make test-app-select` on `ControllerConsentUITests`, `BrowserRemoteUITests`, and `BrowserUITests`,
  before the fixes: 25 tests, 0 failures. The fixes touch no UI.

### Left to the user

- Whether a controller's cookie writes should stay in the shared store after the run.
- No UI test shows the cookie sheet text on screen.

## UTERM-019 M6

### What was built

- `click`, `scroll`, `press-key`, and `type-text` deliver AppKit events straight to a controller tab's web view, so
  the page sees trusted input with user activation. Nothing is posted to the app.
- A click or key press moves first responder to that tab, as the user's input would. If AppKit refuses the move, the
  call fails and sends nothing. Input to a tab that is not selected, or that no window shows, fails and never selects
  it.
- A synthesized key never reaches a window key or the app menu. The events are never posted. The web view and the
  main window both refuse a marked event in `performKeyEquivalent`. A command modifier is refused at the command.
- A synthesized click goes through the view's own mouse-up, so the download, pop-up, and app-link gates treat it as
  the user's.
- Each call is bounded: the point lies inside the page, at most 3 clicks, at most 512 characters, and at most 10000
  points of scroll per axis.
- Browser input moves to edition 1, so the set of kinds that grant nothing is now empty. The review text names mouse,
  key, and scroll input, and what user activation unlocks. The capabilities reply adds `browser/pointer-input` and
  `browser/key-input`.

### Best guesses

- The click-moves-focus rule came from an earlier run's best guess on 2026-11-21, which replaced the user's 2026-11-11
  "input that never takes focus". The user's own 2026-11-21 entry, made the same day, builds on it: a key press to an
  unfocused tab focuses it first. M6 builds the current text.
- An unselected tab fails rather than being selected. Left button only, with no drag. Typing is one key press per
  character on a US layout. Input never makes the window key or activates the app.
- WebKit drops a scroll sent before the page's first frame, and the applet cannot detect it. The command, the helper,
  and the docs say so.
- Tab at the last focusable element may move the keyboard to another pane of the same window, as the user's Tab would.

### Review

- Reviewer: no confirmed defects. Window keys, the event mark, focus, the gates, and the clipboard were checked.
  - PLAUSIBLE, traced, filed: no bound across calls covers input, under ADR-14 P15. Each call takes the keyboard back
    to the controller's tab. The run invents no limit. Filed as `20261129-controller-commands-have-no-bound-across-calls`.
  - PLAUSIBLE, traced, documented: a scroll before the page's first frame reported success while dropped, and the test
    hid it by retrying. The drop is now stated, and the test waits once for the page's rendering, then scrolls once.
  - Fixed: tests for a tab no window shows and for input not making the window key, a test doc that said no window was
    ordered in, a moved amendment marker, and a doc comment that named milestones.
- adr-impact: consistent with ADR-04, ADR-05, ADR-07, ADR-08, ADR-11, ADR-13, ADR-14, and ADR-17. ADVISORY under
  ADR-15, which is proposed: a controller cannot send the window keys the user can. The user's "Trusted input"
  decision names this as ADR-15's authority carve-out. The event-mark registry is a mechanism and does not pass the
  ADR bar.

### Checks

- `make fmt-check`, `make check`, `make check-external-versions`, and `make build` pass. External versions stay at 0.
- `caffeinate -dimsu make test-package` after the fixes: 4307 tests, 10 skipped, 0 failures.
- `caffeinate -dimsu make test-app-select` on `ControllerConsentUITests`, `BrowserRemoteUITests`, and `BrowserUITests`,
  before the fixes: 25 tests, 0 failures.
- Not shown red: the rewritten scroll test, and the test that input does not make the window key. Showing the second
  red would take the screen.

### Left to the user

- The bound across calls, in the bug above.
- Trusted input on a real site in the running app: pop-ups, the clipboard, fullscreen, and sound.

## Row review

The range runs from "Mark UTERM-054 implemented and move its finished row to history" to "Let a controller click,
scroll, and type into its browser tabs as trusted input, never reaching window keys". The fixes are in "Record the
controllers' missing bound across calls, and say on each sheet what the browser powers reach together".

- Reviewer: no correctness or security defect across M4 to M6. The shared result store, the per-kind event gating,
  the await helpers, the run-end order, revocation, every edition, and the capabilities reply hold together.
  - PLAUSIBLE, fixed: a PDF's size came from the page's claimed content size before WebKit rendered it. It is now cut
    to the full-page image limits first, and the event says so. The new test was red with the raw size.
  - Fixed: `docs/scripting.md` had three browser sections appended by M4 to M6, and none for M1 to M3. It now has one
    Browser section with a shared intro.
  - Fixed: a test-only hook in the browser tab. The order it pinned has no visible effect, so a test now checks the
    end state instead.
  - Fixed: the docs overstated cookie isolation by port and scheme, a changed amendment date on M3, two passages with
    no amendment marker, and an over-wide comment.
- adr-impact:
  - CONFIRMED, recorded: ADR-14 P15 asks for a bound on how often a program acts, and nothing bounds controller
    commands across calls. Input makes it sharpest, since each call takes the keyboard. UTERM-019 now has an ADR
    Deviations section, and the bug "A controller's commands have no bound across calls" lays out the fixes. The
    user decides.
  - PLAUSIBLE under ADR-14 P8, fixed: the sheets now say what the browser powers reach. A click can download a file
    or hand a link to another app as the user's would. A written cookie changes what the user's own signed-in tabs
    send. Pane capture with navigation shows any site the user is signed in to.
  - Still open under P8: find under pane capture reads page text. It rests on the user's decision "Widened browser
    read and browser navigation", which has a Pending override.

### Checks

- Full `caffeinate -dimsu make test-app` on the row: 282 tests, 2 failures, both in `TerminalUITests`. Both passed
  alone and in their class run, and are logged in `spec/flaky-tests.md`. The run's build may predate the row fixes,
  which change sheet text, docs, the PDF size, and tests.
- `make fmt-check`, `make check`, and `make build` pass after the fixes. `caffeinate -dimsu make test-package`: 4308
  tests, 10 skipped, 0 failures.
