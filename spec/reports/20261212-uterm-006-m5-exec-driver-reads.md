# Work-queue run: UTERM-006 M5, exec driver reads

First row of the `/work-queue next 3` run started 2026-12-12. This report carries the run state.

## Run state

Run base: the snip commit on `develop` at the start of the run, after "Show the open panel at once when the user picks
an empty viewer". Every row runs serially in the main checkout. No row branches or worktrees.

| Row | Milestone | Status |
|---|---|---|
| UTERM-006 M5 | M5 | DONE |
| UTERM-018 M3-M5 | M3 | QUEUED |
| UTERM-018 M3-M5 | M4 | QUEUED |
| UTERM-018 M3-M5 | M5 | QUEUED |
| UTERM-049 M1-M3 | M1 | QUEUED |
| UTERM-049 M1-M3 | M2 | QUEUED |
| UTERM-049 M1-M3 | M3 | QUEUED |

Held: UTERM-060 M5 and UTERM-060 M7. `make ci-waiting-evidence` reported WAITING for both. It listed 37 CI jobs whose
logs GitHub would not serve. Those logs were not read, so the hold rests on the readable jobs only.

UTERM-049 M1-M3 waits on UTERM-018 M5, which this run builds first.

No pins. The run was started by the user directly.

## Check scope

The project's CLAUDE.md "Test Scope" rule applies. Each milestone runs `make fmt`, `make lint`, `make check`, and the
full `make test-package`, plus the UI classes that test the changed behavior. The package suite is full because the
project has no suite map. This row's UI classes: `ExecPaneUITests` and `ImageViewerUITests`.

## Best guesses from the plan

- "One error" for a path outside the scope. UTERM-065 gives a missing grant and an ended grant their own errors. Only
  failures inside a grant share one error. M5's check is amended to say so. If wrong, the two grant errors fold into
  the shared one.
- "Stops its queued reads" includes a folder load that is already running. If wrong, only waiting handles end, as
  UTERM-065 built.
- The symlink check covers a folder the driver showed. A folder the user opened is redacted for the driver, as M4's
  best guess 6 settled for controllers.

## M5: exec driver reads

Commit: "Stop an exec driver's image loads when its read grant ends".

Most of M5 was already built by UTERM-065, UTERM-062 M4, and UTERM-063 M2. This milestone proves it for a real image
pane, and closes one gap. A load an exec driver started kept reading through the driver's scope after its grant ended.
Now each load a driver's command starts is watched until it settles. That is a `show` through its first image and its
listing, and an `open` through its load. When the grant ends first, the listing stops where it is, an image not yet
decoded does not load, a waiting prefetch is dropped, and the handle fails as `unreadable`. The pane keeps what it
already shows, and tells the user. What the user does in that pane afterward is the user's own.

The watch is shared dispatch code, `ReadGrantWatch` in AppletKit. Dispatch gives one only to a command whose grant can
end during the run, which today means a driver's. A controller's commands carry none.

### Checks

- `make fmt`, `make lint`, `make check`, and the UI test build: pass, after the last edits.
- `caffeinate -dimsu make test-package`, the full suite: pass, 7,091 tests, 0 failures, 47 skipped, about 17 minutes.
  It ran three times in all, once per round of edits.
- `make test-app-select UI_TESTS='ExecPaneUITests ImageViewerUITests'`: pass, 32 tests, 290 seconds. The first run
  failed one test, the new `testADriverAsksToReadAFolderTheUserAllowsAndItStepsAnImagePane`. Its assertion looked for
  rows that start with `settled: `, and every history row starts with its level and source. The app was right. The test
  now matches the needle and `): settled: ` on one row. No wait, retry, or assertion was loosened.
- The coordinator viewed the new test's `driver-image-pane` screenshot. It shows the second image, "2 of 2", and
  "Driver perl is running."
- Crash folder after each UI run: no report newer than either run's start. The `xctest`, `ImageDecoderHelper`,
  `DocumentDecoderHelper`, and `ListConverterHelper` reports there are dated during the package runs, before the UI
  runs began.

