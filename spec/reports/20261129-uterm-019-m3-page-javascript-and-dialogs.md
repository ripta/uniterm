# UTERM-019 M3: page JavaScript and dialogs

Started 2026-11-29, as the fourth row of a `/work-queue next 6` run. The run's state is in
[the UTERM-047 M1-M2 report](20261128-uterm-047-m1-m2-rate-limit-status-per-source.md). Every commit is in this repo,
on `agent/petunia`.

The row's base is "Move UTERM-019 M1-M2's finished row to history". Its dependencies, UTERM-041 M1 and UTERM-042 M2,
are DONE, and UTERM-019 M1-M2 finished earlier in this run.

## Carried from earlier rows

- The user's decision "Each build's review text describes only what that build grants" holds. M3 moves browser script
  to edition 1 with its full review text, takes it out of the set of kinds that grant nothing, and names the frame and
  event coverage it unlocks, per ADR-14 P8 and P10.
- M3 adds its capability names to the capabilities reply once its commands work.
- Dialog-opened events were proved only at the applet layer in M2. M3 adds an end-to-end test once a caller can hold
  browser script.

## UTERM-019 M3

### What was built

- `run-script` runs a controller's JavaScript in a frame of a tab it owns, in an isolated world or the page world, with
  typed arguments. It answers at once with a handle. A `script-finished` event names the handle, and `read-result`
  reads the result in chunks up to a byte cap. Handles are owned by grant, tab, and caller kind, capped per tab, and
  freed on discard, at run end, on revocation, and on tab close.
- The result is copied in the page into a JSON string by a copier built from builtins captured before page code runs.
  WebKit never converts a page object, because its conversion of a cyclic result crashes the app. A Date is accepted
  only when it passes the engine's brand check.
- A byte carrier joins the applet contract, and a byte value joins ScriptWire. Exec drivers read chunks as base64
  `data` with an `offset`, at most 512 KiB each, and reads past what the driver's stdin can take are held and released
  when the writer frees room.
- Injections run a controller's script at a chosen time in chosen frames on later loads. One owner keeps each tab's
  user-script list, so removing the unsent-input tracker or a controller's injections leaves the others.
- Alerts, confirms, and prompts in a controller tab are events the controller answers. The dialog card says a
  controller drives the tab, and a press that began on one dialog never answers the next.
- At run end or revocation, every scripted tab is rebuilt with no injections, unless it holds unsent input or a post
  result, which keeps a run-ended marker and a "Rebuild Tab" action. Workers a scripted site registered during the
  run are removed. A quit bounds that removal at 5 seconds and records when it did not finish.
- `await-result` joins chunks, accepts exactly one form, and discards its handle on success, on error, and on
  interrupt. The interrupt case is a guard in the shim that frees the handles an interrupted form reserved.
- Browser script moves to edition 1 with review and display text naming JavaScript, dialogs, page events, and frames.
  It leaves the set of kinds that grant nothing, and an earlier approval asks again.

### Best guesses

- Read-result shapes follow UTERM-055: a chunk is `data` and `offset`, a pending handle is `pending`, and an empty
  chunk ends the result.
- Limits: 16 handles and 16 injections per tab, 16 MiB per result and 32 MiB per run, 48 KiB script chunks, and 80
  held exec reads.
- The exec hold keys on the command name `read-result`, so it covers member commands.
- A tab counts as scripted if any document it loaded during the run was scripted, which over-rebuilds and never
  under-rebuilds.
- A page-world run on a document that loaded before the controller owned the tab has no copier. The first build
  refused it outright. The row review changed that: see below.

### Review

