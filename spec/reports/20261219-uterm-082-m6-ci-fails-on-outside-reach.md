# UTERM-082 M6: A CI Shard Fails When It Reaches an App Outside the Build
<!-- session-report owner: f8516833-9b8a-4d8f-b05a-b2d6969481e3 -->

Work-queue run of 2026-12-19, `next 1`. One serial row, on `develop`. Nothing was pushed.

A CI shard now fails when its UI run opened an automation session into a process outside the build. It keeps the event
log and the list that name the cause. Before turning the failure on, the run read 27 shards' lists, and none named such
a process.

## Run state

| Row | Milestone | Run status |
|---|---|---|
| UTERM-082 M6 | M6 | DONE |

- The run's base commit in the code repo is the snip after "Let each machine run its UI tests in a VM".
- The specs live in the code repo. The row's specs commits are "Fail a CI shard whose UI run reached a process outside
  the build", "Finish the UTERM-082 M6 row", and "Name the milestone that took the throwaway-branch check".
- No row was held, blocked, or skipped.

### Commits

1. "Let test-ci check the shared Ghostty cache without Xcode"
2. "Read CI job logs with a gh that guards escape sequences"
3. "Fail a CI shard whose UI run reached a process outside the build"
4. "Keep terminal control characters out of the first-try CI report"
5. "Name the fired run in the waiting-evidence fixture"
6. "Finish the UTERM-082 M6 row"
7. "Name the milestone that took the throwaway-branch check"

## M6: CI reads the list and the failure turns on

Status: DONE.

### What CI showed

The coordinator read the app shard logs of the 9 pull request runs that finished their app shards after the list landed.

| Runs | Shards | Result |
|---|---|---|
| 50464413719, 50471180798 | 6 | The list named nothing outside the build. These predate the check step |
| 50478042116, 50528563657, 50536417588, 50540046764, 50547616845, 50560596816, 50565123240 | 21 | The list named nothing, and the check step agreed |

- Each run made 527 endpoint requests: 173 on shard 0, 182 on shard 1, and 172 on shard 2.
- `PaneInspectorUITests.testATabsMarkersShowInItsSectionAndGoWhenTheTabDropsThem` passed on shard 1 in all 9 runs. Finder
  was open on every shard, and no list names it.
- To read a shard again: `gh api --allow-escape-sequences repos/space-armada/uniterm/actions/jobs/<job id>/logs`, then
  search for "opened no session outside the build".

### What changed

- The shard's check step runs with `--on-outside fail`.
- The step that collects the kept log also runs when that check fails. A shard whose tests pass keeps no log otherwise.
- The results upload carries `ui-run-reaches.json`.
- `CLAUDE.md` says a CI shard fails on an entry outside the build, and a local run does not.

### Best guesses

- **The throwaway-branch proof is now M7.** It needs a push, and the run never pushes. Basis: the same split made M6 out
  of M2 to M4. If it is wrong, M6 goes back to unfinished until a branch is pushed. Until M7 runs, the proof is the
  fixture that runs `ci.yml`'s own command.
- **The existing runs count as the cross-check with a long-lived app open.** Finder is such an app. No log shows whether
  Finder had a window behind uniterm at the click, which is how WezTerm was reached. If that case is wanted, it joins M7.
- **`warn` mode stays in `scripts/ui-run-reaches.py`.** M4 settled a required switch with no default.

## Bugs found

All three were fixed in this run.

- **`make test-ci` needed Xcode.** `README.md` says it does not. On a Mac with only the Command Line Tools, it stopped at
  the Ghostty cache fixture, and no later fixture ran. This failed on the unchanged tree. Fixed in commit 1.
- **The CI evidence scripts read no logs.** `gh` 2.108.0 exits 1 on a response holding terminal escape sequences, and
  every CI log holds them. Three scripts took that to mean GitHub no longer serves the log. Fixed in commit 2.
- **The first-try report could print escape sequences from a log.** A pull request's code decides what its logs hold.
  Fixed in commit 4.

The first version of commit 2's fix did not work with the real `gh`, though its fixtures passed. It piped the help into
`grep -q` under `pipefail`, and found the flag 0 times in 10. The fixture's fake help was too short to show it. It now
runs past a pipe's buffer, and fails on the old line.

## Checks

| Check | Result |
|---|---|
| `make test-ci` on the unchanged tree | failed at the Ghostty cache fixture, for want of Xcode |
| `make test-ci`, after each code commit's change | pass |
| `make lint` | pass |
| `make check` | pass |
| `proposals.py check` | no finding on UTERM-082 |

Scope: the plan's, and nothing widened it. The reach check found one reach, the escape sequences above, which calls for
the full suite by default. `CLAUDE.md` "Test Scope" overrides that. No UI or package test runs these scripts, and no Swift
file changed. So no UI class and no package test ran.

Test cost: `make test-ci` took 60 s up to the failing fixture on the unchanged tree. It gained fixtures for the three
`gh` readers and the check step.

## Review

- The milestone review had no findings. It removed each new guard in a copy of the repo, and `make test-ci` failed each
  time with that guard's own message.
- Its note that the collection step's 2-minute limit might be too short is dismissed. Collection took 20 to 47 s on 14
  failed shards, one of which had timed out at 38 minutes.
- Its note on the date of M4's amendment marker is dismissed. A milestone carries one marker, and a later amendment
  replaces it.
- The row review had no findings. Its note on a weaker assertion in the evidence fixture is fixed in commit 5.
- The final review had one finding. The Decision Log said M6's text names where its last check went, and it did not.
  Fixed in commit 7. The range adds or edits no ADR.
- `adr-impact` found no conflict, no deviation, and no uncovered decision.

## CI evidence for waiting rows

`make ci-waiting-evidence` could not run while the run was planned, since the machine had only bash 3.2. It ran after
commit 2's fix was ready, and took about 23 minutes with few logs cached.

- The remapped shortcut test, which UTERM-060 M5 waits on: WAITING.
- The next first-try measurement: WAITING, 45 of 50 runs.
- All five flaky-test entries with a Count line: WAITING.
- It listed 57 jobs with no log. All 57 were cancelled, so no failure went unread.

## Changes to the machine

The plan approved `brew install bash`. It installed bash 5.3.20 and `ncurses`. `/bin` still comes first on PATH, so a check
needs `/opt/homebrew/bin` ahead of it: `env PATH=/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin make test-ci`.

## Left open

- UTERM-082 M7 finished after this run, on 2026-12-19, once the user approved its push. Its As built block has the result.
- UTERM-082 stays `accepted` with every milestone finished, since the open question below is unanswered.
- The proposal's open question, on an app that comes in front mid-test, is the user's. No CI list shows that case.
- Run 50560596816 shard 1 reported that `/bin/zsh` crashed. Its stack shows Apple's shell taking a lock twice, in a signal
  handler that interrupted a print. `XCTAutomationSupport` was not loaded, so it does not count. No bug was filed.
- `proposals.py check` reports unanswered pending overrides on UTERM-048, 049, 052, and 053. This run did not touch them.
- `proposals.py freeze` shows hunks with origin `other` on other proposals, such as UTERM-003. They are left for the user.