Scope: the plan's list. The changed files went past the predicted paths in four places, all inside the package:
`AppletKit/AppletCommandHandling.swift` and the new `AppletKit/ReadGrantWatch.swift` for the watch, `Package.swift` so
a window test can decode with the real helper, and `Tests/AppletFixtures/PathsFixture.swift` for the watch's unit
test. The full package suite already covers them, so nothing widened. No reach check ran. The change reaches an access
boundary, which would take the full suite. The package suite ran in full, and the project's Test Scope rule keeps the
UI run to the classes that test the change.

### Tests

- New regression tests, each seen failing with the watch turned off: a folder `show` stopped in its scan, a file `show`
  stopped in its decode, the listing of a folder a driver showed, the first image of such a folder, and a driver's
  `open`. The untouched tree was not used for this, since the agent could not stash. A nil watch takes the same path as
  the code before the fix.
- A unit test of the watch through the dispatcher: a controller's command carries none, the handler runs once, a
  handler added after the end never runs, and ended watches are pruned.
- Two window tests with a real driver process and a real image pane. They pin behavior already built: a command with no
  `tab-id` is refused, `show` and steps settle with path, index, count, and partial, a symlinked member outside the
  scope is never reached, and a pane whose source is outside the scope tells the driver nothing.

### Review findings

- Reviewer, and `adr-impact` as a plausible conflict with ADR-14 P11: after the grant ended, a folder the driver showed
  kept decoding, listing, and prefetching, and a driver's `open` was never watched. Traced, confirmed, and fixed as
  above. The plan's guess was that a running load stops, so stopping only up to the commit was a shortcut.
- Reviewer: `**Updated:**` was stale. Fixed.
- Reviewer: two comments repeated a doc comment beside them. Deleted.
- Reviewer note: the watch had no unit test. Added.
- Reviewer: the edited "Control levels" decision has no `**Decided by:**` line. Left for the user. The implementer's
  edit adding `user, 2026-11-17` was denied by the permission check, so the run did not make it.
- Reviewer notes left as they are: `testAWaitBuiltUnderAGrantFailsWhenTheGrantEnds` now also exercises the watch, and
  the dispatcher's own tests still own the reply contract. One window test overlaps two applet tests, and adds the real
  wiring. The UI test copies the history polling loop that three other tests in the file use.
- `adr-impact`: consistent with ADR-05, ADR-09, ADR-11, ADR-13, and ADR-16. Advisory on ADR-15, which is proposed: no
  clash.

### Best guesses

- "One error". A driver with no grant, or an ended grant, gets UTERM-065's own errors. Failures inside a grant share
  one. M5's check was amended to say so.
- "Stops its queued reads" covers every load a driver's command started, until it settles. A step a driver already sent
  still finishes, since it moved the selection when it was sent. A read already running off the main thread may
  finish, and nothing it finds reaches the pane. If wrong, the boundary moves, and the tests name where.
- The symlink check covers a folder the driver showed.
- The implementer corrected the "Control levels" Commands bullet, which still said a driver holds no path-reading
  power. It logged this as a correction of fact from UTERM-065.

### Bugs found

None.

### ADR candidates

One was weighed and not recorded: work an applet starts for a program under a read grant stops when the grant ends.
ADR-14 P11 already states the rule, and this change applies it.

### Edits the run found and did not make

`proposals.py freeze` reports hunks with origin `other` in three implemented proposals. Another session made them. The
run left them alone.

- UTERM-003: the REPL loop amendment of 2026-12-07 and its Decision Log entry.
- UTERM-017: the refused-drop banner amendment of 2026-12-06 and its Decision Log entry.
- UTERM-042: the two-line menu item amendment of 2026-12-06 and its Decision Log entry.

`proposals.py check` also reports Pending override findings on UTERM-048, UTERM-052, and UTERM-053, which predate the
run.

### Left to the user

- The `**Decided by:**` line on "Control levels".

## Row review

