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
