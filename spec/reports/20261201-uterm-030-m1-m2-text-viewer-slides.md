# UTERM-030 M1-M2: text viewer slides

Fifth row of the `/work-queue next 6` run that began 2026-12-01. The run state and the plan's best guesses are in
[the first row's report](20261201-uterm-032-m1-m2-run-time-input-file.md). Every commit is in this repo, on
`agent/petunia`.

This row's base is "Mark UTERM-024 implemented and move its row to history".

## UTERM-030 M1: slide style

Commit: "Lay out a controller's Markdown as a slide that fits the pane".

`show-markdown` takes an optional `style` argument whose only value is `slide`. A slide stylesheet and a fit loop run
in the viewer's isolated content world.

- The base size is the smaller of 4% of the pane's width and 6.5% of its height, capped at 120px.
- A slide too long for the pane shrinks toward a floor. The floor is 40% of the base size, never below 15px.
- A wide code line or table counts as overflow.
- At the floor, a cue shows that the content continues.

The style rides in the undo-only part, never in the saved layout. `scroll` and `find` on a slide are refused, and no
reply carries a landing anchor.

### Checks

- `make fmt-check`, `make lint`, `make check`, and `proposals.py check` pass.
- `SlideStyleTests` has 20 tests. The implementer mutation-checked them: removing the overflow measure and the
  scroll and find refusal failed 7 tests. After the review fixes, the coordinator ran the class 3 times in a row, and
  it passed each time.
- The full `caffeinate -dimsu make test-package` ran 4914 tests in 734 s and had 1 failure. It was
  `BrowserInspectorTests.DebuggerTests.testAPagesOwnDebuggerStatementNeverPausesItWhileAControllerDebugs`, the logged
  unowned inspector flake.
- The full `caffeinate -dimsu make test-app` passed in 1890 s on the tree before the review fixes. After the fixes,
  the three slide UI tests passed in `make test-app-select`.
- Screenshots were viewed. The long slide shows the down cue at the foot. The short slide shows large type with no
  column cap. Its type does not grow to fill the pane's height, which follows the settled rule of "smaller of a width
  fraction and a height fraction". The user may want to judge that look.

### Best guesses from the implementer

These are in the Decision Log.

1. The wire names are `style` and `slide`.
2. The size constants are 4% of the width or 6.5% of the height, capped at 120px, with a floor of 40% and never
   below 15px.
3. `scroll` and `find` on a slide answer `refused`.
4. The undo-only part gains an optional `slide` field, absent for a document.
5. A slide's saved anchor is skipped when the page's process ends.
6. The page root always shows scroll bars. The cue is a fade plus a down mark at the foot.
7. Fits coalesce on a 0 ms timer.
8. The check "The Markdown body delivers controller keys" now points to UTERM-024 M2, which built it.

### Review findings

- Fixed: when the page reported no fit, `needFit()` skipped the test, so a broken fit loop would have read green. It
  now fails.
- Fixed: the keys test passed for any Markdown page. It now puts a slide-styled page in a window and proves the key
  route's walk ends at the page. A standby slide page gives no key.
- Fixed: the UI fill test is now a screenshot test, renamed `testASlideReachesTheViewerPane`. The package test owns
  the fill.
- Fixed while rerunning: `testADragOfManySizesSettlesOnTheLastOne` failed once. It waited on the page width, not on a
  fit at the last size. It now waits on the fit's own recorded width.
- `adr-impact` found no conflicts. Its ADVISORY on the proposed ADR-18 is that an older build would read a slide's
  undo part as a document. The undo part lives within one launch, so the clash is unlikely.

## UTERM-030 M2: slide images

Commit: "Load a slide's images from the run's granted folder".

A slide may name a `base-folder` inside the run's granted input folder. A new `grantedFolder` schema type lets
dispatch hand the viewer an `ImageFolderGrant` that can only read images. It checks the run's liveness before each
read and again before it serves. Reads go through a new entry into UTERM-015's folder-confined `ScopedOpen` walk:

- The walk starts at the grant's canonical folder.
- `..` and links never leave the grant.
- The protected check runs before any lookup.

WebKit's sandboxed content process decodes the images. A failed image renders exactly like a missing one.

### Checks

- `make fmt-check`, `make lint`, `make check`, and `proposals.py check` pass. `proposals.py freeze` shows nothing from
  this work.
- The full `caffeinate -dimsu make test-package` passed before the review fixes, with 4950 tests in 732 s, and after
  them, in 792 s.
- The implementer mutation-checked these tests:
  - Removing eager loading, the alt-text cleanup, or the grant's second liveness check fails its test.
  - Strong captures in the window's authority closure fail the deinit test.
  - Removing `O_NOFOLLOW` fails the swap test.
  - Removing the read limits fails both bound tests.
- The full `caffeinate -dimsu make test-app` ran on the tree before the review fixes. It had 1 failure:
  `ControllerConsentUITests.testAnUnsafeReviewOffersThreeChoicesAndNoTrust`, where the Window menu never opened. This
  is a logged flake. After the fixes, `ControllerConsentUITests` passed 11 of 11, and the two slide-image UI tests
  passed.
- Screenshot viewed. The image from the granted folder shows. The image outside the grant shows its alt text.

### Best guesses from the implementer

These are in the Decision Log.

1. The wire name is `base-folder`, with a new `grantedFolder` schema type. The authority object is named
   `ImageFolderGrant`, because "capability" already means a build feature. As built records the mapping.
2. Refusal codes:
   - no input folder, a folder outside the grant, and a protected base folder are `refused`;
   - a path that is not plain is `bad-argument`;
   - a base folder without `style: slide` is `bad-argument`, because the argument would otherwise be silently
     ignored. That refusal is a new check, tagged `addition`.
3. A protected place below a valid base folder shows alt text.
4. The image height bound is `calc(var(--um-slide-scale,1) * 70vh)`.
5. Read bounds: at most 4 concurrent image reads per slide, and at most 64 MiB served per slide. Images past the
   budget show as missing.
6. UTERM-004 is frozen, so it took a supersession marker on its M3 check and a Decision Log entry, not a new section.

### Awaiting the user's ruling

A controller that holds both `pane-capture` and pane control can show any image file inside the granted folder in a
slide, then capture the pane. It reads those images' contents without declaring a path read. That combines two powers
the user approved. Narrowing image reads to the base folder was weighed and not built. The Decision Log entry is
marked for the user's ruling.

### Review findings

- Fixed, traced: the root open followed a grant folder swapped for a link between the `realpath` check and the open.
  `F_GETPATH` stopped any read, but the walk probed outside. The root now opens with `O_NOFOLLOW`. A test swaps the
  folder in that window and fails without the fix.
- Fixed, traced: eager loading removed WebKit's lazy-load throttle, so a slide could start hundreds of reads of up to
  16 MiB each. The read cap and the byte budget above bound it.
- Fixed: the stated reason for the base-folder-needs-slide refusal was wrong.
- Fixed: a doc clause described something an input-folder grant cannot do.
- Fixed: the real-viewer window test now says why it cannot be cheaper.
- Fixed in the milestone: a retain cycle through the window's authority closure would have leaked a closed pane's
  applet while a slide grant was held. A deinit test covers it.
- `adr-impact` found no conflict. One optional note: ADR-10 covers only helpers uniterm starts, and image decoding
  here is WebKit's content process.

### Observed, checked, not a bug

The screenshots show "Pending request: … waits for review" in the status bar after the review was answered. A trace
found this is by design. UTERM-004 ties the status line to a request's arrival, and the pending-permissions slot to
"while any request waits". UTERM-001 clears info lines 5 s after the queue empties. A screenshot taken within 5 s of
approval shows the line. Changing it would take a UTERM-004 or UTERM-017 amendment.

## Row review: UTERM-030 M1-M2

The holistic review found no blocking findings. It traced the fit loop against late image loads and the scaled image
bound. It also traced how the grant travels through undo, restore, Reload, process end, and the aside commit, and
found the retain-loop fix intact. `adr-impact` found no conflict across the range.

Fixed, in "Say what a pane capture shows of slide images, and log an ADR candidate":

- `docs/scripting.md` now says that a script that also holds `pane-capture` can capture an image it showed.
- An ADR candidate is recorded as Undecided in UTERM-030's Decision Log. It reads: "an applet receives a run's held
  authority only as a scoped grant the dispatcher hands it, never as a path the caller names". It cuts across the
  system, because later applets are bound by it. ADR-14 P8 and P15 state the powers, not how authority reaches an
  applet.

Not acted on: reads queued under an old slide's budget still run after a new slide replaces it. Their results are
dropped, and they stay bounded at 4 at a time.

Checks: `make fmt-check lint check` and `proposals.py check` pass.
