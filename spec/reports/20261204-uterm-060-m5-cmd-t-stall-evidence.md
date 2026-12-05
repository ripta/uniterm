# UTERM-060 M5 Cmd-T stall evidence

<!-- session-report owner: work-queue coordinator, 2026-12-04 -->

This is the first row of the run, so it carries the run state. The run was started by `/work-queue UTERM-045 M4 and
UTERM-060 M5`, with the note "I was told we now have the CI data."

## Run state

The run base is "Record the run's full suites in its session report", plus whatever the checked-out branch held at
the start. The state file keeps the SHA.

| Row | Milestone | Run status | Note |
| --- | --- | --- | --- |
| UTERM-060 M5 | M5 The recorder sees a Cmd-T stall | HELD | The fired run was not a Cmd-T stall. M5 stays NOT STARTED and keeps waiting |
| UTERM-045 M4 | M4 The wheel change holds in CI | DONE | 33 consecutive clean CI attempts met the count; UTERM-045 implemented |

Rows are serial, since both touch `spec/flaky-tests.md` and `scripts/ci-waiting-evidence.sh`. No pins. No parallel
rows.

## What fired

`make ci-waiting-evidence` ran on 2026-12-04 with the sandbox off.

- The launcher scroll test: "FIRED: about 76 of 33" since the wheel change landed at 2026-11-28T00:01:18Z. 19
  cancelled `app` jobs had no log.
- The remapped shortcut test: "FIRED" on run 46577169731 attempt 1, `app (2)`, from PR #151 on 2026-12-01.
- The time-limit check said WAITING, so UTERM-060 M7 is not in the run.

## Best guesses from the plan

- UTERM-060 M5 stays NOT STARTED when the fired run is not a Cmd-T stall. Its checks are not amended to take another
  failure shape. The wait condition is the user's decision of 2026-11-27 in the UTERM-060 Decision Log.
- The evidence script lists a read failure by run, attempt, and job. It does not narrow the check to one failure line
  or message, so every other failure of the test still fires.
- UTERM-045 M4 judges cancelled jobs with no log by run time. It compares each one with when the test started in
  neighbouring jobs of the same shard, as UTERM-045's 2026-11-27 Decision Log entry did for M3.

## M5 The recorder sees a Cmd-T stall

### The reading

The artifact `ui-test-results-shard-2-attempt-1` expires 2026-12-08T04:51Z. The coordinator saved it, and the job's
log, to the session scratchpad before the implementer read them.

- Cmd-T was Events 4501 to 4504. Each was confirmed by AX Notification within 96 ms. uniterm recorded each one. No T
  event went unconfirmed, and the palette opened.
- Window 444 became key at 04:46:17.876.
- Escape was Events 4505 and 4506, sent at 04:46:18.197. Neither has an app record. The uniterm process wrote no line
  after 04:46:17.876.
- The same shard's kept log holds quarantine lines for three other uniterm pids, and none for this one. The run's head
  holds "Keep the log's quarantine line in the kept UI test log".
- So this was not a Cmd-T stall, and M5's checks are not met.

### Checks

| Check | Result |
| --- | --- |
| `bash -n scripts/ci-waiting-evidence.sh` | clean |
| `shellcheck scripts/ci-waiting-evidence.sh` | one SC2016 info, the same as before the edit |
| `make check` | passed |
| `proposals.py check` | no findings |
| `proposals.py freeze` | no hunk in UTERM-060. Pre-existing `other` hunks in UTERM-001, 002, 004, 005, 013, and 047 |
| `make ci-waiting-evidence`, sandbox off | the shortcut section reads WAITING, with run 46577169731 listed as already read |

### Check scope

The scope is the plan's list: `make check`, `bash -n` and `shellcheck` on the script, `make ci-waiting-evidence`, and
`proposals.py check`. No UI or package suite was run. No changed path reaches app, package, or UI test code. The
reach check by a fresh design critic found none. Nothing widened.

### Review

- Reach check: none.
- ADR impact: no conflict, and no uncovered decision that earns an ADR.
- Reviewer, fixed: the flaky entry said the log held no line for pid 13531 after 17.876. `testmanagerd` lines name that
  pid later. It now says the uniterm process wrote no line.
- Reviewer, traced and fixed: both Escape confirmations followed AX notifications from pid 13552, not from uniterm.
  `testmanagerd` set up AX for that pid at 18.177, and the log names no process for it. Every T confirmation came from
  uniterm's own pid. The flaky entry and the Decision Log entry now say the Escape confirmations do not prove uniterm
  received the key.
- Reviewer, fixed: a script comment ran to 101 columns.
- Coordinator, fixed: the flaky entry cited the run's head by SHA. It now names the quarantine fix by subject.

### Left open

- The project's new "Flaky Tests" rule in `CLAUDE.md` asks for tracing that would name an unknown cause at the next
  sighting. This sighting's cause is unknown: Escape left no record, and its confirmations came from another process.
  The run's approved plan has no app or test code for this row, so the run added no tracing. That is a follow-up for
  the user.
