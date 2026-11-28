# UTERM-054 M1-M4: screenshot a pane or tab

Started 2026-11-28, as the fourth row of a `/work-queue next 8` run. The run's state is in
[the UTERM-023 M1 report](20261128-uterm-023-m1-the-command-starts-clean.md). Every commit is in this repo, on
`agent/petunia`.

The row waits on UTERM-054 M6, its earlier row, which is finished. Its base is "Move UTERM-054 M6's finished row to
history". M5 is not in this run.

## Best guesses from the plan

- Reason names are proposed in M1 and pinned in a test. External versions are at 0, so a later change lands in place.
- The menu home is File, beside Save As. The time bound is 10 s. The pending badge is a sibling of the applet view, so
  it never enters the image.
- The browser clamp is a pixel-area constant. It crops, and the result says it was cut.
- Checks that need program capture through ScriptWire, which is M5, are tested through the host API with a fixture
  program caller. Where the code does not exist yet, the check moves by amendment to M5.
- M4 leaves UTERM-069 M1 a caller whose source tab is optional, and a tab-scope predicate the applet owns.
- M4's Ghostty patch is `004`. It forces a Ghostty rebuild, which runs with the sandbox off.

## UTERM-054 M1

### What was built

- An optional `PaneCapturing` applet capability, checked with `as?`. The image, text, data, and Questions applets
  adopt it. A tab capture is the tab's content without host chrome. A pane capture is the whole applet view.
- A host `ScreenshotService` owns the capture lifecycle:
  - one pending capture per pane, with a sequence guard and a 10 s bound that covers capture and encode
  - a pending pill with Cancel, drawn as a sibling view so it never enters the image
  - PNG encoding at 144 dpi, off the main thread
- Copy Screenshot, Copy Pane Screenshot, Save Screenshot As…, and Save Pane Screenshot As… are uniterm-owned pane
  commands in File section 1, with no default key. An applet without the capability shows them disabled.
- Copy goes through an injected pasteboard. Save goes through an injected panel and a new shared `FileReplacement`
  write. That write replaces the map viewer's private temp-and-swap.
- Default names are cleaned of control, format, and separator scalars, and capped at 255 bytes. The default folder
  comes from the screenshot folder setting through an injected reader, and falls back to Desktop.
- Nine reason names are pinned in a test. Hidden and minimized panes are refused with a named reason.
- The image viewer renders its layer tree, since `cacheDisplay` leaves out raw layers. The text viewer draws PDF pages
  over the view, since `cacheDisplay` leaves PDFKit text blank. Markdown returns `unsupported-content` until M2.

### Amendments

- M1's first check now says the commands are disabled, not absent. The decision text allows "disabled or absent".
- M1's large-PNG check names a 100 ms bound, since ADR-08 sets no number.
- "Copy and save are separate commands" now names the shared write instead of the map viewer's Save As route.

### Implementer best guesses

- Disabled, not absent, so the fixed titles stay in the palette like every other inapplicable uniterm command.
- The time bound is 10 s, internal.
- A Copy that finishes while a later Copy is pending is held. It writes if the later one ends without writing, and is
  dropped if the later one writes.
- A success posts an info message, since a copy has no other visible effect.
- Hidden and minimized panes are refused, not rendered. No test can prove a hidden view renders.
- The view-capture cap is 50M pixels, which covers an 8K display. A draw already running on main cannot be
  interrupted by the 10 s bound.
- PDF selection and find highlights do not appear in a capture.
- Stripping every format scalar from a name also splits joined emoji.

### Review

- Reviewer:
  - CONFIRMED, fixed: the temp name was the target name plus 46 bytes, so any name of 210 bytes or more failed with
    ENAMETOOLONG. That includes names the app suggests under its own 255-byte cap. The regression test failed first
    with POSIX 63. The temp name is now `.uniterm-<UUID>`. The map viewer's old write had the same flaw.
  - Fixed: the success post was not recorded in the proposal.
  - PLAUSIBLE, confirmed and fixed: a completed Copy was dropped silently when a later Copy failed. It is now held.
  - Fixed: four real sleeps in tests, replaced by deterministic signals.
  - PLAUSIBLE, fixed: bidi overrides and separators survived name cleaning.
  - Advisory, recorded: main-thread view rendering cannot be interrupted. The cap was lowered from 100M to 50M pixels.
  - Fixed: one comment over the wrap width.
- adr-impact: consistent with ADR-01, 04, 05, 07, 08, 13, 15, and 17. Neither suggested candidate passed the bar. The
  host capture lifecycle falls under ADR-08 and ADR-05. The 100 ms figure is the bound ADR-08 asks a design to name.

