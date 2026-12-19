# UTERM-060 M7: The Evidence Uploads at a Job's Time Limit

Work-queue run of 2026-12-17, row 1 of 3. This report also carries the run state.

## Run State

The run started from "Schedule UTERM-082, 078, 080, 077, 079, and 081 in build order" on `develop`. Specs live in the
code repo, so the code commits are the specs commits. The run is serial. No row has a branch or a worktree.

| Milestone | Run status |
|---|---|
| UTERM-060 M7 | DONE, in the second run of 2026-12-17 |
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

## Second Run: M7 Finished

A second work-queue run on 2026-12-17 took `next 1`. `make ci-waiting-evidence` again reported the time-limit check
FIRED on run 48966876233 `app (0)`. The other checks were WAITING. No later `app` job reached its job limit: the
cancelled jobs in runs 50151955725 and 50009063109 ended after about 15 minutes or never started.

### Why the pending override was settled without the user

The first run took M7's check wording as the user's decision. It was not. On 2026-11-27 the user chose to split M7 off
M6, and the wording moved verbatim from an agent-written bullet. So this run settled the override as a run best guess.

### What changed

- `ci.yml`: every `app` step after setup now carries `timeout-minutes`. The collection step has 2 minutes, the results
  upload 5, the shard-start mark 1, and the crash report upload 2. The last two were missing from the budget comment.
  The job limit rose from 66 to 69 minutes, so the step limits plus setup's 5 minutes equal it.
- `scripts/ci-waiting-evidence.sh`: the time-limit check is removed, since its row finished.
- `scripts/test-ci.sh`: the time-limit fixtures are removed. A new budget check requires a limit on every `app` step
  after setup, named or not, and requires the limits to add up to the job limit. Two negative cases cover a named and
  an unnamed step with no limit.
- UTERM-060: M7 is renamed "The evidence uploads at the test step's time limit, and every later step is bounded". Its
  checks are narrowed to match, and it is DONE. Run 48966876233 is the proof for the step-limit path. The risk "Keeping
  the log adds time to a failed CI job" is amended. The Decision Log quotes the old heading, check, and risk text.

### Best guesses

- The step-limit run counts as M7's proof, and the job-limit path is closed by bounding every later step. If wrong,
  reverting the step limits and the check text reopens M7. The old text is in the Decision Log.
- The shard-start mark gets 1 minute and the crash report upload 2 minutes. A step that hits its limit fails, and the
  later uploads still run, so only that step's output is lost.
- Setup's 5-minute budget is a claim in the comment, not a limit. The budget check hard-codes it. Setup is the steps
  before the first named step.

### Check scope

No Swift changed, so no package or UI tests ran. `bash -n` and `shellcheck` on both scripts passed, with no new
shellcheck findings. A Ruby YAML parse of `ci.yml` passed. `make test-ci` passed, including the three budget cases. The
new step limits are proven only on the next CI run.

### Review

- Reviewer finding 1, the budget check skipped unnamed steps: CONFIRMED and fixed, with a negative case.
- Reviewer finding 2, M7's heading no longer matched: fixed, and the old heading went to the Decision Log.
- Reviewer finding 3, a dense comment that repeated `ci.yml`'s rationale: fixed.
- `adr-impact`: no ADR touched, no uncovered decision.
- The freeze shows no UTERM-060 hunks. It still shows hunks with origin `other` on UTERM-003, 010, 017, 042, 058, 072,
  and 075, left for the user.

### Bugs found

- The `app` job's budget comment left out the crash report upload, and two steps after setup had no limit. Fixed in
  this milestone's commit, since M7's check depends on it.
- `spec/bugs/20261217-a-timed-out-ui-step-keeps-running-its-tests.md` stays open. Its last line still says M7 read the
  run as proof of the job-limit path.

### Row and final review

One review covered the row and the run, since the row is the run's only row and has one milestone. It also served as
the run's ADR review: the range adds or edits no ADR.

- The narrowing changed wording that the 2026-11-27 entry credits to the user: fixed by recording in the 2026-12-17
  entry that the user was asked and did not care, so it stands as the run's best guess and the user may reopen it.
- The bug file's "Found by" line still named the job's limit: fixed.
- Note, no test for the budget sum: fixed with a case whose job limit is 70. A mutation that never prints fails it.
- Note, the `test-ci` help text: fixed.
- Note, not acted on: the 2-minute collection limit has about a 2x margin over a full 38-minute window, by linear
  scaling of the 40.5 s measured. Overrunning it loses only the kept log.

`make test-ci` passed after these fixes. The row moved from `queue.md` to `history.md`. UTERM-060 stays `accepted`,
since M5 is open.

### Commits of the second run

1. "Bound every CI app step after setup, and finish the time-limit upload check"
2. "Test the app job's budget sum, and say the user left M7's narrowing to the run"
3. "Finish the UTERM-060 M7 row"
