# UTERM-010 M1-M7: the canvas applet

Date: 2026-12-13. A `/work-queue next` run of one row, UTERM-010 M1-M7. This report carries the run state.

The row builds the canvas applet. Programs draw a kept scene of typed shapes on it through the applet-command channel.
The scene has layers and is committed in revisions. Clicks go back to the program that owns the scene. The scene
exports as SVG and persists in a sidecar file. A Janet diagram module, with a layered layout, sits on top.

## Run state

- Base commit: "Fail a driver's waiting save as ended when its run ends or is revoked". The specs live in the code
  repo, so each milestone commit also carries its proposal edits.
- The run is serial, with no row branches or worktrees.
- Held rows outside this run:
  - UTERM-060 M5 is held, because `make ci-waiting-evidence` reports it WAITING.
  - UTERM-060 M7's trigger FIRED, but `next` took only the first row.

| Milestone | Status |
|-----------|--------|
| UTERM-010 M1 | DONE (UI classes passed later, at 20:16 and 20:18 UTC) |
| UTERM-010 M2 | DONE (UI classes passed later, at 20:16 and 20:18 UTC) |
| UTERM-010 M3 | DONE (UI classes passed later, at 20:16 UTC) |
| UTERM-010 M4 | DONE |
| UTERM-010 M5 | QUEUED |
| UTERM-010 M6 | QUEUED |
| UTERM-010 M7 | QUEUED |

## Plan-time answers from the user

- Sidecar sweep: keep the 2026-11-27 rule as written. The pile-up risk's premise was false: kept-aside layout copies
  are never deleted, and they are kept because they cannot be read. So once one exists, the sweep deletes nothing. M1
  corrects the risk text.
- Clear Canvas wording: the reference to the map's retired Clear Program Pins becomes Clear File Pins, as a correction
  of fact.

## Check scope

Every milestone runs `make fmt`, `make lint`, `make check`, and the full `caffeinate -dimsu make test-package`. The
package suite takes about 17 minutes. The coordinator also runs the UI classes the plan names for the milestone:

- M1: `CanvasUITests ExecPaneUITests ScriptRunUITests ScreenshotReviewUITests LauncherUITests`
- M2: `CanvasUITests ExecPaneUITests`
- M3: `CanvasUITests`
- M4: `CanvasUITests CommandPaletteUITests`
- M5: `CanvasUITests LayoutUITests`
- M6 and M7: no UI classes

The project has no suite map. Its CLAUDE.md "Test Scope" rule governs the UI scope.

## M1: the scene, staging, and the command schema

Commit: "Add the canvas applet: a kept scene programs draw on, staged and committed by revision".

The canvas applet lands with these parts:
- A scene of typed shapes in named layers, with staging and commit, and a declared extent.
- Bounds, ownership by the grant that committed the scene, a staged `clear`, and the user's Clear Canvas with undo.
- Theme-token and literal colors, pan and zoom, and pane capture.
- Plain inside labels on rectangles, circles, and ellipses.
- A new tagged schema case, so shared dispatch validates each shape by its `type`.
- A canvas-only bound on driver arguments, an eighth of the exec frame.

The first check found a real bug. A driver's commands to its own pane ran under one `driver <pane>` grant for every
Run and Restart, and the pane never heard that grant end. Each run now has its own grant, which ends at run end. A
revoke reaches the canvas through a separate hook. Every other applet's revoke behavior is unchanged.

### Fix round results

- `make fmt`, `make lint`, `make check`: pass.
- `caffeinate -dimsu make test-package`: 7,350 tests, 49 skipped, 0 failures.
- `proposals.py check`: no findings on UTERM-010.
- UI probe, 14:22 UTC: `make test-app-select UI_TESTS='CanvasUITests'`.
  - The UI test target compiled, including `CanvasUITests` and the `LauncherUITests` edit.
  - The runner then failed with "System authentication is running", because the screen is still locked.
  - The M1 UI classes are recorded as not run on the committed tree: `CanvasUITests`, `ExecPaneUITests`,
    `ScriptRunUITests`, `ScreenshotReviewUITests`, `LauncherUITests`, `MapViewerUITests`, `ImageViewerUITests`. A
    later milestone's UI run retries them.
- The reach check found a reach: access boundaries through the per-run grant and the driver bound, and wire formats
  through the tagged schema case and `open-pane`. The full package suite already ran. The project's Test Scope rule
  limits a full UI run to changes to shared UI helpers, and none changed.