- Reviewer:
  - CONFIRMED, fixed: a page-world result posing as a Date could hand WebKit a cyclic object past the copy guard, and
    page script could replace the builtins the guard used. The copier rewrite above fixes both.
    `BrowserHostilePageTests` covers a fake Date, replaced builtins, throwing and cyclic getters, a Proxy, and a
    `toJSON` trap, and checks the app still runs after each. The fake Date test failed on the first build.
  - Fixed: the build had amended "`await-result` discards its handle on interrupt" because Janet's interrupt runs no
    cleanup. The shim now frees an interrupted form's handles, and the check's text is restored. The interrupt tests
    went from 16 leaked handles to none.
  - PLAUSIBLE, confirmed and fixed: worker removal fetched the store twice and could remove a site registered between
    the fetches. It now removes exactly the records it read, and covers sites a scripted tab navigated to.
  - PLAUSIBLE, confirmed and fixed: a press dragged off a dialog button swallowed the next dialog's keyboard answer.
  - Found by a new test and fixed: `discard-result` had no power check, so a holder of another power could free a
    script's handle.
  - Fixed: a dead function and comment craft.
  - Contracts first built without a red were each shown red by breaking their guard: one-form parsing, held reads,
    forged frame reports, the script-list owner, handle ownership, and the run-end dialog ordering.
- adr-impact: consistent with ADR-03, ADR-07, ADR-08, ADR-11, ADR-13, ADR-14, and ADR-18. Fixed under ADR-05 P4: the
  worker removal at close now has a stated bound. Both ADR candidates, the page-side copy and the per-reporter frame
  secret, apply existing ADRs or stay inside one component, so neither passes the bar.

### Checks

- `make fmt-check`, `make check`, `make build`, and `make fuzz` pass. External versions stay at 0.
- `caffeinate -dimsu make test-package` passes after the fixes.
- The first scoped UI run, on the build before the fixes, had 5 failures: two download tests, a Command-W reopen
  test, and two consent tests. Obsidian, WezTerm, and Chrome were frontmost at test starts, so the screen was in use.
- The same classes after the fixes: 7 failures, a different set, with Messages and Chrome frontmost at test starts.
  Every failing test from both runs passed alone right after, 17 tests in all. Logged in `spec/flaky-tests.md`.

### Left to the user

- The dialog card's controller note and the browser script sheet have no UI test, and have not been seen on screen.
- A real Ctrl-C during `await-result`. The tests drive the interrupt through the host callback.

## Row review

The range runs from "Move UTERM-019 M1-M2's finished row to history" to "Let a controller run JavaScript in its
browser tabs, answer their dialogs, and leave no trace at run end". "File a bug: an unresolved host clears the
browser's address bar" in that range is another session's. The fix is in "Let a page-world script on a page loaded
before the controller return a primitive".

- Reviewer: no regression of M1 or M2. The shared pieces UTERM-054 M5 and UTERM-055 M1 reuse are generic and
  documented. The user's decisions and their Pending overrides are intact.
  - CONFIRMED, fixed: the proposal promised the page world "stays available on request", but a page-world run on a
    document that loaded before the controller owned the tab was refused, with a remedy the script might not hold
    the power for. Such a run now returns a primitive result whole, tested only with `typeof` and `=== null` so the
    page can replace nothing it relies on. An object is refused with a message naming a primitive such as
    `JSON.stringify(...)`, the isolated world, or a reload that needs browser navigation. "Content world" is amended,
    and M3 gains a check. The four new tests failed first, with 69 failures, and pass after.
  - CONFIRMED, fixed: no test covered the no-copier branch. The new tests do, including a hostile page that patches
    prototypes, `Symbol.toPrimitive`, and `JSON.stringify`.
- adr-impact: no conflicts. The ADR-05 P4 bound on worker removal holds in the committed code.

### Checks

- `make fmt-check`, `make check`, and `make build` pass. `BrowserScriptTests` and `BrowserHostilePageTests` pass, 37
  tests.
- `caffeinate -dimsu make test-package`: 4196 tests, 3 failures, all in the known
  `ProcessReaperTests.testTheReaperLogsThePidPathAndFailuresButNotAGoneHelper` log-read flake, which passed alone.
- The scoped UI classes passed alone after the screen-in-use runs. The full UI suite runs at the run's final review.
