# UTERM-029 M1-M3: presentation extras

This is the first row of the `/work-queue next 3` run that started on 2026-12-08. It carries the run state. The
other rows' reports are `20261208-uterm-052-m1-m2-browser-description-off-main.md` and
`20261208-uterm-053-m1-bounded-tab-bar-and-refresh.md`, each created when its row starts.

## Run state

- Base commit: "Narrow UTERM-029's row to the UTERM-026 milestone it needs".
- The run is serial, in the main checkout. No row branches or worktrees. A worktree row needs an install that runs
  in the sandbox, and the Ghostty build does not.
- Specs live in the code repo, so each milestone commit carries its proposal edits and this report.

| Milestone | Run status |
| --- | --- |
| UTERM-029 M1 | DONE |
| UTERM-029 M2 | IN PROGRESS |
| UTERM-029 M3 | QUEUED |
| UTERM-052 M1 | QUEUED |
| UTERM-052 M2 | QUEUED |
| UTERM-053 M1 | QUEUED |

No row is held or blocked. UTERM-053 M1 waits in-run on UTERM-052 M2.

Planning notes:

- `make ci-waiting-evidence` reported the UTERM-060 M5 and M7 checks as WAITING. Neither row is in this run. The
  first-try count reads 32 of 50, so that check is still WAITING. GitHub would not serve 26 app jobs' logs. They
  bear only on UTERM-060, so the run left them unread.
- The plan asked no questions. Every proposal is `accepted`, and no dependency is blocked or awaits a deploy.

## Best guesses from the plan

- **Where Go to Slide's index shows.** UTERM-029's Revisit hook on UTERM-026 M2 has fired. With a notes window open,
  the index and the typed number show there. With none, they show in the slide pane and the status bar, as M1's
  checks say. Rests on "Go to Slide" and the Impacts line for UTERM-026. If wrong, the index moves back to the
  slide pane in every case, which is a change to the presenter script alone.
- **The `input-file` edition moves to 1.** `docs/glossary.md` calls a permission kind's edition an internal version,
  and `scripts/check-external-versions.sh` does not read it. If wrong, the edition stays 0 and a remembered approval
  is not asked again.
- **The PDF step budget is measured on this machine.** The proposal names a reference machine and no figure. The run
  states a budget and records the time. A miss files a cache proposal as a draft.

The guesses for UTERM-052 and UTERM-053 are in their rows' reports.

## Checks left to the user

- UTERM-029 M1: a real AZERTY keyboard, if a test cannot drive that layout.
- UTERM-029 M2 and M3: an optional look at a real PDF deck on a projector.
- UTERM-053 M1: a manual VoiceOver session, to record whether VoiceOver reads the bar's children by range.

## UI runs owed

The screen locked at about 02:40 local time on 2026-12-08, while the user was away. Every UI test then fails at
launch with "Failed to activate application", and the runner's frontmost record names `loginwindow`. The run cannot
unlock the screen. It keeps building on package-tested work and lists each UI run it owes here. Each one runs at the
first unlock, and a failure it finds is fixed in a commit of its own.

| Milestone | UI classes owed | State |
| --- | --- | --- |
| UTERM-029 M1 | `PresentationUITests`, on the tree after the review fixes | owed |

## M1: Go to Slide

Commit: "Jump to a slide by number, or pick one from an index".

### What was built

- The presenter declares five commands on 14 new keys: Go to Slide on the digits, Jump to Typed Slide on Return,
  Clear Typed Slide on Escape, First Slide on Home, and Last Slide on End. That is 22 of the 64 keys allowed.
- A typed number shows in the status bar and clears after 5 seconds, on its own clock apart from the read timeout.
  A step key clears it too. A number out of range leaves the slide and posts the range.
- Go to Slide from the palette shows an index of 12 entries a page, with titles cut to 60 characters and escaped.
  Up and Down move a highlight, the other step keys page, and Return jumps.
- With a notes window open, the index and the typed number show there. With none, the index shows in the slide
  pane.