Commit: "Stop only the driver's own load when its read grant ends".

The row review was the first independent read of the fix round above. It found three bugs in the grant-end stop. Each
was traced, confirmed, and fixed, with a regression test seen failing on the committed code first.

### Findings

- Reviewer, confirmed: a driver's `open` of a folder sat on "Opening…" forever when the grant ended before the first
  image listed. Its handle never answered. Fixed. While the driven first image has neither shown nor failed, the
  grant's end takes the grant-ended path. The tab says why, and the handle fails as `unreadable`.
- Reviewer, confirmed: while a driver-shown folder still listed, the grant's end also stopped a user's step, a
  controller's `next`, and a user's Reload. It replaced the shown image with the grant-ended message. Fixed in code.
  The watch now tracks only the driven first image and the driven scan. A later step by anyone and a Reload are left
  alone, and the shown image is never replaced. Only a prefetch that no step rides is dropped.
- Reviewer, confirmed: a stopped listing stayed incomplete with no scan behind it. A sort the user picked never
  applied, the slideshow never wrapped, and the count kept its "+". Fixed by a best guess, below.
- Reviewer: the As built block said the handle fails "in each case". Fixed. It fails only before the first image
  shows.
- Reviewer note, confirmed by trace: a redundant arm in the tab's failure handling could swallow a real failure.
  Removed. The dropped source is now cleared only when its own answer arrives. The implementer chose that over
  clearing it on each new image, since an early clear lets the dropped decode's late failure land on a later load.
- Reviewer notes: one test released its gate with no `defer`, and the UI test's doc claimed more than it asserts. Both
  fixed.
- Reviewer notes recorded, not fixed: a late decoder-ended answer for a dropped decode can replace the grant-ended
  message, as for any step during a slow decode. After a stop, a prefetch can start again when the user shows the tab
  or moves the viewport, which is the user's own use of the pane.
- `adr-impact`: no conflict. The ADR-14 P11 concern is resolved for a committed folder show and for a driver's `open`.
  Advisory items: a step already moving still finishes, a read already running off the main thread may finish with
  its answer dropped, and the user's later steps reuse the source the driver's show opened. Consistent with ADR-05,
  ADR-09, ADR-11, ADR-13, and ADR-16. Advisory on ADR-15, which is proposed: no clash.
- The reviewer's freeze check was refused by the permission check. The coordinator had run it at the milestone.

### Best guesses

- A listing the grant's end stops ends with what it has, as the existing failed-scan path does. Sort, slideshow wrap,
  and the count then work. A "Folder not fully listed" segment in the status bar marks it, and a Reload clears it. This
  replaces the earlier "stays partial" wording. One effect: replies and `shown` events report `partial: false` for the
  cut-short count. If wrong, the listing needs a stopped state of its own.
- A waiting prefetch that no step rides counts as the driver's work and is dropped.

### Bugs found

Both were in the committed fix round, and are fixed in the row-review commit.

- A step riding a promoted prefetch was stranded with its name still loading when the grant ended.
- The dropped source was cleared at the next load, so the dropped decode's late failure could fail that load. No test
  forces that order.

### Checks

- `make fmt`, `make lint`, `make check`, and the UI test build: pass.
- `caffeinate -dimsu make test-package`: pass twice, 7,096 tests, 0 failures, about 17 minutes each.
- `make test-app-select UI_TESTS='ExecPaneUITests ImageViewerUITests'`: pass, 32 tests, 290 seconds.
- Crash folder: no report newer than the UI run's start, in the folder or in `Retired`.
- Six regression tests, each seen failing on the committed code. One hands the failure to the tab directly, so it pins
  the fix and does not reproduce the real sequence.

### Left open

- A driver's own `next` that is moving when the grant ends still finishes, by the Decision Log. When it shows, the
  viewer prefetches the next file through the folder the driver opened, with no act of the user. That is a read after
  the grant ended. Stopping it needs a design call: watch the step under the command's grant, or hold prefetch after a
  stop until the user acts. The run did not make it.