### Checks

- `make fmt-check lint check`, `make build`, and UI `build-for-testing`: pass.
- Touched package classes: 973 tests before the review, and 242 after it, all passing.
- `make test-app-select UI_TESTS='DataViewerUITests CommandPaletteUITests'`: pass, including the new
  `testSaveScreenshotAsWritesAPNGOfTheTable`.
- Test cost: the large-PNG test takes about 2.4 s, almost all of it building the noise image. The other new classes run
  in under 1 s.
- `caffeinate -dimsu make test-package`: 3613 tests, 10 skipped, 0 failures, in 322 s.

### Left to the user

- A screenshot of each adopting applet in the real app: image, text (plain and PDF), data, and Questions.
- A minimized window's capture. Only the refusal path is tested.

## UTERM-054 M2

### What was built

- The browser captures its viewport through `WKWebView.takeSnapshot`, for the tab or the whole pane. The error page is
  drawn before WebKit starts and composited over the snapshot when it lands.
- Copy Full Page Screenshot and Save Full Page Screenshot As… are offered only for an applet that takes a full page,
  which is the browser alone. They sit in File section 1, with no default key.
- The full page is a PDF of the content-size rect, rasterized on a detached task. A spike on macOS 26 showed
  `takeSnapshot` leaves everything past the viewport blank. The PDF draws fixed, transformed, canvas, and off-screen
  layers correctly.
- The clamp crops to the top left at 50M pixels of area or a 16,384 px side, and the image carries `isClamped`. A
  clamped capture posts a warning. A size that is not a number returns `render-failed`.
- A page held in its own dialog returns a new tenth reason, `page-blocked`. A spike showed the snapshot never
  completes while `alert()` is up.
- A tab that has loaded nothing returns `no-content`. Markdown takes the viewport through the same route.

### Amendments

- The decision "The browser captures the viewport, and offers a full page" names the PDF route instead of
  `takeSnapshot` first.
- M2's checks for the PDF route, the dialog, the program overlap, and macOS 26 were amended. A `no-content` check was
  added. M1's As built was updated for Markdown and the tenth reason.
- UTERM-019's "Full-page snapshot" now names the PDF route and the `uniterm.capture` content world.
- A new risk says how the in-app PDF parse is contained: the PDF comes from WebKit, its size is checked against the
  clamp before any bitmap exists, and the rasterize runs detached.

### Implementer best guesses

- The clamp crops instead of scaling or refusing.
- A page dialog is refused at once with `page-blocked`, instead of timing out.
- A full page while the error page shows returns the tab capture.
- The program-and-user overlap is tested at the applet with a fixture program caller. The host's per-pane rule is M5.

### Review

- Reviewer:
  - PLAUSIBLE, confirmed and fixed: a fresh tab whose first load failed returned `no-content` for every target,
    instead of its error page. The new test failed first on the old guard.
  - PLAUSIBLE, not confirmed: scrolled pages are captured from the top. The new test passed on the first run, so no
    code changed. The test still pins it.
  - Fixed: the page frame is read before WebKit starts. The viewport area check uses the backing scale.
  - Fixed: three tests that proved nothing were retired, a huge-page test gained a pixel check, five comments were
    corrected, and a self-contradicting As built sentence was reworded.
  - Fixed: UTERM-019's full-page decision still named the disproven route.
- adr-impact: consistent with ADR-04, 07, 08, 11, and 13. Its one ADR-07 point became the new PDF risk.

### Checks

- `make fmt-check lint check`, `make build`, and UI `build-for-testing`: pass.
- Touched package classes: 381 tests before the review, and the 26 in six touched classes after it, all passing.
- `make test-app-select UI_TESTS=BrowserUITests`: pass, before the review fixes.
- Test cost: the new classes take about 4 s together.
- `caffeinate -dimsu make test-package`: 3631 tests, 10 skipped, 0 failures, in 325 s.

### Left to the user

- A viewport and a full-page screenshot of a long real page in the real app.
- What a clamped Copy shows in the status bar.

## UTERM-054 M3

### What was built

- A probe on macOS 26 showed that the AppKit view capture of `MKMapView` renders its tiles, matching `layer.render`
  pixel for pixel. It leaves out annotation views. So the map captures through the view route, and each visible live
  marker view is composited once at its converted point. `MKMapSnapshotter` was not built.
- The tab is the map view alone. The pane is the whole view, including the pin list.
- The place search and the failed-file box are already in the base image. Only the part of each that a marker sits
  under is redrawn, so a marker never covers them.
- A map whose tiles failed to load returns a new eleventh reason, `tiles-unavailable`, until the next load finishes.
- A marker or overlay that fails to draw fails the capture with its reason.