- A slide's title is its first ATX heading outside a code fence, an HTML comment, or a `<pre>` block.

### Checks

| Check | Result |
| --- | --- |
| `make fmt-check`, `make lint`, `make check` | pass, before and after the fix round |
| `make test-package-select` over `PresenterExampleTests ScriptCommandEventTests ControllerKeyTests ControllerConsentTests ControllerCommandsTests ExecCommandFramesTests` | pass, 25 s |
| `make test-app-select UI_TESTS='PresentationUITests ControllerConsentUITests'`, before the fix round | 18 pass, 239 s |
| `make test-app-select UI_TESTS='PresentationUITests'`, after the fix round | 5 fail at launch, three runs; the screen was held, then locked |
| `proposals.py check` | one finding, on UTERM-048, not this run's |

Scope: the plan's list, widened by `ControllerCommandsTests` and `ExecCommandFramesTests`, since the key bound in
`ControllerCommands.swift` changed. The change loosens a declaration bound and touches no stored data, so the
coordinator took no full package run. M2 and M3 each take the full package suite.

The three failed UI runs share one cause, and it is not the change. The first two ran while another session's UI
run held the screen from a worktree. The third ran alone and found `loginwindow` frontmost at every test start. All
five tests failed the same way at `UnitermUITestCase.swift:227`, four of them untouched by this milestone. The rerun
is owed, above. What the fix round changed in the presenter is covered by three new package tests that failed
before their fixes.

### Best guesses

- **The index shows in the notes window when one is open.** From the plan. The proposal is amended, and the fired
  Revisit line is removed.
- **One command may hold 10 keys, up from 8.** UTERM-029 settles the digits as one command, and UTERM-024's bound
  of 8 refused them. UTERM-024's bound came from an autonomous review, so it takes a "Superseded in part by
  UTERM-029" marker and a log entry. The 64-key total stands. If wrong, Go to Slide splits into two commands.
- **A notes window lost while the index shows there closes the index.** The other choice drew the index in the
  slide pane, in front of the audience, at the next key. If wrong, the index moves to the slide pane instead.
- **Page figures.** 12 entries, 60-character titles, and an 800 by 500 pixel pane, computed from the viewer's CSS
  and not measured in a pane of that size.
- **Setext headings are not titles.** Such a slide lists by number.

### Review

- Reviewer: the key bound change is sound, and no M1 check is missing.
  - UTERM-024 still said 8 keys on one command. Fixed with the frozen-proposal route.
  - A notes window that closed mid-index sent the index to the slide pane. CONFIRMED by a failing test. Fixed.
  - A jump cleared the index state before its draw could fail. Fixed, with a test that failed first.
  - A `# x` line inside a `<pre>` block or an HTML comment became a title. PLAUSIBLE, then confirmed by a failing
    test. Fixed. A heading inside a div-style HTML block is still taken as a title, and the As built block says so.
  - "Version skew" had no line for an older app given the new presenter. Fixed.
  - Proposal lines past 120 columns, and two comments. Fixed.
  - Dismissed: the status bar keeps the out-of-range warning while the index shows. The warning is still true, and
    statuses persist until replaced. Bidi characters in titles were dismissed too, since the deck is the user's own.
- adr-impact: no conflict. ADR-13's version-0 carve-out covers the key bound. ADR-14's consent rule holds, since
  a remembered approval is asked again for the new keys. No ADR candidate.

### Restart

The implementer stalled for 40 minutes in the fix round. It had run `awk` and `rg` through the command runner,
which sat on a permission prompt. The coordinator stopped it and resumed it with its context. Later briefs bar
those commands.

### Left to the user

- A real AZERTY keyboard was not driven. Tests cover the palette route, the highlighted index, and the key
  spelling.
- No UI test runs two displays, so the index in a real notes window is proved against a fake host only.

### Freeze hunks from another session

`proposals.py freeze` reports hunks in UTERM-003, UTERM-017, and UTERM-042, all with origin `other`. This run did
not make them, and left them alone. `proposals.py check` reports a Pending override in implemented UTERM-048, also
not this run's.
