# UTERM-076 M1-M2 menu bar icon and menu

<!-- session-report owner: work-queue coordinator, 2026-12-05 -->

This is the third row of the run whose state, check scope, and plan best guesses live in `20261205-uterm-066-m2-m3-remembered-driver-approvals-and-script-drivers.md`. The row starts after "Mark UTERM-075 implemented and move its row to history".

Its dependencies are met: UTERM-024 M2 and UTERM-032 before the run, and UTERM-075 M1's source key in the run.

## M1: The icon

Commit: "Let a controller put an icon in the menu bar".

### What was built

- A new `:menu-bar` permission kind. A script file declares it and an approval stores it, with no pane control needed. A `controller.json`, a driver, or a direct client that declares it is refused with "cannot use the menu bar yet".
- The calls `set-menu-bar-icon` (code 24) and `remove-menu-bar-icon` (code 25), at version 0.
- Caps: 3 icons per source, and 10 for the whole app. A held put-up takes its slot at the call.
- A bucket per source, sized like the program budgets: 6 turns, one back every 10 seconds. A change past the budget merges into the icon's newest held state, and the held icons apply in arrival order. A removal applies at once and spends nothing.
- The icon leaves when the run's authority ends: run end, revoke, closing the source window, a broken tab link, or a peer exec. A restored layout shows none.
- The tooltip and accessibility label name the controller, for a windowless run too.
- Tint: the palette route, a non-template image. A screen capture showed `contentTintColor` leaves a template symbol black.
- When macOS hides the icon on a crowded bar, a status line names the controller. Nothing is reported while the whole menu bar is not showing.
- `examples/menu-bar/menu-bar-icon.janet` puts up an icon, for the user's checks in M3.

### Screen captures

The coordinator viewed the captures, light bar only, in `.build/menu-bar-captures/`:

- The palette route drew a red hammer.
- The template route with `contentTintColor` drew the hammer black.
- The untinted icon matched the other system icons.
- On a crowded bar, a filler item pushed uniterm's icon off the bar.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint` | clean |
| full `make test-package` | exit 0, before and after the review fixes |
| `make test-app-select` MenuBarUITests, ControllerRunUITests, ControllerConsentUITests | first round passed. After the fixes it failed twice in shared review and click helpers, before any menu bar assertion. Each class passed alone, and the coordinator's run of the whole selection passed in 160 s |

The two failures are recorded as sightings in `spec/flaky-tests.md`, under the existing `ControllerConsentUITests` entry. Another session was landing PRs on the machine at the time.

### Best guesses and amendments

1. Three checks need the user's hardware or settings. They moved to a new milestone, M3 "Real-screen checks left to the user", with a queue row that depends on M1. They are the notched display, the "Allow in the Menu Bar" setting, and the settings list's name. The dark menu bar and wallpapers moved there too, since a test must not change the system appearance. M3 gives each step a command to run and says what to record.
2. The open-menu tint check moved to M2, which builds the menu.
3. A call that sets the state the icon already shows spends nothing.
4. Six tints: red, orange, yellow, green, blue, and purple. Caps of 3 and 10.
5. The user's 2026-11-30 decision, to tell the user when macOS hides the icon, stands. M1 proves the crowded-bar case. The notched display and the menu bar setting are checks in M3, not dropped.

### Review findings

- No test showed an older build keeping a stored `menu-bar` approval unread: added.
- The hidden-icon check could post a false line while the whole menu bar was off screen: CONFIRMED by a test that failed first, and fixed. The check and its timer are injectable now. What macOS reports in full screen, display sleep, or a locked screen was not observed. The guard reads the menu bar's and the session's state instead.
- No test covered a broken tab link and the re-ask as external: added.
- A label change with an unchanged state did not reach the shown icon: fixed.
- Real sleeps in the UI test: replaced with observed signals.
- M3's steps lacked a way to put up an icon: fixed with the example script.
- adr-impact: no conflicts. It named "a power with no window or pane target sits outside ADR-14 P1 and P2" as a candidate. The proposal's "How the extra fits ADR-14" already decides that reading for this power, so the row records no candidate.

## M2: The menu

Commit: "Give a controller's menu bar icon a drop-down".

### What was built

- `set-menu-bar-menu`, call code 26, replaces the script's part of the drop-down. Its elements are title, status, heading, separator, action, pick-one choices, and list. The whole call is refused on the first broken rule, and the drop-down stays as it was.
- uniterm draws the header naming the controller, and a "Revoke" line with the shared reach subtitle and the app icon. Both keep their place while the menu is open.
- Choosing a row records a UTERM-024 event with `:input :menu-bar`, the command's `:name`, and the entry's `:value`. The event carries no `:pane` or `:window`. Nothing activates uniterm.
- Drop-down commands are kept per place, so they never reach the palette or the keys.
- A stopped controller's icon dims, after a 1 s dwell and at most one flip per 5 s, and spends no turns. Its drop-down shows the header, a stopped line, and Revoke. The line names `fg` only when the run has a controlling terminal.