- Scope widened past the plan: AppletKit `Applet.swift` (two new hooks), the revoke and read-end paths in WindowKit,
  `ExecDriverChannel.swift`, the Xcode project, `UITests/LauncherUITests.swift`, and several existing test files.

### Best guesses

- A fresh canvas's extent is 800 by 600.
- The description is `{}` at version 1, so a restored canvas is empty until M5 adds the sidecar.
- Clear Canvas lives in the Canvas menu.
- The owner refusal names the owner by its grant text.
- Labels:
  - Padding defaults to 4, and alignment defaults to the middle.
  - Label text uses the theme's `text` token.
  - `fit: true` is refused by name until M3.
- A revoke discards the run's staging, keeps its scene live, and fails its next command once, naming the revoke.
- The read-end path from a trust change does not reach the canvas.
- Connector endpoints use exact outlines for circles and ellipses, and the bounding box for every other shape.
- The launcher lists Canvas last. The REPL stays on Cmd-8, and Canvas takes Cmd-9.
- Additions, each recorded in the Decision Log with the `addition` tag:
  - a `status` read command
  - View-menu Zoom In, Zoom Out, and Zoom to Fit (`+`, `-`, `0`)
  - arrow-key panning

### Review dispositions

All seven first-round findings were fixed, as listed below. One gap remains: the cross-pane revoke test uses a
recording applet, not a browser or map pane. A real cross-pane revoke needs a driver controlling a second pane, and
the fixture that does that records no grant ends.

### ADR candidates

`adr-impact` named one: each exec run gets its own own-pane grant, and the host reports when it ends. It does not
pass the bar in "What Earns an ADR". ADR-14 P9 already requires a fresh binding for each run, and this change applies
that principle to the driver's own pane. It is not recorded as a candidate.

### Implementer tool slips

In its first pass, the implementer ran `sed -i`, `swift build`, `wc`, and `ls` through `cg_run`, outside its closed
tool list. None of these prompted, and the fix round made no such slip.

### Checks so far

- First implementer pass: `make fmt`, `make lint`, `make check`, and `make build` passed. `caffeinate -dimsu make
  test-package` passed: 7,348 tests, 49 skipped, 0 failures.
- UI run of the pre-review tree, 13:42 UTC: `make test-app-select UI_TESTS='CanvasUITests ExecPaneUITests
  ScriptRunUITests ScreenshotReviewUITests LauncherUITests MapViewerUITests ImageViewerUITests'`.
  - It was widened by `MapViewerUITests` and `ImageViewerUITests`. Every exec-driven applet now hears its run's
    own-pane grant end, so those classes reach the change.
  - Not run. The screen was locked from the first test: the frontmost app was `loginwindow`, every test failed to
    activate the app, and the runner then failed with "System authentication is running". No result counts for or
    against the code.
  - Crash folder: no report newer than the run's start.

### Review (first round)

The reviewer found seven issues, and all seven went to the implementer:

1. A cross-pane revoke ended the driver's own-pane state in every applet. This was a regression the revoke hunk
   introduced.
2. A revoke that leaves the run live marked the scene as being from an earlier run, and dropped staging silently.
3. Labels were deferred out of M1 against the user's vocabulary decision. The fix builds the plain inside label in M1
   and reverts the move to M3.
4. The `status` command and the zoom and arrow-key additions were not recorded.
5. The launcher moved the REPL off Cmd-8 and dropped a past-the-end assertion. The fix keeps the REPL on Cmd-8.
6. A doc comment was wrong.
7. Some lines had the wrong width.

`adr-impact` found no conflict. It flagged one uncovered decision: each exec run's own-pane grant is now per run, and
the host reports when it ends.

## M2: clicks back to the program

Commit: "Send canvas clicks to the program that owns the scene".

Clicks go to the scene's owner, and only to the owner. An exec driver gets a `click` event. A Janet script reads clicks
through `next-clicks`, which waits under ADR-11, with a cursor and `timeout-ms`. Clicks wait in a bounded queue, and
the reply reports how many were dropped. A press that moves 3 points or less is a click. A drag pans, and the wheel,
a pinch, and the arrow keys send nothing.

### Checks

- `make fmt`, `make lint`, `make check`: pass, rerun after the review fixes.
- `caffeinate -dimsu make test-package`: 7,368 tests, 49 skipped, 0 failures, on the tree before the review fixes.
  Those fixes changed comments, spec text, and the `next-clicks` summary string, so the package suite was not rerun.
- `proposals.py check`: no finding on UTERM-010.
- UI probe, 16:47 UTC: `make test-app-select UI_TESTS='CanvasUITests'`. The UI target compiled, including M2's two
  new click tests. The runner then failed with "System authentication is running", because the screen was still
  locked. `CanvasUITests` and `ExecPaneUITests` are recorded as not run.
