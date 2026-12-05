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

Queued.

## Row review

Queued.
