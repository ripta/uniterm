# UTERM-081 M1-M2: A Controller Commands the Tabs of a Restored Pane It Adopts

Work-queue run started 2026-12-21, row 1 of 1. This report carries the run state.

## Run state

The run starts from "8< --- snip ---", on `develop`. The specs live in this repo, so the code commits are the
specs commits.

| Milestone | Run status |
|---|---|
| UTERM-081 M1 | DONE |
| UTERM-081 M2 | QUEUED |

No row is held or blocked. `proposals.py next` skipped no row. The run is serial, with no row branch or worktree. No
pins.

`make ci-waiting-evidence`, run once after plan approval: the remapped shortcut test check is WAITING with no new
failure, and the first-try measurement is at 6 of 50. Every flaky-test Count line is WAITING. GitHub would not serve
61 app job logs, listed by the command. None bears on this row. The Makefile needs bash 4, so the run put
`/opt/homebrew/bin` ahead on `PATH`.

This Mac has no Xcode, so builds and package tests run in the Tart VM `uniterm-ui`, and UI classes run through
`make test-app-select`.

## Best guesses from the plan

- The host tells the applet that the caller owns the pane's group through one host-set field on the caller value the
  open paths already receive. If wrong, the fact moves to another contract value, such as `PaneAuthority`.
- The mark never enters tab-set files, which share the browser's saved tab type. If wrong, tab-set files carry it too.
- A controller reads the change-of-control number from an optional field on the script wire's failure frame, raised
  as an extra key in the Janet failure struct. The proposal's skew paragraph is amended to name it. If an older reader
  refuses an unknown field, the number rides in reply data instead.
- A stale `next-events` cursor is refused with the `ended` kind. Each ended handle keeps the kind its path uses today.
- The hand-back after a change of control hooks both `pushControl` and Enable, and `handOverTabs` covers members
  already controlled.

## M1: Mark the tabs a group's controller opens

Status: DONE. Commit: "Mark the tabs a group's controller opens", which carries the proposal and this report.

### What it does

- Each terminal and browser tab record has `openedByGroupOwner`. It is written only when true, so an unmarked pane
  keeps today's bytes.
- The terminal writes version 3 and the browser version 2 only when a tab is marked. Decoding accepts both, and reads
  the mark whatever the version says.
- The host computes whether the caller owns the pane's group. The terminal gets it as an argument of `openTab`. The
  browser gets it as `ownsPaneGroup` on the command caller, read by `open`.
- A new `TabOwning` method marks the first tab of a pane the group's owner makes, also when the pane starts
  disconnected. `adoptFirstTab` still waits for control before it sets an owner.
- User tabs, driver and other-program tabs, pop-ups, reopened tabs, and closed-tab entries carry no mark. Tab-set
  files never hold it.
- `BrowserTab.committed()` rebuilt the record from the URL and title, which would have dropped the mark on every page
  commit. It now copies the record and sets only those two.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make fmt-check`, `make lint`, `make check` | pass |
| Planned package classes, in the VM | 321 tests, 0 failures |
| Full `make test-package`, in the VM | 7756 tests, 45 skipped, 0 failures, in about 1054 s of test time. The log store pass ran 4 tests, 0 failures |
| `RestoredGroupAdoptionUITests`, `ScriptOpenUITests`, `TabsUITests`, in the VM | 16 tests, 0 failures |
| Review fixes: the description, saved-state, mark, reopen, control, describe-cost and layout persistence classes, in the VM | 194 tests, 7 skipped, 0 failures |

The UI run opened no session outside the build, in 18 endpoint requests, and left no crash-reports folder. The package
run's crash-reports folder held helper reports from DocumentDecoderHelper (2), ImageDecoderHelper (1), and
ListConverterHelper (1), and elastane process reports. None names uniterm. The host has no `ExcUserFault_xctest`
report from this run. It shows `elastane-*.ips` reports stamped 14:18 local, inside the run's window, which were not
opened.

Contention: one selected-class run waited about 18 minutes on the VM lock. A `run-ui-tests-in-vm.sh test-package`
run held it, started about 21:54 UTC, which this run did not start. It finished by itself.

### Scope

The plan's list ran as approved, including the full package suite, which the plan took for the persisted-data reach.
Nothing widened. No shared UI test helper changed. The review fixes reran the classes that reach `describe()`.

Test cost: `TerminalGroupMarkTests` runs 8 tests in 0.02 s, and `BrowserGroupMarkTests` 7 tests in 2.2 s.

### Best guesses and deviations

- The group-owner fact is not a field on `AppletCaller`, as the plan guessed. Owners compare `AppletCaller` by
  grant, so a field there would break that comparison. The terminal takes it as an `openTab` argument and the browser
  on `CommandCaller` and `ValidatedAppletCommand`. The proposal bullet is amended, with a Decision Log entry of
  2026-12-21 marked as a run best guess. If wrong, only the host wiring moves.
- The disconnected first tab needed its own marking method, since `adoptFirstTab` waits for control. M2 needs that
  mark.
- Five existing tests assumed the old versions or key sets and were updated. The newer-version refusals now use the
  new current version plus one, and the key-set and canonical-tree tests include the new key.

### Review

- Comment: an edited doc comment in `BrowserRestoreValue.swift` ran to 150 columns. Fixed.
- Note, applied: `describe()` chose the marked version inline while a helper did the same for tests. Both now use one
  helper per description type.
- Note, kept: the two byte-for-byte tests overlap the newer-version refusal tests. They add the `describe()` check and
  say what they cannot prove.
- `adr-impact`: no conflicts. ADR-03, 06, 13, and 14 consistent. ADVISORY: proposed ADR-18 P4 fits. No uncovered
  decision.

### Edits this run did not make

`proposals.py freeze` reports hunks with origin `other` in UTERM-003, UTERM-017, UTERM-042, UTERM-058, UTERM-072,
and UTERM-075. `proposals.py check` reports pending overrides on UTERM-048, 049, 052, 053, and 080, and says UTERM-080
and UTERM-082 have every milestone finished. They are left for the user.
