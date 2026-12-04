# UTERM-024 M1-M2: controller input channel

Fourth row of the `/work-queue next 6` run that began 2026-12-01. The run state and the plan's best guesses are in
[the first row's report](20261201-uterm-032-m1-m2-run-time-input-file.md). Every commit is in this repo, on
`agent/petunia`.

This row's base is "Mark UTERM-057 implemented and move its row to history".

## UTERM-024 M1: commands and the event read

Commit: "Let a controller declare palette commands and read their events".

A declared Janet file may now declare `:controller-commands`, a set of commands with optional keys. They show in the
palette, naming the controller, when the palette opens from a member pane's content. Choosing one records an event,
which the controller reads with `uniterm/read-command-events`, or with the `command-events`, `next-command`, and
`each-command` helpers. `CommandRegistry` stays fixed. Controller commands live in one store in `ScriptHost`, keyed by
run. Keys are parsed, stored, and approved here. M2 delivers them.

### Checks

- `make fmt-check`, `make lint`, `make check`, and `proposals.py check` pass.
- `make fuzz` passed twice during the milestone, at 350 to 370 s each, with new command seeds in the declaration and
  policy fuzzers. After the review fixes, `make fuzz` passed again in 384 s.
- The first full `make test-package` ran 4865 tests with one failure the change caused. `ControllerDescriptorTests`
  lists every kind, and it lacked the new one. After the review fixes, the full `caffeinate -dimsu make test-package`
  passed: 4868 tests, 10 skipped, 0 failures, 741 s.
- Unowned: an earlier full run that same round exited 2 inside
  `TerminalPaletteSyncTests.testAppearanceSettingDrivesTheEngine`, with no failure message. It came right after a UI run
  released the screen. The class passed alone, and the whole suite passed when rerun. The cause is not diagnosed. A
  passing rerun proves nothing. `spec/flaky-tests.md` has no entry for it, and the run logs one.
- The full `caffeinate -dimsu make test-app` passed on the tree before the review fixes: 289 tests in 1903 s.
- At 22:43 UTC, after the fixes, `make test-app-select` on the palette, shortcut, consent, pane-control, and run classes
  could not start: "Timed out while enabling automation mode". Nobody was at the screen. That scoped run is owed.

### Best guesses from the implementer

These are in the Decision Log and in As built.

1. Bounds:
   - 32 commands per declaration, 8 keys on one command, and 64 keys in all.
   - A name of at most 64 bytes, and a title of at most 80 bytes with no control character.
   - A key spelling of at most 48 bytes.
   - A wait of at most 30000 ms, and 64 events per reply.
2. An empty command list is refused. So is a name used twice, and a key bound twice even under two spellings.
3. Key spelling:
   - Modifiers come in the order `cmd`, `ctrl`, `opt`, `shift`.
   - The reader also takes `command`, `control`, `option`, and `alt`, and a capital letter as Shift.
   - Keys that cannot sit in a keyword use named tokens.
4. The raw read reply also carries `:commands`, the declared names, so `each-command` can refuse an undeclared
   handler. The timeout is in milliseconds.
5. `each-command` stops on a name, a list of names, or a predicate. A handler that returns `:stop` also stops it.
6. A cursor holds the run's epoch in its high bits, so a cursor from before the run is told apart from one past the
   newest.
7. An event's `:pane` is the pane identity string a script already holds. `:input` is `palette` now, and the key's
   canonical spelling in M2.
8. Approved keys fold into one stored approval, up to the 64-key bound, and the newly approved set replaces it past
   that. The settled text said "replaces the narrower approval". That decision was the run's, not the user's, so the
   run amended it.
9. Allow Once also gives the run its command power. Direct socket clients cannot declare commands.
10. Controller rows have their own palette kind. They sort with uniterm's commands that have no recent use.
11. UTERM-076 `:menu-bar`: one `CommandDeclarers` list feeds the power check and the declared names, and a stand-in
    kind proves it. The end-to-end clause is confirmed when UTERM-076 lands.

### Review findings

- Fixed, confirmed by a failing test: folding approvals could store 80 keys, which the reader refuses. The policy that
  held them then became unreadable. The fold now stops at 64 and replaces past it. A check of the reader showed one
  over-bound entry costs only its own policy, not the whole store, per ADR-18.
- Fixed, confirmed: an interrupted `read-command-events` held its in-flight slot until the host answered, up to 30 s.
  Eight Ctrl-Cs would block the connection. The helper now sends a cancel, flag 2 on the read's call code, on each
  interrupt, as `waitForm` does. A host test runs 12 cancelled reads and then a normal one. It pins the fix, not the
  original failure.
- `adr-impact` found no conflict. It noted that M2's key route must respect ADR-04's "Window keys reach uniterm in
  every applet" and "A user's own remap … wins over every default key". That note went into M2's brief.

## UTERM-024 M2: keys

Commit: "Deliver a controller's keys from the text viewer's Markdown page".

A new `ControllerKeyBody` protocol in AppletKit lets a body opt in to controller keys. The Markdown page adopts it, and
the PDF and text bodies do not. `MainWindow` decides each key once, at whichever of `performKeyEquivalent` and
`sendEvent` sees it first. The order is uniterm's items, then the user's remaps, then the applet's items, disabled ones
included, then the controller. A key never reaches the controller from text-taking content, a sheet, or the palette. A
losing controller key is reported once per key per run. While keys are live, the badge lists the commands, with the
"Controller" kind word, and its accessibility value says so. The text viewer parks the keyboard in its body host
while a body it held is hidden, so focus never falls to a neighbor pane.

### Checks

- `make fmt-check`, `make lint`, `make check`, and `proposals.py check` pass.
- The full `caffeinate -dimsu make test-package` passed before the review fixes: 4891 tests, 0 failures, 743 s.
- After the review fixes, the full package run had 1 failure:
  `BrowserInspectorTests.DebuggerTests.testAWorkerThatPausesInALoopIsResumedAndLeaksNoCallback`. It is unowned and
  logged in `spec/flaky-tests.md`.
- After the UI test fixes, the coordinator ran `make test-package-select` on ControllerKeyRouteTests,
  TextViewerKeyTests, ControllerCommandPaletteTests, and CommandMenuTests, and they passed. That run checked
  `MainWindow.swift` after the implementer removed temporary debug logging.
- The full `caffeinate -dimsu make test-app` ran on the tree with the review fixes and failed 3 tests. All three were
  the new `ShortcutOwnershipUITests` cases, and every other test passed. That includes
  `TextViewerUITests.testAControllersKeysReachItFromTheMarkdownPage` and the scoped classes owed from M1.
- The three failures had one cause. Each test clicked the `text-viewer-markdown` element, whose click point lands on
  the pane's gutter. Keyboard focus stayed in the member terminal. The tests now click the middle of the viewer pane.
  `make test-app-select` then passed the whole `ShortcutOwnershipUITests` class and the TextViewer key test.
- The UI test bundle builds.
- The implementer's debug logging left `/tmp/ut-keys.log` outside the repo. The sandbox would not let it delete the
  file.

### Best guesses from the implementer

These are in the Decision Log.

1. The key indicator shows on one pane, the one whose opted-in content holds the keyboard.
2. A drop is told once per key per run, on the first losing press.
3. Nothing is checked at declaration. The "Registry mechanism" bullet's early warning was amended away, and a remap
   that appears later is told at the first losing press. That decision was the run's, not the user's.
4. A held key records one event per repeat.
5. The sidebar lists palette rows but takes no keys.
6. After a program swaps a PDF for Markdown, a letter typed into a PDF form field reaches the controller. The docs say
   so plainly.
7. The badge lists 8 commands. A command with no key shows "palette only".
8. A key that no menu item holds, such as Cmd-`, can go to a controller. A controller that binds Tab keeps focus from
   leaving the page.
9. Focus parking also hands the keyboard to a PDF or text body that replaces Markdown. Before, it was lost.

### Review findings

- Fixed, traced: the body host always accepted first responder. A click on a message body took the keyboard and kept
  the next Markdown page from taking it back. The host now accepts focus only while it is parking, and a parked key
  no longer beeps. The new test pins the gate, not the click path. The beep fix is untested.
- Fixed: three stale comments. One named a proposal in code.
- Fixed: two route tests were added, one for a second losing press posting no message and one for an attached sheet.
  The remap stand-in is now restored with a `defer`.
- `adr-impact` found no conflict. It raised one ADVISORY against ADR-14 P15: a controller that binds Tab keeps focus in
  the page. That is bounded, because uniterm's keys, the user's remaps, and the applet's keys win, the badge shows the
  keys, and Revoke ends it. It also noted that ADR-04's Context still says "keys have two owners". The user chose no
  ADR for the third owner.
- `adr-impact` named two possible ADR candidates: the opt-in rule for controller keys, and keyboard parking. Neither
  was recorded. The user already declined an ADR for the key-owner rule, and parking is local to the text viewer.

UTERM-030 M1's check "The Markdown body delivers controller keys" is met here. The UTERM-030 row repoints it.

## Row review: UTERM-024 M1-M2

The holistic review found no correctness or security defects. It confirmed several points across the two milestones:

- One live-owner predicate serves the palette, the key route, and the badge.
- One event shape serves palette and key input.
- Key-subset coverage matches what is delivered.
- Every cleanup path clears the drop-report set.
- The UTERM-076 seam is intact.

`adr-impact` found no conflict across the range. Its two ADVISORY notes are the Tab bound and ADR-04's stale "two owners" Context.

Fixed, in "Bring UTERM-024's text in line with what it built":

- The event bullet said "the node ID". It now says the pane identity a script holds.
- The M2 check said "reported once per run". It now says once for each key in a run.
- The key-spelling bullet took its missing "Amended" marker.
- `CommandDeclarers.declaredNames` had no caller and is gone. `adding` stays as the documented seam for UTERM-076, and the stand-in test now goes through the power check and `declaredCommands`.
- The Decision Log now states the Tab bound against ADR-14 P15. uniterm's keys, remaps, and the applet's keys win, a click moves focus out, the badge shows the keys, and Revoke ends the run.

Carried to the next rows, not acted on here:

- The new UI helpers `startScript` and `keyControllerSource` take no script arguments and no `input-file` permission. UTERM-030 and UTERM-025 will extend them.
- Five older UI test classes carry their own copy of the shell-run pattern.
- When UTERM-076 lands, `CommandEvent.pane` must become optional for a `:menu-bar` event.

Checks: `make fmt-check lint check` and `proposals.py check` pass. ScriptCommandEventTests and ControllerCommandsTests pass, 26 tests.
