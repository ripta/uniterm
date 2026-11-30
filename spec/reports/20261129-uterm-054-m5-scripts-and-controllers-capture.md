# UTERM-054 M5: scripts and controllers capture panes

Started 2026-11-29, as the fifth row of a `/work-queue next 6` run. The run's state is in
[the UTERM-047 M1-M2 report](20261128-uterm-047-m1-m2-rate-limit-status-per-source.md). Every commit is in this repo,
on `agent/petunia`.

The row's base is "Move UTERM-019 M3's finished row to history". Its dependency, UTERM-019 M3, finished earlier in this
run.

## Carried from earlier rows

- Pane capture joined the descriptor in UTERM-019 M1 at edition 0, with text saying it grants nothing, and sits in the
  set of kinds that hold no command power. M5 moves it to edition 1 with capture review text naming what a capture of
  the source pane reveals, and nothing about PDF or find. It leaves that set, so it holds power, and an earlier
  approval asks again. UTERM-019 M4 moves it to edition 2 for PDF output and find.
- UTERM-019 M3 built the shared handles, read-result, byte carrier, result store, and exec read hold. M5 reuses them.
- The user's decision "Each build's review text describes only what that build grants" holds.

## UTERM-054 M5

### What was built

- Scripts, controllers, and exec drivers capture a pane or tab with `capture`. The reply is held until the PNG is
  ready, then names a handle. `read-capture` reads it in chunks and `discard-capture` frees it. Handles reuse UTERM-019
  M3's result store, byte carrier, and exec read hold, and are owned by grant, tab, and caller kind.
- Pane capture moves to edition 1 and leaves the kinds that grant nothing, so an earlier approval asks again. Its
  review text names what a capture of the source tab shows, says any other tab must be one the program opened, and
  says it never shows a file outside the paths the program may read. It says nothing of PDF output or find.
- The browser adopts `TabScoping`. A tab outside the program's scope is refused with `outside-tab-scope`.
- A capture never shows a file the caller may not read. The image, text, and data viewers refuse with a new
  fourteenth reason, `outside-read-scope`. The map captures without the file's markers, pin list rows, and failed-file
  box, and keeps the program's own pins. A caller with no read access, such as an exec driver, reads nothing.
- The pane shows a pending state while a program's capture runs, and the user's cancel ends it. A program's capture
  never refuses the user's. A failure posts one notice per pane and grant for each run. A refusal decided before
  anything is drawn shows nothing.
- Authority is checked again when the image lands. Revocation, run end, a change of control, and pane close end a
  pending capture and free its results.

### Best guesses

- The failure reason rides as a `<reason>: ` prefix on the error message, since ScriptWire has no reason field. Tagged
  as an addition.
- A capture resolves a tab without the scope filter find and the commands use, so `outside-tab-scope` is reachable. The
  pane listing already shows every tab identity, so nothing new leaks.
- The calls are `capture`, `read-capture`, and `discard-capture`. Reading and discarding need pane control and handle
  ownership, not the capture power again.
- A questions pane is unreachable to a program's capture, and its applet scope for a program is empty.
- The pending state turns on only after the applet is asked, so a refusal decided at once never flashes it. This
  touches the user's own Copy and Save Screenshot path too.
- The pane-source clause, which ScriptWire cannot express, moved to UTERM-055 M1 as a new check, by amendment.

### Review

- Reviewer:
  - Fixed, user's call left open: a caller that may not read the map's file still gets the map at the region the user
    chose. Loading a file fits that region to the file's pins, so the image shows where the pins lie. The user's
    decision leaves out the file layer and its pin rows, and does not settle the region. The As built, the Decision
    Log, and `docs/scripting.md` now say so plainly. Behavior is unchanged.
  - Fixed: nine guards had no test that would go red without them. These were the browser and text viewer re-asks
    when the page lands, three branches of the completion check, a change of control, window close, the per-pane
    notice key, and a handle used across caller kinds. Each new test was shown red by breaking its guard. The
    cross-kind test found a real gap: a discard did not check the caller kind. That is fixed. The window-close
    cleanup turned out to be redundant with pane close, and was removed.
  - CONFIRMED, fixed: the review text said a capture shows the tab the program runs in, then said it never shows a
    tab it did not open.
  - CONFIRMED, fixed: UTERM-055 M1 did not carry the clause moved to it.
  - Fixed: proposal marker placement and wrapping, missing `(autonomous)` tags, and a test's missing doc comment.
  - PLAUSIBLE, traced, no bug: `read-capture` and `discard-capture` run no authority check in the window. The host
    authorizes every call and checks pane control first, and every way a grant ends frees its handles.
- adr-impact: consistent with ADR-05, ADR-07, ADR-08, ADR-11, ADR-13, ADR-14, and ADR-18. It found that the
  `discard-capture` doc comment claimed it could end a pending capture, which no handle can name. Fixed. The reason
  prefix is a wire convention ADR-13 C1 covers at version 0, so it does not pass the ADR bar now.
- The read-scope bug, `20261122-capture-bypasses-image-viewer-read-scope`, is partly fixed. The map region stays open
  in it for the user.

### Checks

- `make fmt-check`, `make check`, `make check-external-versions`, `make build`, and `make fuzz` pass. External
  versions stay at 0.
- `caffeinate -dimsu make test-package` after the fixes: 4240 tests, 10 skipped, 0 failures. The first build's first
  run had two `ImageZoomTests` failures under load, in a file M5 did not touch. They passed alone and in the next
  full run.
- `caffeinate -dimsu make test-app-select` on `TerminalUITests`, `BrowserUITests`, `DataViewerUITests`, and
  `ControllerConsentUITests`, before the review fixes: 51 tests, 0 failures, and no crash reports.

### Left to the user

- The map capture region for a caller that may not read the map's file.
- No UI test drives a program's capture. The pending state and its cancel, and real captures of a terminal with the
  user's fonts, a live web page, and a map with tiles, have not been seen on screen.

## Row review

The range is the one commit "Let scripts and controllers capture the panes and tabs they control, never showing a file
they may not read". The fixes are in "Keep the map capture's open region question open in code, and fail a browser capture
closed".

- Reviewer: M5 does not regress M1 to M4's user capture path. The user's decisions and their wording are intact, and
  the open map region is stated the same way in the proposal, the docs, and the bug file.
  - CONFIRMED, fixed: the map capture's doc comment said the region is not part of the file's contents, which settled
    in code what is left to the user.
  - PLAUSIBLE, fixed without a test: the browser's capture skipped the scope re-check and succeeded if the applet was
    gone when the page landed. It now fails closed, like the text viewer. No test can reach a deallocated applet there.
  - Fixed: a test's real 50 ms sleep is now a bounded hop loop with no timer. It was shown red by answering early.
  - Fixed: a long proposal line, the docs' trailing blank line, and the bug file's stale estimate.
- adr-impact: consistent with ADR-05, ADR-07, ADR-08, ADR-09, ADR-11, ADR-13, ADR-14, ADR-15, ADR-16, ADR-17, and
  ADR-18. No ADR candidates.

### Checks

- `make fmt-check`, `make check`, and `make build` pass after the fixes.
- Full `caffeinate -dimsu make test-app` on the row: 282 tests, 0 failures. It ran while the row fixes were being
  made, so its build may predate them. They change only a browser branch no test reaches, a comment, and a test.
- `caffeinate -dimsu make test-package` after the fixes: 4240 tests, 10 skipped, 0 failures.
