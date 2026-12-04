# UTERM-055 M1 exec capture frames

<!-- session-report owner: work-queue coordinator, 2026-12-03 -->

This is the third row of the run. Its state, check scope, and plan best guesses live in `20261203-uterm-065-m1-m2-driver-read-scope.md`. The row starts after UTERM-065 is implemented and UTERM-066 M1 is done.

## Best guesses from the plan

- `pane` is the pane identity string that the hello and finds return, and it is required. This follows the 2026-11-28 amendment, the latest. "The frames' fields" and the M1 bullet that still say "node ID, may be left out" are amended to match.
- The `ended` reason has no exec code today. Its fixed `code` is picked from the existing set, documented, and pinned by a test.
- UTERM-066 M1 landed first. So a packaged driver's capture request that its package did not declare is refused with no prompt, through the shared `askDriver` gate.

## M1 Exec capture frames

### Commits

- "Let an exec driver capture panes it may read and read the PNG back"

### What landed

**The frames**

- `capture`, `read-result`, and `discard` frames at exec protocol version 0, with strict decoding. A frame with no `pane` ends the driver by name.
- An optional `reason` on the exec error object. Each reason has a fixed `code`, pinned by a test. Two reasons are exec's own: `ended` and `denied`. Both ride on `refused`.

**The capture power**

- The capture runs through the shared program capture with the driver as caller. Notices post under the driver's own status source.
- The per-run capture power is a Pending Requests row with Allow Once and Allow for This Run.
  - It is held on the attachment and counted by the badge.
  - A revoke, a new run, or the run's end clears it.
- Targets are the anchor, plus remote-controlled members of the groups this run owns.
  - A member's capture ends when the member loses remote control, or when its control generation changes.
  - The anchor's own capture survives a change of the anchor's mode.
- A packaged driver whose package did not declare pane capture is refused with no prompt.

**Reads and Revoke**

- Capture reads share UTERM-019 M3's read hold and its count.
- Revoke replaces queued capture chunk replies, in place and in order, with `ended` errors. A frame already being written is neither cut nor repeated.
- The reply's `scale` comes from the finished image's own scale. It never comes from the window's backing scale.

**Docs**

