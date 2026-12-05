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

Commit: "Bound how often a program opens, selects, or asks".

The first implementer hung for about an hour on a permission prompt for a scratchpad build script. A nudge got no answer, so the coordinator stopped it. A fresh implementer continued from its partial work in the tree, with no ad-hoc scripts.

### What was built

- Opening: browser `open`, `open-pane`, `open-tab`, `open-window`, `request-layout`, driver layouts, and `uniterm open` under a session's allowance. `place-window` also spends Opening, only when the window moves.
- Selection: browser `select`, and `zoom-pane` and `unzoom-pane` when they change what the window shows.
- Keyboard: `navigate`, only when the load takes the keyboard.
- Questions: forms and the `ask-*` helpers. The first ask after the user submitted the requester's last form is free.
- A layout is checked before staging builds anything, then checked and spent in its publish turn.
- `uniterm open` under the allowance spends at admission. Past the budget it answers with a new `openRateLimited` message, tag 16 at version 0, and queues nothing. The paid turn rides the queued request, so the drain never checks or spends again.
- Launch Services senders with a standing grant pay at admission, keyed by sender. Finder and Apple's openers are never counted.
- Sweeps: every `ScriptCallKind`, the browser with no ungated commands, and the viewers. With every budget spent, nothing changes on screen.
- `ask-all.janet` runs through the real gate, and spends 3 Questions turns.
- docs/scripting.md names each kind, the refusal, the credit, the exit status, and the 256-path and 16-pane limits.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint` | clean, after the last edit |
| full `make test-package`, first run | 18 failures this change caused, fixed |
| full `make test-package` | 5390 tests, pass |
| `make test-app-select` ScriptOpenUITests, QuestionsWireUITests, PaneControlUITests, ExecPaneUITests, BrowserRemoteUITests | 20 tests, 0 failures, before and after the review fixes |
| `proposals.py freeze` | no hunks |

The last full package run came before one edit, which removed an initializer. The UI run built the final source.

### Bug found and fixed

The first implementer's partial code cleared the submit credit on every form discard. The `ask-*` helpers discard each form after reading it, so no credit survived. `ProgramBudgetFormTests` caught it when `ask-all.janet` was refused at its seventh form. Now only a discard of a form that is still open clears the credit. The fix rides this milestone's commit.

### Best guesses (in the proposal's Decision Log)

1. `place-window` spends Opening, only when the window moves. Its turn is paid before the first full-screen transition. It comes back when that transition fails with the window unmoved.
2. `zoom-pane` and `unzoom-pane` spend Selection when they change what the window shows. Both rest on "Four kinds": "A path added later takes the kind of its effect".
3. A Launch Services sender's limit line says that quitting the app ends its allowance.
4. `rate-limited` exits 80 for both `uniterm open` and `uniterm ask`, a status nothing else uses. `busy` keeps 75. A test pins that no two statuses collide.
5. A refused ask gives back its credit.
6. The submit credit is a token only the script host can make.

### Deviations and open items

- UTERM-039's "Defer a rate bound on a controller's opens" is the user's decision of 2026-11-21. The run left it, its P15 deviation, and its revisit hook as written. It added a **Pending override** recommending they close, since M2 built the rate. This waits on the user.
- UTERM-062 had no Design Decisions text on the rate bound. Its Impacts, risk, and M1 check now name the Opening kind. Each carries an Amended marker that cites the user's answer of 2026-11-29 in UTERM-075.
- UTERM-049 M3 gained a `save-tabs` Questions check and a tab-file open check, tagged as an addition.
- A Launch Services batch that the router later asks about has already spent its turn.

### Review findings

- The exit status was not the check's "own exit status": fixed with 80.
- `place-window` could lose a turn when its first transition failed: CONFIRMED by a test that failed first, and fixed with a refund.
- Missing Amended markers, and an inconsistent UTERM-062 sentence: fixed.
- The form credit was a public case any caller could pass: fixed with a token.
- Comment reflows: fixed.
- The reviewer asked whether the `place-window` and zoom budgets need an `addition` tag: dismissed. The proposal's own rule puts a later path under the kind of its effect.
- "Keyed by the sending app": traced. UTERM-018 keys a sender's grant by process ID and version, the same identity the budget uses.
- adr-impact: no conflicts. UTERM-019's P15 deviation closes in part. UTERM-039's closes in behavior, and on paper only once the user rules.

### Budget audit

The UI tests run on the real clock. The most any one test spends from one source is 3 Opening turns, 1 Selection, and 2 Questions, all within 6. Two package tests spent past 6, and now advance the clock or use one source per requester.

## Row review

A fresh reviewer and an `adr-impact` agent reviewed the row's range, after the second rebase. A fresh implementer fixed the findings.

Commit: "Share one gate path and correct the budget's stale wording".

### Findings and dispositions

1. Two comments said a caller with no source spends nothing. The gate fails it as an internal error. Fixed.
2. The `send-command` docstring named only the keyboard. Every Janet call the budget can refuse now names `:rate-limited`. Fixed.
3. M1's As built held a stale sentence that contradicted its own later line. Fixed.
4. `takeTurn` and `spend` each ran their own check, move, and spend. They now share one path, which owns the first-refusal rule. Each keeps its own error type at the edge. Behavior is unchanged, and the existing tests pass unchanged.
5. adr-impact: UTERM-075 said UTERM-039's P15 deviation "closes here too", ahead of the user's ruling on its Pending override. Reworded: the Opening kind is the rate UTERM-039 asks for, and its record closes when the user rules.

adr-impact found no conflicts with ADR-14, ADR-11, ADR-13, ADR-15, or ADR-03. It named a borderline candidate: a bound a program can reset by reconnecting is no bound. That reads as a clarification of ADR-14 P15, not a new ADR. The proposal accepts the one case, a non-terminal program that reconnects, as a risk. It is not recorded as a candidate.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint` | clean |
| `make test-package-select` on 8 budget, browser, and script classes | pass |
| full `make test-package` | exit 0 |
| `make test-app-select` BrowserRemoteUITests, ScriptOpenUITests, QuestionsWireUITests | exit 0 |

The row then finished in "Mark UTERM-075 implemented and move its row to history".