### Screen captures

The coordinator viewed the `m2b-` crops in `.build/menu-bar-captures/`, light bar only:

- The drop-down showed header, title with badge value, grey status, actions, a heading with a checked pick-one entry and symbols, a list, and Revoke. Its width is about 436 pt, against the Battery menu's 308 pt.
- The stopped drop-down showed the header, "Stopped by its shell. Resume it with fg in its terminal.", and Revoke.
- The tinted icon kept its red while the drop-down was open: 236 red pixels open against 228 closed.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint` | clean |
| full `make test-package` | exit 0, before and after the review fixes |
| `make test-app-select` MenuBarUITests, ControllerRunUITests, ControllerConsentUITests, CommandPaletteUITests, ShortcutOwnershipUITests | 48 tests passed, before and after the review fixes |

### Best guesses

All are logged in the proposal's Decision Log.

1. Commands are kept per place. `:menu-bar` carries its commands in a declaration, but its stored and approved form is the bare kind.
2. Allow Once makes a declared `:menu-bar` stand, the way commands already do. This changes M1: a menu-only run under Allow Once no longer asks on each icon call. "The power that gates it" is amended.
3. The event key is `:name`, which the existing helpers use, not the proposal example's `:command`.
4. The layout belongs to the run. A script's remove keeps it, and the end of authority drops it.
5. Constants: 64 rows, with each entry of a group or list counting as one row, and an empty one as one. Text and values are at most 256 bytes. A layout is at most 32 KiB.
6. The dim is 40% alpha plus `appearsDisabled`, since a palette image ignores `appearsDisabled` alone.
7. The drawn header and Revoke titles cut the script-chosen name past 24 scalars and the ID past 52, in the middle. The kind word and the PID always show. The full name is the tooltip and the accessibility label.
8. A click during the 1 s stop dwell records nothing, as the palette's observed state does.

### Review findings

- The drop-down drew about 790 pt wide, from the full controller name in the header and Revoke lines: fixed with the bound in guess 7.
- The stopped line repeated the name the header already shows: fixed, and the palette keeps its named form.
- An empty group or list counted as zero rows: fixed.
- A duplicate value bound: fixed.
- No test of `hasControllingTerminal` with no terminal: added, with real session-leader children.
- Extra Amended markers in "Names": folded into one.
- Version skew for code 26 was unstated: As built line added.
- A test flake found on the way: `MenuBarCallTests.testTheRevokeLineEndsThisRunAndNoOther` could take the first run's connection from a set. Fixed in the test.
- adr-impact: consistent with ADR-14, ADR-13, ADR-03, and ADR-15. It named the M1 candidate again, a power with no window or pane target. The row records no candidate, for the reason in M1.

## Row review

Commit: "Close the gaps the menu bar row review found".

A reviewer read the row's range as a whole. Findings and their outcomes:

1. M3 left out the open-menu checks M2 handed to it: fixed. M3's dark-bar step now runs the open-tint, drop-down render, and stopped tests. M3 depends on M2.
2. The example script ignored a single Control-C for up to 10 minutes, because `os/sleep` resumes after an interrupt: fixed with a loop of one-second sleeps. A test that runs the real file and sends one SIGINT failed on the old script and passes now.
3. Nothing tested the example: added a run test and a lint test.
4. The drop-down's header and Revoke lines bound the drawn name, while the user's decision "How the menu names its controller" says they name it as pane chrome does. Pane chrome draws the full name in its Revoke lines. The decision's text stays as the user wrote it. A **Pending override:** line under it recommends the bound, for the width against the system menus. The bound stays in code until the user answers. Four other M2 best guesses gained Decision Log entries.
5. docs/scripting.md lacked the 32 KiB layout bound: added, with the 128-byte symbol bound.
6. M3's status line text was only its start: reworded.
7. An unused named stopped-line form: removed.
8. The flaky-test sighting added no tracing: the shared UI helper now attaches a click report before each review click. It names the target's frame and hittable state, the window's state, and the windows under the click point. A failed run keeps it. The flaky-tests entry says what the next sighting will show.

Checks: `make fmt-check` and `make lint` clean. Full `make test-package` exit 0. `make test-app-select` MenuBarUITests and ControllerConsentUITests passed. The shared UI helper changed, so the full `make test-app` at the end of the run covers it.

The row's queue line moved to `history.md`. UTERM-076 stays accepted, since M3 is the user's.