- `docs/scripting.md` has a new "Driver captures" section.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check` | pass |
| `make test-package-select` on 23 classes, first round | 299 tests, 0 failures |
| `make test-package-select` on 17 classes after the review fixes (coordinator rerun) | 249 tests, 0 failures |
| `make test-app-select` on `ExecPaneUITests/testADriverCapturesTheFullPageOfABrowserTabItsLayoutOpenedAndReadsThePNG` | pass (18.8 s, then 20.3 s after the review fixes) |
| `proposals.py check` | only the row-finish findings the coordinator owns |

The new UI test failed twice before it passed. Each failure was a test fault, not a product fault.

1. The planted anchor came back disconnected. A restored pane's saved control is shown, never applied. So the driver's layout was refused. The test now enables remote control before Run.
2. The blank browser page had no content, so the capture answered `no-content`. The test now serves a tall local page through the browser fixture server. The driver fixture retries `no-content` with bounded, logged attempts. UTERM-054 makes `no-content` on a loading tab retryable.

After the first failure, xcodebuild printed "Restarting after unexpected exit, crash, or test timeout" and then ran 0 tests. The implementer found no `uniterm` or UI-runner crash report. The only report from that hour is an earlier `xctest` abort from a package run. The coordinator could not list the crash folder, because the permission check denied it. The restart did not repeat on the next two runs.

The coordinator viewed the panel capture. The row reads "The driver perl asks to capture the full page of a tab of the pane “127.0.0.1”. A capture reads whatever the pane shows." It offers Allow Once, Allow for This Run, and Deny. The history showed a 986x6000 PNG at density 2.000 that joined in one chunk, followed by `not-found` for a read after the discard.

Test cost: the 20 s burst test was retired. A 3 s channel test now proves that capture reads use the hold. The shared-count test moves about 60 MB through a pipe.

### Best guesses

These are recorded as run best guesses in UTERM-055's Decision Log:

- `pane` is the required identity string, per the 2026-11-28 amendment. "The frames' fields" and the stale M1 bullet are amended to match.
- `tab` is required for content and full-page captures, and a pane capture that names a tab is refused. This removed "leaving it out names the selected tab". That sentence sat under an autonomous decision. The user accepted the proposal as a whole on 2026-11-22, so the user may want to confirm it.
- The capture caller carries the driver's read access, since UTERM-065 gave drivers a read scope. The old text said a driver holds none.
- The reasons `ended` and `denied` are exec's own. A withdrawn ask maps to `ended`. `denied` has no `addition` tag, since the settled deny path implies it.
- A tab that does not resolve gives `not-found` with reason `unknown-tab`, per UTERM-054.
- The ADR-08 check is stated as a bound: one 512 KiB chunk per read, encoded on the main thread.

### Review

The review found no code defect. It confirmed that revoke replacement, every authority-end path, strict decoding, and the shared hold are correct.

Fixed:

1. CONFIRMED. The docs said a capture `denied` offers no Ask Again. Capture does offer it.
2. CONFIRMED. The docs said a capture's errors always carry a reason. Many carry only a code. The docs now also say `no-content` on a loading tab is retryable.
3. Member authority-end tests were added: lost remote control and a generation bump. Two `keeping` tests prove another caller's capture still ends.
4. An end-to-end revoke test now drives real `read-result` frames through the channel. Removing the `.captureRead` tag made it fail, and the tag was then restored.
5. A test now shows capture reads and browser reads sharing one held count.
6. The 20 s burst test was retired. A 3 s routing test replaced it.
7. The reply's `scale` now comes from the image. The clamp test sets density 3, and the PNG's pHYs proves it.
8. A capture of a browser showing a tab the user opened is refused through the real browser's tab scope.
9. A test-only `isEmpty` was removed from a production type.
10. The `release(pane:keeping:)` doc was rewritten.
11. `askDriver` joined the isolation test's forbidden names for script paths.

ADR impact found no conflict, deviation, or supersession. It found the change consistent with ADR-08, 11, 13, 14, and 16. Two candidates were weighed and do not clear the ADR bar: an exec-owned `reason` namespace, and `ended` as a reason shared across transports. Both stay in the proposal. Revisit them when the exec wire is declared stable, or when a third transport adopts `reason`.

## Row review (UTERM-055 M1)

### Commits

- "Drop the capture's unused scale and replace sleeps with barriers in capture tests"
- "Mark UTERM-055 implemented and move its row to history"

The row review found no blocking issue. It confirmed that the `scale` change leaves every shipped applet's reply unchanged. Each one already passes the window's backing scale. The browser's full-page clamp keeps its density.

It confirmed that the new tests are not vacuous, and it found no security problem. `proposals.py freeze --row-commit` reports no UTERM-055 hunk.

Fixed:

1. The capture finish took a `scale` parameter it no longer used. The parameter is gone.
2. Nothing pinned a script capture's reply `scale` to the image's density. `ProgramCaptureTests.testTheReplysScaleIsTheDensityTheImageRecords` now does. It reads the density from the PNG's pHYs bytes.
3. The docs said only a *pane* capture is refused with `outside-read-scope`. Content captures are refused too. The `ended`/`denied` bullet was rewrapped.
4. Two proposal bullets were rewrapped and split, with no word changes.
5. Four "nothing was sent" proofs in `ExecDriverCaptureTests` used real sleeps. Each now waits for a later request's answer as a barrier.

Checks: `make fmt-check`, `make lint`, and `make check` pass. `make test-package-select` passes on ExecDriverCaptureTests, ProgramCaptureTests, ScreenshotNamingTests, ExecCaptureFramesTests, BrowserDriverTests, ExecResultHoldTests, and ExecPaneTests. `proposals.py check` reports only the row finish.

No UI test changed in this round.
