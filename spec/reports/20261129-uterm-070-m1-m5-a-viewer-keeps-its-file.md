# UTERM-070 M1-M5: a viewer keeps its file when the new one fails to load

Started 2026-11-29, as the second row of a `/work-queue next 6` run. The run's state is in
[the UTERM-047 M1-M2 report](20261128-uterm-047-m1-m2-rate-limit-status-per-source.md). Every commit is in this repo,
on `agent/petunia`.

The row's base is "Mark UTERM-047 implemented and move its finished row to history". It has no dependencies.

## Best guesses from the plan

- M5 is the user's own check. It is not built. At the row's end the row splits by amendment into "UTERM-070 M1-M4",
  which moves to history, and "UTERM-070 M5", which stays in the queue. UTERM-070 stays `accepted`.

## UTERM-070 M1

### What was built

- The applet contract gains an aside load: a viewer can load a file beside the one it shows and swap only once the
  load ends. A viewer that does not load aside yet keeps today's check before its replace.
- The chosen swap is `async throws`, as the user decided on 2026-11-27. It throws the load's own failure, and a
  superseded choice throws a cancellation that says nothing. The pane's Open owns the warning. A drop starts the same
  swap through a synchronous sibling that posts the warning from the outcome.
- A program's `send`, `show`, and `show-markdown` cancel a chosen swap still waiting, and stay synchronous. `send`
  answers at once. The script host awaits the returned load off the reply path. A pane keeps its shown sent file and
  any files still loading. A finished load frees the earlier file, and a failed or cancelled one frees its own. Each
  file is removed once, and a closed pane frees them all.
- The map reads and parses off the main thread. It asks its discard question after the parse, reading the edits then.
  A failed file keeps the document, pins, edits, and undo history. The disk checker runs on its own generation, so it
  never drops an aside load. The map's check is gone, so a chosen file is read once. An "Opening <file>" segment
  shows until the commit or the failure.
- A `send` into a map with unsaved edits asks the discard question, as `send` did before. A decline keeps the edits
  and says nothing.

### Best guesses

- An M1 check asked for a map file that "changes on disk between today's check and the load so the load fails",
  failing on today's code. With the map's check gone, one read remains, so no file can fail only at the load. The check
  is amended: a failed file keeps everything, and the description never names a file the pane does not show. The
  second test is red on today's code. The first is a guard.
- The map's new-pane factory stays an in-place load, since a new pane has no old file to keep.
- Clear File Pins supersedes an aside load. Revert and a disk reload do not.
- A sent file's warning is posted by the pane-side wrapper, so it comes from one owner. A cancelled load is silent
  even when it also threw.

### Review

- Reviewer: no CONFIRMED correctness defect. The sent-file lifecycle, the supersede races, and the map's off-main
  read were confirmed by trace.
  - Fixed: the build kept the chosen swap as a non-throwing task, contradicting the user's decision "The chosen swap
    becomes `async throws`". It is now `async throws`, with the user's decision text unchanged. The new test could only
    be seen red as a compile failure, since its API did not exist before.
  - Fixed: the image viewer's `show` cancel of a waiting choice had no test.
    `ImageViewerControlTests.testShowSupersedesAChosenFileStillWaiting` failed with the cancel removed.
  - Fixed: the amendment's log entry tag and the two map tests' roles, and a comment that claimed a purpose its code
    no longer served.
  - PLAUSIBLE, traced: a superseded discard question stays queued as a sheet and shows before the current one.
    Answering it does nothing. Ending it needs a new host API, so it is filed as
    `20261129-superseded-discard-question-still-shows`.
- adr-impact: consistent with ADR-05, ADR-07, ADR-08, ADR-11, ADR-13, and ADR-14. No ADR candidates. The proposal
  already declined one for "a failed replace leaves the pane unchanged".

### Checks

- `make fmt-check`, `make check`, `make build`, and UI `build-for-testing` pass.
- `caffeinate -dimsu make test-package` passes after the fixes. 16 tests were seen red on today's code first.
- `caffeinate -dimsu make test-app-select` on `FileOpenUITests` and `MapViewerUITests` before the review fixes: 28
  tests, 1 failure. `testOpenWithSavesAPickThatCommandOFollowsAndClearsIt` could not click "Open With…" because the
  File menu never opened, which matches a known flake pattern. M1 touches no menu.
