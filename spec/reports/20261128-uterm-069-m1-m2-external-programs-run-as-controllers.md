# UTERM-069 M1-M2: external programs run as controllers

Started 2026-11-28, as the sixth row of a `/work-queue next 8` run. The run's state is in
[the UTERM-023 M1 report](20261128-uterm-023-m1-the-command-starts-clean.md). Every commit is in this repo, on
`agent/petunia`.

The row depends on UTERM-063 M2 and UTERM-067 M2, which were already DONE, and on UTERM-054 M4, which this run
finished. Its base is "Move UTERM-018 M1-M2's finished row to history".

## Best guesses from the plan

- In M1, an external program waits in the existing review or is refused. M2 builds its approval on the controller
  sheet, and the two land back to back.
- A run rooted in a tab that a program owns takes that owner's source kind, per ADR-14 P2 and UTERM-054's tab owners.
- M1's check that "capture calls are each tested for every kind" needs a ScriptWire capture call, which only UTERM-054
  M5 builds. M1 tests capture scope at the applet with UTERM-054 M4's `CaptureCaller` and `TabScoping`. The ScriptWire
  half moves by amendment to UTERM-054 M5.
- UTERM-064 M1 later sets the alias naming convention for the own-window target form that M1 adds.

## UTERM-069 M1

### What was built

- A script's caller now has a source. It is a tab, holding window, pane, and session root, or external, holding a
  window once it has one. Pane sources stay with the exec checks. A REPL is a tab source.
- The external source is a record the host owns: its window and an ended flag. Its reach is only what it opened.
  Give Group is never offered to it.
- Its first pane uses outside-open placement, the anchor `uniterm open` uses. It lands beside the focused pane of the
  last key window, or in a new window shown without being made key, and nothing activates uniterm. After a sheet
  wait, authority is checked again before anything opens. A second first open during the wait is refused by name.
  Later opens land beside the program's own panes, in a group with no source, so the user's pane is never claimed.
- Closing the program's window ends the source. Calls that need a window before the first pane are refused by name.
- A new own-window target, wire tag 2, written `{:own-window true}` in Janet. It is refused by name for a tab source and
  for every call but open-pane. Wire versions stay at 0.
- A run rooted in a tab or pane an external program owns is external too.
- The origin is recorded at bind time and shown on the badge as "Started: …". No authority check reads it.
- Capture scope is tested at the applet for each source kind. The ScriptWire half moved to UTERM-054 M5.

### Amendments

- M1's capture check now tests at the applet. UTERM-054 M5 gained the ScriptWire capture check per source kind.
- The checks "makes no effect before approved" and "a link break asks again" now say M1 uses the existing review, and
  M2's sheet completes them.
- The rationale of "What an external program's window is" now says the window is placement and never reach, so ADR-14
  P2 holds. No user-decided text was reworded.

### Implementer best guesses

- In M1 an external program acts only after an existing-sheet controller run with no tab. Every other unbound
  program waits in Pending Requests, and Grant Access stays until M2.
- The external record holds no list of opened panes, so it cannot drift from the tree.
- A pane's group owner counts as ownership, which covers a pane opened with remote control off.
- A closed session whose program still runs becomes external and asks again.
- The own-window form is named `ownWindow` in Swift and `{:own-window true}` in Janet. UTERM-064 sets the alias
  naming.

### Review

- Reviewer:
  - CONFIRMED, fixed: authority was not checked again after the first pane's sheet wait, so a program revoked during
    the wait could still open a window. Two concurrent first opens could also land in two windows. Both are fixed, and
    both new tests failed on the code with the fix reverted.
  - PLAUSIBLE, fixed: the "not made key while inactive" test could not fail on a regression. It now asserts on a seam.
  - Fixed: a doubled marker, two unamended checks, an overclaiming test name, and missing unit tests for
    sourceless groups.
  - PLAUSIBLE, fixed but untested: a refused first pane could leave a window with an unowned pane. The window now
    closes. The failure could not be built in a test.
- adr-impact: PLAUSIBLE ADR-14 P2 tension. The first pane can land in a window the user opened. Resolved by the
  placement-not-reach rationale above. Consistent with ADR-13, ADR-15, and ADR-16. An ADR candidate was noted: the
  source kind alone decides authority and reach, and origin never grants anything. UTERM-069's log had already declined
  an ADR for it, so it is not raised.

### Checks

- `make fmt-check lint check test-ci build` and UI `build-for-testing`: pass.
- Touched package classes, including the new ExternalSourceTests, ExternalSourceWindowTests, and PaneGroupTests: pass.
- `make test-app-select UI_TESTS='ControllerRunUITests PaneControlUITests'`: pass, before the review fixes.

### Left to the user

- In the real app: an external program's first pane lands beside the focus, or in a background window without
  activating uniterm, and the badge shows "Started: …".
- `caffeinate -dimsu make test-package`: 3766 tests, 10 skipped, 0 failures, in 352 s, after the review fixes.

