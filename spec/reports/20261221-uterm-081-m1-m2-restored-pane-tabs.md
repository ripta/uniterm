# UTERM-081 M1-M2: A Controller Commands the Tabs of a Restored Pane It Adopts

Work-queue run started 2026-12-21, row 1 of 1. This report carries the run state.

## Run state

The run starts from "8< --- snip ---", on `develop`. The specs live in this repo, so the code commits are the
specs commits.

| Milestone | Run status |
|---|---|
| UTERM-081 M1 | DONE |
| UTERM-081 M2 | DONE |

No row is held or blocked. `proposals.py next` skipped no row. The row is finished: UTERM-081 is implemented, and its row moved to `history.md`. The run is serial, with no row branch or worktree. No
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

## M2: Hand marked tabs to the group's owner, and say so

Status: DONE. Commit: "Hand a group's marked tabs to its owner, and say so", which carries the proposals and this report.

### What it does

- A new applet protocol for the terminal and browser takes the hand-back of marked tabs. After every change of
  control, the host gives a member's marked tabs to its group's owner while the pane is remote-controlled. It hooks
  `pushControl`, which carries Disconnect, Revoke, run end, and driver attach and detach, and Enable. `handOverTabs`
  covers members already remote-controlled. Revoke and run end release the group first, so nobody gets the tabs.
- A spared browser tab handed back to a live owner drops the run-ended marker.
- Browser event numbers keep rising per tab within a launch, and survive a deleted log. Each change of control takes
  its own number, one past the newest. A cursor below it is refused with `ended` and text naming the change and its
  number. A cursor equal to it reads on. Waiters fail with the same reason. Nothing is buffered while the pane is not
  remote-controlled.
- A bounded record of 256 ended handles gives the change-of-control reason to commands naming an ended injection,
  result, save, interception rule, breakpoint, or raw-events session. Each keeps its kind.
- A `next-events` read with no cursor carries `changed`, the tab's newest change number. The Janet helpers raise
  `:ended` with `:change` after one such read.
- The adopt request row lists the tabs the act gives under each pane, viewers' included, or says the controller gets
  no tab and can open its own with `open-tab` or `open`. The Give Group item carries the same text as its subtitle. A
  tab title cannot close its quotes.
- `docs/scripting.md` and the `CallerOwning` doc comment state the new owner rule. UTERM-054 and UTERM-062 carry a
  reference to UTERM-081.

### Regression test

`AdoptGroupTests.testAllowGivesARealBrowserMemberItsMarkedTabAndNotTheUsers` failed on M1's tree with
"XCTAssertEqual failed: ("nil") is not equal to ("Optional(connection 5)")". It passes now.

### Checks, on the final tree

| Check | Result |
|---|---|
| `make fmt-check`, `make lint`, `make check` | pass |
| 20 planned package classes, in the VM | 400 tests, 0 failures after two fixes |
| Full `make test-package`, in the VM | 7789 tests, 45 skipped, 0 failures, in 1124 s of test time |
| `RestoredGroupAdoptionUITests`, `ControllerConsentUITests`, `BrowserRemoteUITests`, `PaneControlUITests`, in the VM | 30 tests, 0 failures |
| Review fixes: `AdoptionRequestTextTests`, `LayoutRequestTests`, `AdoptGroupTests`, `BrowserProgramSaveTests`, `BrowserRunEndTests`, `BrowserRawTests`, `BrowserEventHubTests`, in the VM | 160 tests, 0 failures |
| Review fixes: `ControllerConsentUITests`, in the VM | 14 tests, 0 failures |

The UI runs opened no session outside the build, in 32 endpoint requests and then in the rerun, and left no
crash-reports folder. The host has no `ExcUserFault_xctest` report from the run. Reports newer than the run named
`page_write_faults`, `page_write_transaction`, `grafeo_wal_crash_recovery`, and `open_after_crash`. None is uniterm's
or `testmanagerd`'s, and none names `XCTAutomationSupport`. They were not opened.

### Scope

The plan's list ran as approved, with the full package suite for the access-boundary reach. Nothing widened. No
shared UI test helper changed.

