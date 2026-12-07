# UTERM-050 M1-M3: the current directory never blocks the main thread

This is the first row of the `/work-queue next 2` run that started on 2026-12-07. It carries the run state. The second
row's report is `20261207-uterm-048-m2-m5-pane-inspector.md`.

## Run state

- Base commit: "8< --- snip ---", on top of "Say a file of empty objects has rows and no columns".
- The run is serial, in the main checkout. No row branches or worktrees.
- Specs live in the code repo, so each milestone commit carries its proposal edits and this report.

| Milestone | Run status |
| --- | --- |
| UTERM-050 M1 | DONE |
| UTERM-050 M2 | QUEUED |
| UTERM-050 M3 | QUEUED |
| UTERM-048 M2 | QUEUED |
| UTERM-048 M3 | QUEUED |
| UTERM-048 M4 | QUEUED |
| UTERM-048 M5 | QUEUED |

No row is held or blocked. UTERM-048 M2-M5 waits in-run on this row, since its M2 needs UTERM-050 M1's fix.

Planning notes:

- `make ci-waiting-evidence` reported the UTERM-060 M5 and M7 checks as WAITING. Neither row is in this run. The
  first-try count reads 22 of 50, so that check is still WAITING. GitHub would not serve 23 app jobs' logs. They bear
  only on UTERM-060, so the run left them unread.
- The user decided one question at planning. `AppletUndoState` will require `Encodable`, so the Pane Inspector can show
  the undo part raw. That decision belongs to UTERM-048 M2.

## M1: The property does no file-system work

Commits: "Return each applet's current directory as held, and list it under held-directory". A separate commit, "Match
the capitalized kind word in the external-sheet badge test", fixes a UI test another session's commit had left stale.

### What was built

- Each of the five `currentDirectory` implementations now does one string test, `AppletDirectory.absolute`, and no
  file-system work. The viewers return their file's folder, or else their start directory, both as held. The step
  from a gone folder to the start directory is gone.
- The contract's doc states the rule. It says the path may be gone, unreachable, or from another machine whose shell
  reported `localhost`.
- `CurrentDirectoryContractTests` holds a table keyed by type ID, with a guard against `BuiltInApplets.declarations`.
  It covers an image viewer showing a folder.
- `list-panes` reports `held-directory` and retires `directory`. The Janet docstring and `docs/scripting.md` say what
  the field may hold. ScriptWire and `uniterm/api-version` stay at 0.
- A terminal tab opened with no directory named checks on the main thread. It tries the reported directory, then its
  own start directory, then home, until M2. Script `open-tab` no longer hands the terminal the property's value.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check` | pass |
| `make test-package-select` over the planned classes | pass, 193 s |
| full `make test-package` | pass, 821 s |
| `make test-app-select UI_TESTS='OpenPanelUITests PendingRequestsUITests ReplUITests ScriptRunUITests'` | 25 pass, 1 fail, 243 s; the failure is below |
| `make test-app-select UI_TESTS='PendingRequestsUITests'` after the test fix | pass, 62 s |
| fix round: `make fmt-check`, `make lint`, `AppletCatalogTests TerminalAppletTests` | pass |
| `proposals.py check` | clean |

Scope: as planned. The planned list already took the full package suite for the wire change, so a reach verdict
could add nothing. The coordinator therefore skipped the design-critic reach check. UI scope follows the project's
"Test Scope" rule.

The UI failure was `PendingRequestsUITests.testTheExternalSheetsAndBadgeForReview`. The commit "Title controller menu
items by name, with the rest on a second line" capitalizes the first word of a controller's menu detail, so the kind
word reads "External". That commit updated MarkerUITests and missed this test. The coordinator confirmed the cause by
trace. The fix lands as its own commit, and the class passes.

### Best guesses

- The new key is `held-directory`. The docs held no earlier name, and the other multi-word keys use hyphens. It is
  logged in the proposal.
- The fallback for a tab with no directory moved into the terminal's `openTab`. Script `open-tab` passes nil when the
  call names no directory. The fallback now tries the tab's start directory before home, as M1's text says.
- The terminal fake for the catalog test lives in `AppletCatalogTests`, and was not moved into `AppletTestSupport`.
  Moving it would make the support target depend on the terminal modules. `TerminalSurface` and `Theme` joined the
  test target's dependencies.

### Review

- Reviewer: no blocking findings.
  - The image-viewer folder case was missing from the catalog table. Fixed.
  - The `openTab` doc named a check the reader could not see. The doc now says where it happens. Fixed.
  - "A script-named `open-tab` directory reaches libghostty unchecked" was PLAUSIBLE. It is not confirmed:
    `checkDirectory` checks it off the main actor first.
  - "The retired-key test is weak" was dismissed. M1's bullet requires that test.
- adr-impact: consistent with ADR-08 and ADR-13. ADR-13's version-0 carve-out covers the key rename. It found no
  conflict and no ADR candidate that passes the bar.
  - ADVISORY: the terminal's main-thread fallback check stays until M2, as planned.
  - ADVISORY: script `send` hands viewers an unchecked start directory. M2's open-panel resolve covers the place
    viewers use it.

### Freeze hunks from another session

`proposals.py freeze` reports hunks in UTERM-003, UTERM-017, and UTERM-042, all with origin `other`. This run did not
make them, and left them alone. They are listed for the user.
