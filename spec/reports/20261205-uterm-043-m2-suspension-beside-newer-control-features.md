# UTERM-043 M2: Suspension beside newer control features

Run: the 2026-12-05 work-queue run, which the user extended with this row and UTERM-061 M1-M2. The run's state and check scope are in `20261205-uterm-066-m2-m3-remembered-driver-approvals-and-script-drivers.md`.

## M2: Suspension beside newer control features

Commit: "Let a stopped controller's commands and keys step aside".

### What was built

- One check decides whether a controller is stopped, from its observed process state. The palette, the keys, the key indicator, the menu bar icon, and a row chosen after the stop all read it.
- A stopped controller's palette rows leave, its keys reach the pane as if unbound, and its key indicator goes away. Other windows refresh only when the set of stopped controllers changes.
- A suspended driver stays its pane's key owner, so the group owner's keys do not return. Revoke and Resume stay reachable.
- Each controller's Suspend or Resume item now follows its Revoke item: in the badge menu (beside Revoke All Controllers), in the tab menu, and in the palette. A stale item does nothing and posts a notice.
- Markers do not change while stopped. A stopped controller raises no dialog. The wording names closing the tab.
- A suspended REPL helper's typed text arrives only after resume. A sleep-free test proves it by holding the host's reply as a gate.

### Screen captures

The coordinator viewed `.build/uterm043-captures/badge-menu-suspend-beside-revoke.png` and `tab-menu-suspend-beside-revoke.png`. Each shows "Suspend repl (PID …)" directly under "Revoke repl (PID …)".

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint` | clean |
| full `make test-package` | exit 0, before and after the review fixes |
| `make test-app-select` ReplUITests, ExecPaneUITests, PaneControlUITests, MarkerUITests, MenuBarUITests, CommandPaletteUITests | passed, 59 tests on the first round. BrowserRemoteUITests ran on the first round too |

### Best guesses

1. A suspended driver stays the key owner, so the group owner's keys do not return while it is stopped. The decision says only that the driver's pane takes no driver keys. This follows UTERM-028, where the owner's keys return only when the grant ends. The adr-impact agent flagged it under CLAUDE.md's hidden-state rule, so the run's final report asks the user.
2. Check 4 is met by per-controller Suspend items in the same group as Revoke All Controllers. No pane-wide Suspend item was added.
3. Check 6 is proved at package level with a real REPL helper, not through a browser UI test. No UI fixture gives a controller the browser input grant yet.

### Review findings (milestone and row)

- The check-6 test depended on a 1.5 s sleep and a 2 s negative wait. It could fail falsely or pass falsely under load: replaced with a reply gate, with no sleep. Removing the suspend call fails it.
- The cross-window refresh ran on every mark refresh: it now runs only when the stopped set changes, with a test that failed without the guard.
- The tab menu built the suspend item's identifier by string substitution: now built directly.
- The Decision Log called the missing pane-wide Suspend "left undone": reworded, since the check asks for none.
- adr-impact: consistent with ADR-14, ADR-15, ADR-17, and ADR-04. No candidate.

## Row review

This row has one milestone, so the milestone review above covered the row. UTERM-043 is now implemented, and its queue line moved to `history.md`.