- Rerun on the final tree: 21 tests, 1 failure. `testThePanelStartsInTheShellsFolderOrHomeWhenTheFolderIsGone`
  saw its typed `rmdir` never run, and the runner restarted. No uniterm crash report appeared. Both FileOpen failures
  passed alone, and are logged as potential flakes. `MapViewerUITests` passed 20 of 20 in both runs.
- `proposals.py check` reports only the four Pending overrides in UTERM-047 and UTERM-061.

### Left to the user

- The "Opening <file>" segment during a slow map load. No test captures it.

## UTERM-070 M2

### What was built

- The image viewer opens a chosen, dropped, sent, or `show`n file beside the shown one in its decoder helper, at
  display priority, and swaps at the first decoded frame. A folder swaps once its scan finds a first image, and a
  folder with no images fails.
- The helper's open message names a source to keep. The helper and the client both drop the oldest source other than
  that one, so an aside open never evicts the shown image. The wire is at version 0 and changed in place.
- A helper crash or timeout during an aside load keeps the shown image and reports the new file's failure. The pane
  then reopens its shown file in a fresh helper, so zoom tiles still arrive.
- An aside load whose source the helper no longer holds fails at once, and one waiting on the helper ends at twice the
  helper's time bound. "Opening <file>" always clears.
- A `show` loads aside too. A failed `show` keeps the old image, and its `wait` reports `failed`, redacted by the
  failed file's own scope. A pending `show` handle never settles as shown with the old image. A failed aside `show`
  fails only its own handle, and a superseded one says nothing.

### Best guesses

- A failed `show` posts the warning a drop posts, so the user sees why the image stayed. Tagged as an addition.
- A pane with no image still loads aside. A failure there is a status bar warning, and the pane stays empty.
- The aside decode takes the helper's waiting slot only when it is empty or holds a prefetch. A displaced aside decode
  is asked again at the next answer.
- A folder is scanned twice: once to find the first image, and again by the pane after the commit.

### Review

- Reviewer: handles settle once, redaction uses the failed file's scope, and M1's contract is used, not bypassed.
  - Fixed, the complete option: the build had amended the check "The shown source is never evicted for it" to a
    weaker text, since the helper's source cache dropped its oldest entry. Nothing ruled out the fix. The open message
    now names the source to keep, and the check's text is restored. The new client and server tests failed with the
    keep rule disabled.
  - PLAUSIBLE, confirmed and fixed: after a helper loss during an aside load, zoom tiles stopped on the kept image.
    `testAHelperLostDuringAnAsideLoadLeavesTheShownImageAbleToZoom` failed first.
  - PLAUSIBLE, confirmed and fixed: an aside load whose source left the helper never ended.
    `testAnAsideLoadFailsWhenTheHelperNoLongerHoldsItsSource` and
    `testAnAsideLoadWaitingOnTheHelperEndsAtItsTimeBound` failed first.
  - PLAUSIBLE, confirmed and fixed: a failed `show` superseded before its report still warned.
    `testAShowThatFailedAndWasSupersededBeforeItsReportSaysNothing` failed with the warning.
  - Fixed: test cost notes on the real-time helper tests, the addition tag, and As built wrapping.
  - The "fails on today's code" tests were run against the old viewer and failed on behavior, not compilation.
- adr-impact: consistent with ADR-07, ADR-08, ADR-10, ADR-11, ADR-13, and ADR-14. The helper ships with the app, so
  its messages fall under ADR-13 P6. No ADR candidates.

### Checks

- `make fmt-check`, `make check`, `make build`, and UI `build-for-testing` pass.
- `caffeinate -dimsu make test-package`: 3948 tests, 10 skipped, 0 failures, after the fixes.
- `caffeinate -dimsu make test-app-select` on `ImageViewerUITests` and `FileOpenUITests` before the review fixes: 23
  tests, 0 failures. The script-driven `show` capture shows the image with its folder count.
- The same UI classes after the review fixes: 23 tests, 0 failures.
- `make test-helper-sandbox` passes after the helper's open message changed.

## UTERM-070 M3

Not started.

## UTERM-070 M4

Not started.