### Amendments

- "How the map viewer captures" and M3's second check now say "a map whose tiles failed to load", instead of a
  snapshot that cannot get its tiles. M1's As built counts eleven reasons.

### Implementer best guesses

- A new reason, `tiles-unavailable`, instead of reusing `no-content` or `render-failed`, which mean other things.
- The error fires only on a reported tile failure. A map still loading captures what the screen shows.

### Review

- Reviewer: no blocking plan gap.
  - PLAUSIBLE, fixed: two tests kept the real map delegate, so offline tile failures could fail them. Every capture
    test now uses a controlled delegate, so no test needs the network.
  - PLAUSIBLE, fixed: pin assertions read real tile colors. The tests now blank the base map and count exactly the
    marker's pixels.
  - PLAUSIBLE, traced: chrome was drawn twice. In a shown window, markers never appear in the base image, so they
    composite once. The chrome is in the base image, so only the overlapped part is redrawn. The new test failed
    without the redraw pass, with 956 accent pixels showing through.
  - Fixed: a marker that failed to draw was dropped from a "successful" image. It now fails the capture.
  - Fixed: a weak test was retired. A test now drives the real `mapViewDidFailLoadingMap` path. A history comment was
    trimmed.
- adr-impact: consistent with ADR-07, ADR-08, and ADR-13. No candidates.

### Checks

- `make fmt-check lint check`, `make build`, and UI `build-for-testing`: pass.
- Touched package classes: 185 tests before the review and 171 after it, all passing. `MapCaptureTests` runs 6 tests
  in about 8 s.
- `make test-app-select UI_TESTS=MapViewerUITests`: pass, before the review fixes.
- `caffeinate -dimsu make test-package`: 3637 tests, 10 skipped, 0 failures, in 333 s.

### Left to the user

- Screenshots of a map with real tiles and pins in the real app. Check that pins are not visibly double-drawn, and
  whether a selected pin's callout appears.
- A map taken offline gives the `tiles-unavailable` notice.

## UTERM-054 M4

### What was built

- Ghostty patch `004-capture-frame.patch` adds `ghostty_surface_capture_frame`. It queues a render-thread message that
  updates cells under the state mutex, draws a frame, and lends the IOSurface pixels and color space to a callback
  while it holds the draw mutex. A hidden surface rebuilds its swap chain for the draw. The patch also fixes the
  pinned IOSurface wrapper's lock and unlock, which did not compile once called. It builds offline on the pin.
- `TerminalSession.captureFrame` exposes it inside TerminalSurface only, per ADR-01. A full queue, a closed session,
  or a frame over 50M pixels fails the capture by reason. The default for other sessions completes on a later turn.
- The terminal and the REPL adopt `PaneCapturing`. An unselected tab, a background pane, and a minimized pane capture
  as fresh frames, never a stale one. The tab is the frame. The pane adds the tab bar and link preview.
- Terminal tab owners come through `CallerOwning`. They end with the grant, the tab, and a new control generation, and
  `adoptFirstTab` records them. `TabOpening.openTab(startingIn:for:)` carries the caller.
- A new AppletKit protocol, `TabScoping`, holds the tab scope: owned tabs plus the source tab. A REPL counts as one tab.
  A new twelfth reason, `outside-tab-scope`, refuses a program's capture outside it. The host gained
  `sourceTab(ofSessionRoot:in:)`.
- This leaves UTERM-069 M1 a caller with an optional source tab, and an applet-owned scope predicate.

### Amendments

- "How the terminal captures" now says the patch lends its pixels to a callback under the draw mutex, instead of
  drawing into a caller's buffer.
- The ScriptWire halves of four M4 checks moved to M5. They are tested now at the applet with a fixture program
  caller. M5 now says the browser must adopt `TabScoping` for its refusal to hold.
- M4's tearing check says the draw lock is structural and untested. The render thread runs the capture and the draw
  one after the other, so no test can force them to overlap.

### Implementer best guesses

- A new reason, `outside-tab-scope`, since no existing name fits a scope refusal.
- The terminal captures states it can render fresh instead of refusing them. A pane capture of an unselected tab is
  still refused.
- A pane of two or more tabs needs every tab-bar title in the program's scope, checked again when the frame lands.

### Review

