# UTERM-075 M1-M2 budget for keyboard and screen

<!-- session-report owner: work-queue coordinator, 2026-12-05 -->

This is the second row of the run whose state, check scope, and plan best guesses live in `20261205-uterm-066-m2-m3-remembered-driver-approvals-and-script-drivers.md`. The row starts after UTERM-066 M2-M3's review fixes, "Close the gaps the driver trust review found".

The row has no dependencies. UTERM-076 waits on M1's source key.

## M1: The budget, with input

Commit: "Bound how often a program takes the keyboard".

### What was built

- An app-wide budget store in `StatusKit/ProgramBudget.swift`, owned by `WindowSet`, with an injected clock. It has four kinds, each holding 6 turns and refilling one turn per 10 seconds. A budget is dropped only once it is full again, or when its source ends.
- A gate on the host checks the budget, makes the move, and spends only after the move succeeded, in one main-actor turn. The browser's click, scroll, press-key, and type-text pass through it. Input to a tab that already holds the keyboard spends nothing.
- A program caller with no budget source is a compile error on the script path. At the gate it fails as an internal error, so no program command goes uncounted.
- Source keys: a terminal session's key, a REPL's key, or `controller:<artifact>:<id>`, or `controller-file:<hash>` for an unsigned file, for a controller outside a terminal. A driver run is keyed `driver-run:<owner id>`, across its own pane and every pane it commands.
- `rate-limited` landed in place at version 0: ScriptWire kind 9, the exec wire error code, Janet's `:rate-limited`, and `docs/scripting.md`. `open-pane` and `open-tab` now raise structured failures.
- The limit line posts once per stretch per source and kind, from the `uniterm` source, in the program's window. It skips the app-wide refusal fold. It says where to revoke.
- Sweeps: the browser's commands from their schema, and the text, image, and map viewers in real windows. Each sweep fails when a command refuses its own example.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint` | clean |
| full `make test-package`, round 1 | 5343 tests, 1 failure: the `uniterm ask` status for the new kind. Fixed, and its classes pass |
| `make test-package-select` on 11 touched classes, round 2 | 138 tests, 0 failures |
| full `make test-package`, round 2 | exit 0 |
| `make test-app-select` BrowserRemoteUITests, ControllerRunUITests, ScriptRunUITests, ExecPaneUITests | not run: automation mode timed out, three times |

The UI classes are owed, with UTERM-066's. Each makes at most 3 counted keyboard calls, inside the burst of 6.

### Best guesses (in the proposal's Decision Log)

1. A controller outside a terminal is keyed by its controller ID, or its file hash when unsigned. That follows the proposal's user decision. The status source's own key is unchanged.
2. The limit line skips the app-wide `ProgramLineBound` fold.
3. The budget travels as a `sendCommand` parameter, not as a field on `ScriptCaller`, whose equality another check uses.
4. A missing source fails as `.failed` with an internal-error text. It is a host bug, not the program's.
5. `uniterm ask` returns exit status 75, the busy status, for `rate-limited`. M2 decides `uniterm open`'s.
6. A driver run's key is `driver-run:<owner id>`, and its budget is dropped when the run ends.

### Amendments to the proposal

Each carries an Amended marker and a Decision Log entry.

- The check "`ask-all.janet` runs through the real gate" moved to M2, since asks spend only there.
- "Every UI test and fixture runs within the budgets" covers keyboard input in M1. A new M2 bullet carries the other kinds.
- The browser sweep keeps `open`, `navigate`, and `select` ungated until M2 empties the list.

### Review findings

- The fixtures check for other kinds was owed by no milestone: fixed with the M2 bullet.
- Driver keyboard input was unbudgeted, and a caller with no source passed free: CONFIRMED and fixed. Drivers are keyed by run, the source is non-optional, and the gate refuses a missing one. A test refuses a driver's seventh move on its own pane and on another pane.
- The sweep covered only the browser, and could pass on refused examples: fixed. It now covers the viewers and fails on early refusals. That caught a real vacancy: a 0-by-0 page refused every click and scroll.
- The `uniterm ask` exit status is recorded for the user.
- A long comment line, and a test-only `end(sourcesWithPrefix:)`: fixed and removed.
- adr-impact: no conflicts. It noted the P15 gaps M2 closes: the other kinds, and UTERM-019's and UTERM-039's deviations.

### Residual

Thirteen browser commands, such as `watch-console` and `set-timezone`, answer `unsupported-capability` in this build before they reach the applet. They are inspector-backed and call no window code. The sweep counts them apart and does not prove them.

## M2: Opening, selecting, and forms

Queued.

## Row review

Queued.