- No reach check ran. The change obviously reaches wire formats: a new event, a new command, and an event-sink grant
  accessor in shared AppletKit. The full package suite already covers that, and no shared UI helper changed.

### Best guesses

- A revoke fails a waiting `next-clicks` with the revoke's error. That failure uses up the one-time revoke notice,
  and the click queue stays.
- With no cursor, or with cursor 0, a read starts at the oldest click kept since the owner's first commit.
- A `next-clicks` from a program that owns nothing is refused with `not-owned`.
- The queue holds 64 clicks, and a reply carries at most 64. The wait is 10 s by default and 30 s at most.
- Control-click sends nothing.
- A click that hits no shape is sent without a shape id.
- `replyNeedsNoReadGrant` is true.

### Review

- `adr-impact` found no conflicts.
- The reviewer found no correctness or security defect. It raised five comment and spec findings, all fixed. One was
  an As built line that claimed UI coverage which never ran.
- Notes folded in: the `next-clicks` summary now says to pass the cursor back, and the hub's backstop test says what it
  guards.

## M3: text measurement and self-sizing

Commit: "Measure canvas text and let shapes size themselves to their labels".

- `measure-text` answers a list of strings in one reply. Each answer gives width, height, baseline, line count, and the
  wrapped line texts.
- Lines, open paths, and connectors take a label placed at a fraction along the shape, with an offset and an optional
  background. A connector's label follows its bent route.
- Rectangles, circles, and ellipses can fit themselves to their label plus padding.
- `bounds` reads computed bounds while a shape is still staged.
- Labels, text shapes, measurement, fitting, hit tests, and drawing all share one Core Text layout, and that layout
  is cached under a cost limit.

### Checks

- `make fmt`, `make lint`, `make check`: pass.
- `caffeinate -dimsu make test-package`: 7,396 tests, 49 skipped, 0 failures, after the review fixes. The first pass
  had 7,395 tests and 0 failures.
- `proposals.py check`: no finding on UTERM-010.
- UI probe, 18:14 UTC: `make test-app-select UI_TESTS='CanvasUITests'`. The UI target compiled, including the new
  connector-label click test. The runner then failed with "System authentication is running". `CanvasUITests` is
  recorded as not run.

### Best guesses

- A fitted size is stored in the geometry. M5 must refit fitted shapes when a sidecar loads, as M3's As built notes.
- `fit` and a size field are mutually exclusive, and each misuse is refused by name.
- Fit uses the label's own lines, with no wrap.
- Along-shape labels:
  - Their fields are `fraction`, `offset`, `background`, and `padding`.
  - A positive offset sits to the left of the direction of travel.
- `measure-text`:
  - `font` is optional and defaults to the label font.
  - The reply carries `line-texts`. The first pass refused them for a reason the review proved false.
- `bounds` gives a separate `label` box for along-shape labels only.
- Changes to how M1 draws, each slight:
  - Text shapes now use the shared layout. They draw one line per line break, with the first baseline at the anchor.
  - Labels break on any line break.
  - Line height has a floor at the font's metrics.

### Review

- `adr-impact` found no conflicts.
- The reviewer found 7 findings and judged the wrap gap. All were fixed, except the request to run the UI test, which
  the locked screen blocks:
  - `line-texts` was added to the reply.
  - Text shapes moved onto the shared layout.
  - The unlogged best guess was logged.
  - A false As built claim was dropped.
  - The test-only wrap algorithm was retired, along with a test that compared the code with itself.
  - The cache got a cost limit.
- The implementer's stray placeholder file, `CanvasText.swift.new`, was removed by the coordinator before the commit.

## M4: export the scene as SVG

Commit: "Export a canvas scene as SVG, for the user and for programs".

The user exports from the palette and from the Canvas menu. The export streams into a temporary file beside the
target, then swaps the file in, so memory stays bounded and no byte cap applies. A program exports through
`export-svg`, which returns a handle. The program reads the file in chunks with `read-result`, which waits while the
file builds, then frees it with `discard-result`. When a build finishes, the owner's driver hears an
`export-finished` event.

A program's export is capped at 16 MiB, the result store's per-result cap, and each build reserves that bound from
the run budget before it starts. One generator writes both routes, so below the cap a program's export is
byte-for-byte the user's file.

What the file guarantees:
- Every program string is escaped, and the file holds no script, no `on*` attribute, no `href`, and no `style`.
- Its only ids are generated `clip-N` ids.
- Fonts end in a generic family.
- A translucent background is blended over the pane's surround color, in the file and in the pane's token flavor.