- Coordinator's full package run: FAILED. `testAnOSC7ForAnotherHostReportsItsHostAndKeepsTheDirectory` reported the
  local host name, and the process then ended. The suite had passed on the base commit.
  - Root cause: the new `TerminalFrameCaptureTests` started the process's first terminal engine without the
    integration tests' `SHELL` and `ZDOTDIR` isolation. The engine keeps the environment it saw then, so later shells
    read the developer's own dotfiles.
  - Proof that the patch was not the cause: the suite passed with 004 and the Swift capture code in place and the test
    file removed. It also passed with 004 removed. It failed only with the test file present and running first.
  - Fixed: the new test class now sets the same isolation. This is another instance of the hidden process-wide state
    that draft UTERM-074 removes.
  - The env test's silent exit under `make test-package-select` alone is the open bug
    `20261127-terminal-test-exits-silently-under-make-select`, which predates this run.
- Reviewer: every M4 check is met.
  - CONFIRMED: the tearing test could not fail on its regression. It was renamed, and the claim moved to As built.
  - CONFIRMED, fixed: real sleeps in the new tests, and needlessly widened applet members.
  - PLAUSIBLE, fixed: a tab opened while a program's pane capture waited could leak its title. The scope is checked
    again on arrival. The new test was not run against the old code.
  - PLAUSIBLE, fixed: the frame was tagged Display P3 without reading the surface. The patch now passes the
    surface's color space, and a test checks a non-primary color.
  - PLAUSIBLE, fixed: up to 400 MB copied under the draw mutex. The cap is now 50M pixels, checked before any copy.
  - CONFIRMED, fixed: the protocol default completed synchronously against its doc.
- adr-impact: consistent with ADR-01, 02, 08, 13, 14, 15, and 17, and with CLAUDE.md's rule against hidden state
  between terminals. A general rule on local libghostty patches did not pass the ADR bar.

### Checks

- `make fmt-check lint check`, including `check-ghosttykit-imports`: pass.
- `GHOSTTY_OFFLINE=1 make ghostty` through `cg_run`: pass, before and after the patch change.
- `make build` and UI `build-for-testing`: pass.
- Touched classes plus all of `TerminalSurfaceTests`: 429 tests, 4 skipped, 0 failures, after the fixes.
- `caffeinate -dimsu make test-package`: 3663 tests, 10 skipped, 0 failures, in 342 s, after the fixes.

### Left to the user

- A screenshot of the terminal and the REPL in the real app, with the user's own colors and fonts.
- A minimized window's capture.

## Row review

- Reviewer, over the row's range: nothing blocking. The host has no special case for any applet.
  - PLAUSIBLE: UTERM-069 M1's check that capture calls are tested for every caller kind needs a ScriptWire capture
    call, which only UTERM-054 M5 builds. Handled in UTERM-069 M1 by the plan's best guess: its ScriptWire half moves
    to M5, and M1 tests at the applet with `CaptureCaller`.
  - CONFIRMED, fixed: a tab ID the applet doesn't have got `unselected-tab` from the shared refusal and `no-content`
    from the terminal and REPL. Both now return a new thirteenth reason, `unknown-tab`. `unselected-tab` keeps its
    meaning: a tab the applet has, but not the one showing. The updated tests were not run against the old code.
  - CONFIRMED, fixed: duplicated code. The terminal and REPL share a new `TerminalCapture` target, which names no
    GhosttyKit type. The five copies of the bitmap context and pixel-limit guard now share `BitmapContext`.
  - CONFIRMED, fixed: the `unsupported-content` message said "yet" for a full page that never becomes supported.
- adr-impact, over the range: no conflicts across all 18 ADRs.

### Row checks

- `caffeinate -dimsu make test-app`: 234 tests, 4 failures.
  - `TerminalUITests/testTheFileMenuOffersTheScreenshotCommandsForATerminal`: caused by this row. The test asserted
    that the full-page items were absent, but M1 settled on disabled. Fixed. `TerminalUITests`, `BrowserUITests`, and
    `DataViewerUITests` then passed.
  - `LaunchServicesOpenUITests`, both tests: an unowned failure, reproduced in a filtered rerun. A second uniterm
    instance was running, PID 14748. It was started at 11:15 by the user's hand-check script
    `~/tmp_work/uniterm-hand-checks/scripts/launch.sh`. The tests send their open to the first running app with the
    bundle ID, so the open went to the user's instance. The full run at 10:07, before that instance started, passed.
    The run left the user's process alone. The tests should pass once it exits.
  - `DockedPaletteUITests/testADockedPaletteTakesNoKeyboardUntilTheHotkeyAndGivesItBack`: failed once and passed in the
    filtered rerun. Cause unresolved. A passing rerun proves nothing.
- After the row fixes: `TerminalUITests`, `BrowserUITests`, and `DataViewerUITests` pass, and `caffeinate -dimsu make
  test-package` passes 3665 tests, 10 skipped, 0 failures, in 400 s.