## UTERM-069 M2

### What was built

- A direct client declares with a new helper message, tag 17, at version 0. It carries the same JSON as a script
  file's declaration. Its calls wait until the user answers, and a denial refuses each one.
- An external program is approved on the controller sheet. The sheet shows its path, process, origin line, and, for a
  direct client, its claimed arguments, quoted and bounded. There is no place picker, and the sheet says the first open
  may make a new window.
- External coverage is a list of scopes in the approval's entry, under one new `external` member that is written only
  when it is not empty. The policy file stays at format 3. A tab trust adds to the list only when its sheet said so.
- A direct client is never trusted per version. Its Deny and per-call denials are keyed by its code and declared name.
- Process arguments are read with `KERN_PROCARGS2`.
- Grant Access, its pane picker, and the panel's grant rows are gone. A program in no tab that no one approved is
  refused with text that says why.
- A question-only `uniterm ask` from outside any tab goes through the external sheet, with Allow Once and Allow for
  This Run. Its first form opens as the program's first pane, with the same placement and recheck as a first open-pane.
- Strict mode's setting reads "Scripts and programs". Its stored key is unchanged.
- UTERM-004 carries "Superseded in part by UTERM-069" markers. UTERM-054's source-tab decision was amended in place,
  since it is not implemented.

### Implementer best guesses

- An empty declaration is admitted with no sheet. It holds no power.
- A direct client in a tab that declares is reviewed as a tab source, with no trust choice. One that sends a plain
  begin is admitted as before.
- A direct client with no readable signature is keyed by its path.
- A native controller entry whose link breaks is refused with text that says to run it again, since it has no kept
  artifact to ask from.
- The Questions pane of an external program's first form is a routed pane, as every form's is. The program's window
  record ties it to the program, not a group owner.

### Coordinator best guesses

- The first build refused a question-only session from outside a tab. M1's check says `uniterm ask` from outside
  uniterm behaves as before, and Grant Access's removal makes such a program external. So it now gets an approval path.
- The rule "A form never opens a pane by itself" is the review's own decision, not the user's. It is amended so an
  approved question session's first form opens as its first pane. Without that, the approved form could never show.

### Review

- Reviewer:
  - CONFIRMED, fixed: a declared file never got external coverage, because its lookup did not pass the run's source.
    The regression test failed on the old code.
  - CONFIRMED, fixed: the argument reader skipped an empty `argv[0]` wrongly, so the sheet could show environment text
    as arguments. Tests for `["", "x"]` and `["x", ""]` failed on the old code.
  - Fixed: a question-only `uniterm ask` from outside a tab was refused, which broke M1's check that it behaves as
    before. See the coordinator best guesses.
  - Fixed: held calls had no cap. The cap equals the per-connection in-flight limit, so it adds no new limit. Some drop
    paths left held calls unanswered. Each now answers them, with tests for an exec, a link break, and a dropped review.
  - Fixed: UTERM-004 markers carried prose, and some comments ran past 100 columns.
- adr-impact: no conflicts.
- A UI failure, "the sheet never said where the program started", was a real bug. A declared file's waiting review was
  built with no claim, so the sheet left out the origin and path lines. Package tests always set a claim, which is why
  they missed it.

### Checks

- `make check build`, UI `build-for-testing`, and `proposals.py check` pass. The check reports only the row's finish.
- `make fmt-check` and `make lint` fail only on the other session's uncommitted files.
- Touched package classes after the last fix round: 237 tests, 0 failures.
- `caffeinate -dimsu make test-package`: 3810 tests, 10 skipped, 5 failures in two tests. Neither is this milestone's.
  - `StatusBarTests/testAWindowThatShowedEverySegmentStillShrinksToItsMinimum` is in a file that another session has
    uncommitted edits in.
  - `WebContentProcessTests/testAKillLogsThePidPathAndFailuresButNotAGoneProcess` reads the system log and found no
    entries. `ProcessReaperTests` failed the same way earlier in this run, with its cause unresolved. M2 does not touch
    the browser.
- `make test-app-select UI_TESTS='PendingRequestsUITests FormLayoutUITests ControllerConsentUITests
  ControllerRunUITests PaneControlUITests QuestionsWireUITests'`: 21 tests, 0 failures, after the last fix.
  - The run before it failed one test, at `PendingRequestsUITests.swift:151`. That fixture listed windows before it had
    opened a pane, and the settled M1 rule refuses a listing then. The product was right. The fixture now opens its
    own pane first, and the assertion is as strict as before.
  - The package tests missed it because the fake window layer accepts a listing from a program with no window. The
    row review checks that fake against the real layer.
  - That earlier run overlapped another session's UI run by about two seconds. Its results are not used.

### Left to the user

- The sheet's wording for an external program and a question session, and the "External" badge, read right.
- A `uniterm ask` run from cron or a detached shell asks on the sheet, and its form opens beside the focus without
  activating uniterm.
