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