### Checks

- `make fmt`, `make lint`, `make check`: pass.
- `caffeinate -dimsu make test-package`: 7,437 tests, 49 skipped, 0 failures, after the review fixes. The first pass
  had 7,433 tests and 0 failures.
- `proposals.py check`: no finding on UTERM-010.
- UI, first run (20:16 UTC, before the fixes): `testExportAsSVGFromTheCanvasMenuWritesTheFile` failed.
  - Cause: a test bug. The shared planting helper waited for "1 shapes", but the view says "1 shape".
  - The palette test called the same helper, so the same fix covers it. The fix makes the wait stricter, not weaker.
- UI, after the fixes (20:56 UTC): `make test-app-select UI_TESTS='CanvasUITests CommandPaletteUITests'` passed, 32
  tests and 0 failures.
- Crash folder after both runs: no report newer than either run's start.
- I viewed the screenshots myself:
  - The connector-label capture shows two fitted "Node" circles joined by an arrowed connector, with the "edge" label
    on its background above the line.
  - The dark-appearance capture shows the token fills on Mocha.
- One check stays with the user: opening an export in a browser to compare it with the pane.
- No reach check ran. The change reaches persisted data, through a file write and the shared `AtomicFile`
  module, and it reaches wire formats, through new commands and an event. The full package suite covers both.
  `FileReplacementTests` passed.
- Scope widened past the plan in four places:
  - `AtomicFile/FileReplacement.swift`, which gained a streaming write. Its bytes write calls the streaming one.
  - `App/AppDelegate.swift` and `App/SavePanelTestHook.swift`, for a DEBUG-only save-panel hook.
  - The `driver.pl` fixture, which gained a `canvas-export` mode.
  - `UITests/CommandPaletteUITests.swift`.
  - The planting helpers moved into an `extension UnitermUITestCase` inside `CanvasUITests.swift`. This is not one of
    the shared helper files CLAUDE.md names, so it did not trigger a full UI run.

### Best guesses

- The user's export is uncapped and streams, and it asks for the file before it builds. Within the scene caps, a
  pathological scene could write a file of about 180 MB, at the user's request.
- A program's export:
  - It is capped at 16 MiB, and each build reserves the bound before it starts.
  - Only the live owner may export it.
  - `read-result` waits while the file builds.
- The handle store is owned by the applet, and a revoke frees the handles.
- Export is available on an empty scene and writes the background alone. Both routes behave the same, per ADR-15.
- A translucent background is blended over the surround, and tokens are judged by that blend. This slightly changes
  M1's token rule.
- The `export-finished` event is recorded as an addition, under ADR-11's completion-event rule.

### Review

`adr-impact` found no conflicts. It raised one ADR-15 advisory: the empty-scene rule differed between the user and
programs. That is fixed.

The reviewer raised four findings, and all are fixed:
- The user's 16 MiB cap narrowed the user's "export the whole scene" decision. The user's route now streams with no
  cap, so the user's decision holds and no override is needed.
- A translucent background made the file differ from the pane. Fixed by the blend, which also fixes the token flavor.
- Builds held memory outside the run budget. Fixed by reserving the bound.
- The UI tests had never run. They now pass.

The reviewer's notes were folded in: a self-comparing test half was dropped, and the cap's doc comment was split.

## UI runs once the screen unlocked

These runs happened during M4's review, while the tree held M4's uncommitted change on top of M1-M3.

- 20:16 UTC: `make test-app-select UI_TESTS='CanvasUITests'`. 9 tests ran and 8 passed:
  - M1's tests: launcher, pan and zoom, Clear Canvas and undo, screenshot, and appearance.
  - M2's tests: click and drag.
  - M3's test: the connector-label click.
  - The one failure was M4's new export test. Its setup never saw the drawing, and it went back to the M4 implementer.
- 20:18 UTC: `make test-app-select UI_TESTS='ExecPaneUITests ScriptRunUITests ScreenshotReviewUITests LauncherUITests
  MapViewerUITests ImageViewerUITests'`. 75 tests, 0 failures, in 10 minutes.
- Crash folder after both runs: no report newer than either run's start.

These runs pay off every UI class M1-M3 owed. The status lines below no longer carry "not run".

### Edits the run found but did not make

`proposals.py freeze` reports origin-`other` hunks in UTERM-003, UTERM-017, UTERM-042, UTERM-049, UTERM-058, and
UTERM-075. This run did not make them. They are left for the user.
