# UTERM-060 M7: The Evidence Uploads at a Job's Time Limit

Work-queue run of 2026-12-17, row 1 of 3. This report also carries the run state.

## Run State

The run started from "Schedule UTERM-082, 078, 080, 077, 079, and 081 in build order" on `develop`. Specs live in the
code repo, so the code commits are the specs commits. The run is serial. No row has a branch or a worktree.

| Milestone | Run status |
|---|---|
| UTERM-060 M7 | BLOCKED: awaits the user's ruling on its pending override |
| UTERM-082 M1 | DONE |
| UTERM-082 M2 | DONE |
| UTERM-082 M3 to M5 | QUEUED: not started, the user stopped the run before M3 |
| UTERM-078 M1 to M2 | QUEUED: not started |
| UTERM-060 M5 | HELD |

UTERM-060 M5 is held. `make ci-waiting-evidence` reported its trigger as WAITING: no CI failure of the remapped
shortcut test since 2026-11-26.

The user stopped the run before UTERM-082 M3. No row review and no final review ran, since no row finished. The
UTERM-082 row stays in `queue.md`.

A UI run crashed Control Center during UTERM-082 M1, so the session started no more UI runs after it. The UTERM-082
report has the crash report's name and the crashed thread's stack.

Later row reports:

- `20261217-uterm-082-m1-m5-ui-runs-cannot-crash-apps.md`

Commits the run made on `develop`, in order:

1. "Move the fired time-limit row above the waiting Cmd-T row"
2. "File the UI test step that keeps running past its timeout"
3. "Record the step-limit evidence for the time-limit upload, and ask whether it proves M7"
4. "Bring a test-owned app forward instead of the user's Calculator"
5. "Say which UI test helpers count as shared for a full run"
6. "List the processes outside the build that each UI run reached"
7. "Allow cg runs of the UI reach list script"

## Planning Evidence

`make ci-waiting-evidence` ran at planning:

- The time-limit check FIRED. Run 48966876233 attempt 1, `app (0)`, ran its test step for 38 minutes. It uploaded
  `ui-test-results-shard-0-attempt-1`.
- The first-try measurement is WAITING, at 13 of 50 pull request runs.
- Two flaky entries are WAITING on their clean streaks. `ScriptReplLimitsTests` is at 5 of 1074, and
  `ListConverterJobTests` is at 9 of 12.
- GitHub would not serve 48 jobs' logs. None bears on M7, since M7 reads its fired job directly.

The fired row sat behind the waiting M5 row of the same proposal. "Move the fired time-limit row above the waiting
Cmd-T row" moved it first, per `CLAUDE.md` "Queue Rows That Wait on CI".

## M7

Status: BLOCKED. The work cannot honor a decision the user made, so the row waits for the user's ruling.

### What the evidence shows

The fired job is run 48966876233 attempt 1, `app (0)`, on 2026-12-12, a pull request run.

- The test step ran into its 38-minute timeout at 11:47:09.6 UTC.
- The follow-up step collected the kept log from 11:47:27.3 to 11:48:07.7.
- The upload step ran from 11:48:07.8 to 11:48:11.9.
- `ui-test-results-shard-0-attempt-1`, 18,424,527 bytes, holds two `.xcresult` bundles and
  `ui-test-kept-log-shard-0.txt.gz`.
- The kept log has 506,730 lines. Of them, 434,665 name `testmanagerd`.

The evidence is in `.build/m7-evidence/`, `.build/m7-run.json`, and `.build/m7-job-0.log`. The artifact expires on
2026-12-19.

### Why it is not DONE

M7's check names the job's time limit. The user chose that wording when M6 split on 2026-11-27. The risk it guards is a
long collection that pushes the job past its limit, so the job is cancelled before the upload. This run hit the step's
limit instead, and collection ran with about 11 minutes of job time left. So the step-limit path is proven, and the
job-limit path is not.

The collection step has no `timeout-minutes` of its own. Its `log show` took 40.5 s here, against 7 to 8 s on M6's
shards.

### Pending override for the user

M7 carries a `**Pending override:**` line under its check. It recommends counting this run as M7's proof, or narrowing
the check to the test step's limit. Two reasons:

- The step limits plus setup add up to the job limit, so a long test run reaches the step's limit first.
- The job-limit path may never fire now that the GhosttyKit build has its own step.

The check text and the risk text are unchanged.

### Review

- Reviewer finding 1, M7 marked DONE on a narrowed check: fixed. M7 went back to NOT STARTED, with a pending override.
- Reviewer finding 2, "the workflow allows 2 minutes": fixed. No step limit enforces those 2 minutes.
- Reviewer finding 3, the kept log's end: fixed. It ends at 11:47:25.8, partway into the last test, 29 s before the test
  action finished.
- A note on a chained sentence: fixed.
- `adr-impact`: no conflicts, no uncovered decisions.
- The freeze shows no hunks on UTERM-060. It shows hunks with origin `other` on UTERM-003, 010, 017, 042, 058, 072, and
  075. This run did not make them. They are left for the user.

### Checks

`proposals.py check` passes for UTERM-060. It still reports pending overrides on UTERM-048, 049, 052, and 053, which
this run did not write. No code changed, so no tests ran.

### Bugs found

- The UI test run keeps going after the CI test step times out. The follow-up collection then reads the log mid-run.
  Filed as `spec/bugs/20261217-a-timed-out-ui-step-keeps-running-its-tests.md`, in "File the UI test step that keeps
  running past its timeout". It needs a design call.