Test cost: `BrowserEventHubTests` runs 24 tests in about 0.3 s, `AdoptGroupTests` 37 in about 4 s, and
`BrowserRunEndTests` about 21 s with real web views.

### Best guesses and deviations

- The change number reaches a program through `changed` in a no-cursor `next-events` reply, the plan's fallback. An
  older reader refuses a failure frame with an extra field: `ScriptAppMessage.decodeKnown` refuses trailing bytes and
  the session is lost. The M2 bullet and the skew paragraph are amended, with a Decision Log entry marked as a run best
  guess. If wrong, the number moves onto the failure frame at the cost of older sessions.
- The ended-handle list is narrower than the proposal's. No command names a worker. The debugger's and network
  watch's refusals are state-based and name no handle, so they keep their text. Interception rules and breakpoints
  joined the list. The proposal is amended, with a Decision Log entry. If wrong, the state refusals need a design call.
- The hand-back uses the owner the window knows, only while the pane is remote-controlled.
- The consent sentence gains "and the tabs named under them". No test pinned the old sentence.
- UTERM-054 does hold "A program's tab scope in a terminal pane", so UTERM-081's Impacts line was right. UTERM-054 and
  UTERM-062 get a References link only, which their freeze allows without a Decision Log entry.
- `BrowserDirectTests.testARevokedControlDropsTheScaleAndTheWatchToo` read a new controller's events from cursor 0
  after a change. That cursor is now refused by design, so the test reads from the change's number.
- No UI test drives a hand-back to a restored terminal or browser. The package tests prove it. The As built block says
  so.

### Review

- Comment, CONFIRMED: a new property landed between `endSaves(of:)` and its doc comment. Fixed.
- Security, PLAUSIBLE then confirmed by a failing test: a tab title holding a curly quote could close its quotes and
  misstate what Allow gives, in the row and the subtitle. Fixed. The quote characters in a title are written as text.
- Trace, not confirmed: a reused handle name could cite an old change. Every handle comes from a serial that is never
  reset. No change.
- Trace, confirmed gap: many long tab titles may push the row's buttons or the menu out of view. WindowKit has no
  length cap for consent text, and a cap is a design call. Filed as
  `spec/bugs/20261221-long-tab-titles-can-push-consent-text-out-of-view.md`, committed as "File a bug for long tab
  titles in the adopt request".
- Note, applied: the skew paragraph now covers a new helper on an older app.
- `adr-impact`: no conflicts. ADR-03, 07, 11, 13, and 14 consistent, with ADR-13 C1 covering the added reply key at
  version 0. No uncovered decision.

## Row review

The row review over the run's commits found nothing to fix. It traced:

- whether any path gives an owner a tab the user opened, or misses a marked tab after Enable
- the saved version against the hand-back
- the browser numbering order
- the docs, the amendments, and the As built blocks against the code

Three notes, none acted on:

- The first-tab mark moves the saved-state revision through the tab's record setter. This was traced, not tested.
- Titles are not length-bounded. The filed bug covers it.
- No UI test drives the hand-back. The package tests prove it.

`adr-impact` on the combined row: no conflicts, with ADR-02, 03, 06, 11, 13, and 14 consistent.

The row is finished. UTERM-081 is implemented, and its row moved to `history.md`. The proposal index still lists
UTERM-081 as accepted. Another session had an uncommitted edit to `spec/proposals/index.md` for its draft UTERM-084,
made at 15:49 local, while this row finished. A shared file is committed whole or not at all, so the index line waits
for that session to commit its edit.

A commit from that session, "Capture Claude Code's questions and elicitations as Questions forms", landed between this
run's M1 commit and its bug commit. The first M2 commit also took that session's untracked UTERM-084 file and its
index edit, because its paths came from `git status`. The run amended its own unpushed commit to leave both out, and
they are back in the working tree as that session left them.

## Final review

The final review over the run's commits found nothing. The range adds or edits no ADR, and the proposal's ADR
Deviations section still holds. The finish commit, the amendments, and the filed bug follow the project's formats.
The final `adr-impact` check found no conflict, with ADR-03, 06, 13, 14, 15, 16, and 17 consistent. ADR-18 is
proposed and was only advisory; it does not clash.

No ADR candidate came up in the run. No pinned guesses. No stash.
